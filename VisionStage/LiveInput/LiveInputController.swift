//
//  LiveInputController.swift
//  VisionStage
//
//  Live DMX input for one document (card L2-01): owns the sACN / Art-Net receiver and its
//  universe store, keeps the fixture map (patch + GDTF modes + channel counts) in step with the
//  document, and once per displayed frame turns the merged levels into fixture states for every
//  3D view of the document (`DocumentRenderer.setLiveStates`). Live states never go through the
//  document store: no undo entries, no unsaved changes.
//
//  One controller per editor (`LiveInputController.for(_:)`). The 3D views register their
//  renderer through `SpaceRig.attach`. UI-free (Foundation, the packages), so it type-checks on
//  every platform; the panel is `LiveInputSheet`.
//

import Foundation
import Observation
import VisionStageCore
import VisionStageDMX
import VisionStageInterchange
import VisionStageRender

/// The user's choices, kept between launches (UserDefaults, one set for the app).
struct LiveInputSettings: Equatable, Codable {
    var sACN = true
    var artNet = true
    /// Join sACN multicast groups. Needs Apple's multicast entitlement on iPad and Vision Pro.
    var multicast = true
    /// BSD name of the interface; nil = automatic.
    var interfaceName: String?
    var artNetMapping: ArtNetUniverseMapping = .portAddressIsUniverse

    private static let key = "visionstage.liveInput.settings"

    static func load(_ defaults: UserDefaults = .standard) -> LiveInputSettings {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(LiveInputSettings.self, from: data) else {
            return LiveInputSettings()
        }
        return s
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// Whether this platform can join multicast groups without Apple's restricted entitlement
    /// (`com.apple.developer.networking.multicast`, human task H10). The Mac needs none.
    static var platformNeedsMulticastEntitlement: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }
}

@MainActor
@Observable
final class LiveInputController {
    // MARK: Registry

    @ObservationIgnored private static var controllers: [ObjectIdentifier: LiveInputController] = [:]

    /// The controller of `editor`'s document (created on first use).
    static func `for`(_ editor: StageEditor) -> LiveInputController {
        for c in controllers.values where c.editor == nil { c.stop() }   // closed documents
        controllers = controllers.filter { $0.value.editor != nil }
        if let c = controllers[ObjectIdentifier(editor)] { return c }
        let c = LiveInputController(editor: editor)
        controllers[ObjectIdentifier(editor)] = c
        return c
    }

    // MARK: State shown in the panel

