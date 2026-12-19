//
//  ProductionController.swift
//  VisionStage
//
//  The Rigging & Power panel's state for one document (card P1-02): the rigging-load and power
//  estimates (VisionStageCore `RiggingAnalysis` and `PowerAnalysis`), recomputed off the main
//  thread a moment after the document stops changing, only while the panel or the 3D overlay is
//  on, so a drag never runs the analysis per sample. The 3D views (`SpaceRig`) listen for the
//  overlay markers. ESTIMATES only: every surface shows `ProductionEstimate.rigging` / `.power`.
//
//  One controller per editor (`ProductionController.for(_:)`). Foundation, Observation and
//  VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import Observation
import VisionStageCore

/// One rigging point as the 3D overlay draws it: a coloured marker at its world position.
nonisolated struct RiggingMarker: Equatable, Sendable {
    var id: NodeID
    /// Model space, metres, Z up.
    var position: SIMD3<Double>
    var severity: RiggingAnalysis.Severity
}

@MainActor @Observable
final class ProductionController {
    private static var controllers: [ObjectIdentifier: ProductionController] = [:]

    /// The controller of `editor`'s document (created on first use).
    static func `for`(_ editor: StageEditor) -> ProductionController {
        controllers = controllers.filter { $0.value.editor != nil }
        if let c = controllers[ObjectIdentifier(editor)] { return c }
        let c = ProductionController(editor: editor)
        controllers[ObjectIdentifier(editor)] = c
        return c
    }

    /// Seconds the document must stay unchanged before the estimates are recomputed.
    static let debounce: Duration = .milliseconds(250)

    private(set) var rigging: RiggingAnalysis?
    private(set) var power: PowerAnalysis?
    /// The document revision the estimates describe (nil before the first run).
    private(set) var computedRevision: Int?

    var isPanelPresented = false { didSet { if isPanelPresented != oldValue { activityChanged() } } }
    /// Coloured load markers on the rigging points in the 3D views.
    var showsOverlay = false {
        didSet {
            guard showsOverlay != oldValue else { return }
            activityChanged()
            notifyOverlay()
        }
    }

    @ObservationIgnored private weak var editor: StageEditor?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var listeners: [ObjectIdentifier: (owner: Weak, update: ([RiggingMarker]) -> Void)] = [:]
    private struct Weak { weak var object: AnyObject? }

    private init(editor: StageEditor) { self.editor = editor }

    /// True while something shows the estimates.
    var isActive: Bool { isPanelPresented || showsOverlay }

    /// The overlay markers (empty while the overlay is off or nothing is computed yet).
    var markers: [RiggingMarker] {
        guard showsOverlay, let rigging else { return [] }
        return rigging.points.map { RiggingMarker(id: $0.id, position: $0.position, severity: $0.status.severity) }
    }

    // MARK: Overlay listeners (3D views)

    /// `update` is called with the markers now and whenever they change, until `owner` goes away
    /// or ``removeOverlayListener(_:)``.
    func addOverlayListener(_ owner: AnyObject, _ update: @escaping ([RiggingMarker]) -> Void) {
        listeners[ObjectIdentifier(owner)] = (Weak(object: owner), update)
        update(markers)
    }

    func removeOverlayListener(_ owner: AnyObject) {
        listeners[ObjectIdentifier(owner)] = nil
    }

    private func notifyOverlay() {
        listeners = listeners.filter { $0.value.owner.object != nil }
        let m = markers
        for l in listeners.values { l.update(m) }
    }

    // MARK: Recomputing

    private func activityChanged() {
        guard let editor else { return }
        if isActive {
            if observer == nil {
                observer = editor.store.addChangeObserver { [weak self] _ in self?.scheduleRefresh() }
            }
            if computedRevision != editor.store.revision { scheduleRefresh(immediately: true) }
        } else {
            if let observer { editor.store.removeChangeObserver(observer) }
            observer = nil
            pending?.cancel()
            pending = nil
        }
    }

    private func scheduleRefresh(immediately: Bool = false) {
        pending?.cancel()
        pending = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: Self.debounce) }
            guard !Task.isCancelled else { return }
            await self?.refreshNow()
        }
    }

    /// Recomputes both estimates from the store's current document (off the main thread).
    func refreshNow() async {
        guard let editor else { return }
        let document = editor.store.document
        let revision = editor.store.revision
        let (rigging, power) = await Task.detached(priority: .userInitiated) {
            (RiggingAnalysis(document: document), PowerAnalysis(document: document))
        }.value
        // A newer change scheduled its own refresh; keep the newest result only.
        guard editor.store.revision == revision else { return }
        self.rigging = rigging
        self.power = power
        computedRevision = revision
        notifyOverlay()
    }
}