    var settings: LiveInputSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if isRunning { restartReceiver() }
        }
    }
    private(set) var isRunning = false
    private(set) var interfaces: [NetworkInterface] = []
    private(set) var universes: [UniverseStore.UniverseStatus] = []
    private(set) var problems: [DMXReceiver.Problem] = []
    private(set) var map = LiveFixtureMap()
    /// Universes the receiver joined (sACN multicast).
    private(set) var joinedUniverses: Set<Int> = []
    /// Fixture states of the last frame, for the panel's table.
    private(set) var states: [NodeID: FixtureLiveState] = [:]
    /// Network packet → beams applied, milliseconds: the last frame that had new data, and a running mean.
    private(set) var lastLatency: Double?
    private(set) var meanLatency: Double?
    /// Frames that applied new data / frames run, for the panel.
    private(set) var appliedFrames = 0

    // MARK: Internals

    @ObservationIgnored private weak var editor: StageEditor?
    @ObservationIgnored let store = UniverseStore()
    @ObservationIgnored private lazy var receiver = DMXReceiver(store: store)
    @ObservationIgnored private var renderers: [WeakRenderer] = []
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var mapTask: Task<Void, Never>?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    @ObservationIgnored private var lastGeneration: UInt64 = .max
    @ObservationIgnored private var animated = false
    @ObservationIgnored private var lastStatus: UInt64 = 0
    @ObservationIgnored private var layoutCache: [String: (size: Int, modes: [DMXModeLayout])] = [:]
    @ObservationIgnored private let started = UniverseStore.now()

    private struct WeakRenderer { weak var renderer: DocumentRenderer? }

    init(editor: StageEditor, settings: LiveInputSettings? = nil) {
        self.editor = editor
        self.settings = settings ?? .load()
    }

    /// The display's frame interval: the headset draws at 90 Hz, Mac and iPad at 60 Hz or more.
    static var frameInterval: Duration {
        #if os(visionOS)
        .microseconds(11_111)
        #else
        .microseconds(16_667)
        #endif
    }

    // MARK: Renderers

    func register(_ renderer: DocumentRenderer) {
        renderers.removeAll { $0.renderer == nil || $0.renderer === renderer }
        renderers.append(WeakRenderer(renderer: renderer))
        if isRunning { renderer.setLiveStates(states, time: clock) }
    }

    func unregister(_ renderer: DocumentRenderer) {
        renderers.removeAll { $0.renderer == nil || $0.renderer === renderer }
        renderer.setLiveStates([:], time: clock)
    }

    // MARK: Start / stop

    /// Starts input for this document. Live input follows one document at a time: the DMX ports
    /// are shared (SO_REUSEPORT), and two receivers would split unicast packets between them, so
    /// starting here stops any other document's input.
    func start() {
        guard !isRunning, let editor else { return }
        for c in Self.controllers.values where c !== self && c.isRunning { c.stop() }
        isRunning = true
        interfaces = NetworkInterface.list()
        rebuildMap()
        observer = editor.store.addChangeObserver { [weak self] _ in self?.scheduleMapRebuild() }
        restartReceiver()
        lastGeneration = .max
        frameTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.frameInterval)
                guard let self, self.isRunning else { return }
                self.frame()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        frameTask?.cancel(); frameTask = nil
        mapTask?.cancel(); mapTask = nil
        if let observer, let editor { editor.store.removeChangeObserver(observer) }
        observer = nil
        receiver.stop()
        store.reset()
        states = [:]
        universes = []
        problems = []
        joinedUniverses = []
        lastLatency = nil; meanLatency = nil
        for r in renderers { r.renderer?.setLiveStates([:], time: clock) }
    }

    func refreshInterfaces() { interfaces = NetworkInterface.list() }

    private func restartReceiver() {
        var c = DMXReceiver.Configuration()
        c.sACN = settings.sACN
        c.artNet = settings.artNet
        c.multicast = settings.multicast
        c.interface = settings.interfaceName.flatMap { name in NetworkInterface.list().first { $0.name == name } }
        c.universes = map.universes
        c.artNetMapping = settings.artNetMapping
        receiver.start(c)
        problems = receiver.problems
        joinedUniverses = receiver.joinedUniverses
    }

    // MARK: Fixture map

    private func scheduleMapRebuild() {
        mapTask?.cancel()
        mapTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.rebuildMap()
            self.receiver.setUniverses(self.map.universes)
            self.joinedUniverses = self.receiver.joinedUniverses
            self.problems = self.receiver.problems
            self.lastGeneration = .max     // re-evaluate with the new map
        }
    }

    func rebuildMap() {
        guard let editor else { return }
        let document = editor.store.document
        let files = editor.gdtfFiles(for: document)
        var layouts: [FixtureTypeID: [DMXModeLayout]] = [:]
        let reader = GDTFDMXLayoutReader()
        for type in document.fixtureTypes.values {
            guard let data = files[type.fileName] else { continue }
            if let cached = layoutCache[type.fileName], cached.size == data.count {
                layouts[type.id] = cached.modes
            } else if let modes = try? reader.layouts(data, fileName: type.fileName) {
                layoutCache[type.fileName] = (data.count, modes)
                layouts[type.id] = modes
            }
        }
        map = LiveFixtureMap.build(document: document, gdtfLayouts: layouts,
                                   channelCounts: PatchChannelCounts(document: document).channels, catalog: .bundled)
    }

    // MARK: Per frame

    private var clock: Double { Double(UniverseStore.now() &- started) / 1e9 }

    /// One displayed frame: evaluate and draw when levels changed (or a fixture strobes).
    func frame() {
        guard editor != nil else { stop(); return }   // the document was closed
        let now = UniverseStore.now()
        if now &- lastStatus > 500_000_000 {
            lastStatus = now
            universes = store.status(now: now)
            problems = receiver.problems
        }
        let generation = store.generation
        guard generation != lastGeneration || animated else { return }
        let changed = generation != lastGeneration
        lastGeneration = generation
        let snapshot = store.snapshot(now: now)
        let next = map.states(snapshot)
        animated = next.values.contains(where: \.isAnimated)
        let time = clock
        for r in renderers { r.renderer?.setLiveStates(next, time: time) }
        if next != states { states = next }
        guard changed, let newest = snapshot.lastUpdate.values.max(), newest > 0 else { return }
        appliedFrames += 1
        let latency = Double(UniverseStore.now() &- newest) / 1e6
        lastLatency = latency
        meanLatency = meanLatency.map { $0 * 0.9 + latency * 0.1 } ?? latency
    }
}
