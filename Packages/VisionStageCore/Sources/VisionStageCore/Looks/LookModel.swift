import Foundation

// MARK: - Looks and cues (card L3-01)
//
// A *look* is a named, sparse set of per-fixture states: only the fixtures and attributes it
// names are set; everything else keeps the designed state (the beam as drawn from the document).
// A *cue list* is an ordered list of cues, each pointing at a look with a fade time, a delay and
// an optional auto-follow. Both are stored in the document (`StageDocument.lighting`) and edited
// through undoable commands (`LightingCommands.swift`). Playback (`CuePlayer`) is pure: time is
// passed in, so it tests with a fake clock and the app drives it at display rate.
//
// Looks are VisionStage-only data: MVR and GDTF carry no cues, so they are kept in `.vstage` only.

public enum LookTag {}
public enum CueTag {}
public typealias LookID = StageID<LookTag>
public typealias CueID = StageID<CueTag>

/// An RGB colour, each channel 0...1 (the same space as `FixtureLiveState.color`).
public struct LookColor: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    public init(_ v: SIMD3<Double>) { self.init(red: v.x, green: v.y, blue: v.z) }
    public var simd: SIMD3<Double> { SIMD3(red, green, blue) }

    public static let white = LookColor(red: 1, green: 1, blue: 1)
}

/// What a look (or the programmer) says about one fixture. Every attribute is optional: `nil`
/// means "not set here", and the layer below (playback, then the designed beam) shows through.
/// The attribute set matches what the renderer can show for live input (`FixtureLiveState`).
public struct FixtureLookState: Sendable, Hashable, Codable {
    /// Dimmer, 0...1.
    public var intensity: Double?
    public var color: LookColor?
    /// Degrees from the fixture's home position (GDTF `Pan`, about the fixture's own Z axis).
    public var pan: Double?
    /// Degrees from home (GDTF `Tilt`).
    public var tilt: Double?
    /// Full beam angle in degrees.
    public var zoom: Double?
    /// Strobe rate in Hz; 0 = shutter open (no strobe).
    public var strobe: Double?

    public init(intensity: Double? = nil, color: LookColor? = nil, pan: Double? = nil, tilt: Double? = nil,
                zoom: Double? = nil, strobe: Double? = nil) {
        self.intensity = intensity; self.color = color; self.pan = pan; self.tilt = tilt
        self.zoom = zoom; self.strobe = strobe
    }

    /// True when no attribute is set.
    public var isEmpty: Bool {
        intensity == nil && color == nil && pan == nil && tilt == nil && zoom == nil && strobe == nil
    }

    /// `self` on top of `base`: attributes set here win, the others come from `base`.
    public func over(_ base: FixtureLookState?) -> FixtureLookState {
        guard let base else { return self }
        return FixtureLookState(intensity: intensity ?? base.intensity, color: color ?? base.color,
                                pan: pan ?? base.pan, tilt: tilt ?? base.tilt,
                                zoom: zoom ?? base.zoom, strobe: strobe ?? base.strobe)
    }

    /// The state the renderer draws (`DocumentRenderer.setLiveStates`). Unset intensity is full
    /// (the designed beam), unset colour/aim/zoom keep the designed values.
    public var liveState: FixtureLiveState {
        let shutter: FixtureLiveState.Shutter = (strobe ?? 0) > 0 ? .strobe(hz: strobe!) : .open
        return FixtureLiveState(intensity: intensity ?? 1, color: color?.simd, pan: pan, tilt: tilt,
                                beamAngle: zoom, shutter: shutter)
    }

    /// Applies the attributes `self` sets on top of a live state (used to layer the programmer
    /// over playback).
    public func applied(to base: FixtureLiveState) -> FixtureLiveState {
        var s = base
        if let intensity { s.intensity = intensity }
        if let color { s.color = color.simd }
        if let pan { s.pan = pan }
        if let tilt { s.tilt = tilt }
        if let zoom { s.beamAngle = zoom }
        if let strobe { s.shutter = strobe > 0 ? .strobe(hz: strobe) : .open }
        return s
    }
}

/// A named set of fixture states. Sparse: fixtures it doesn't list keep their designed state.
/// States of fixtures that are later deleted stay in the look (playback skips them), so undoing
/// the delete brings them back.
public struct Look: Sendable, Equatable, Identifiable, Codable {
    public var id: LookID
    public var name: String
    public var states: [NodeID: FixtureLookState]

    public init(id: LookID = LookID(), name: String, states: [NodeID: FixtureLookState] = [:]) {
        self.id = id; self.name = name; self.states = states
    }

    private struct Entry: Codable {
        var fixture: NodeID
        var state: FixtureLookState
    }

    private enum CodingKeys: String, CodingKey { case id, name, states }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(LookID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let entries = try c.decodeIfPresent([Entry].self, forKey: .states) ?? []
        states = Dictionary(entries.map { ($0.fixture, $0.state) }, uniquingKeysWith: { _, last in last })
    }

    /// States encode as an array sorted by fixture ID, so files are deterministic.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        let entries = states.keys.sorted().map { Entry(fixture: $0, state: states[$0]!) }
        try c.encode(entries, forKey: .states)
    }
}

/// One step of the cue list.
public struct Cue: Sendable, Equatable, Identifiable, Codable {
    public var id: CueID
    /// The look this cue plays.
    public var lookID: LookID
    /// Optional label; the list shows the look's name when empty.
    public var name: String
    /// Crossfade time in seconds (0 = snap).
    public var fadeTime: Double
    /// Seconds between GO and the start of the fade.
    public var delay: Double
    /// When set, the next cue fires automatically this many seconds after this cue's GO (so a
    /// follow shorter than delay + fade overlaps the fades). nil = wait for GO.
    public var followTime: Double?

    public init(id: CueID = CueID(), lookID: LookID, name: String = "", fadeTime: Double = 3, delay: Double = 0,
                followTime: Double? = nil) {
        self.id = id; self.lookID = lookID; self.name = name; self.fadeTime = fadeTime
        self.delay = delay; self.followTime = followTime
    }

    private enum CodingKeys: String, CodingKey { case id, lookID, name, fadeTime, delay, followTime }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(CueID.self, forKey: .id)
        lookID = try c.decode(LookID.self, forKey: .lookID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        fadeTime = try c.decodeIfPresent(Double.self, forKey: .fadeTime) ?? 0
        delay = try c.decodeIfPresent(Double.self, forKey: .delay) ?? 0
        followTime = try c.decodeIfPresent(Double.self, forKey: .followTime)
    }

    /// Delay + fade, clamped to non-negative values.
    public var duration: Double { max(delay, 0) + max(fadeTime, 0) }
}

/// Looks and the cue list of a document.
public struct LightingProgram: Sendable, Equatable, Codable {
    public var looks: IDTable<Look>
    /// The cue list, in playback order.
    public var cues: [Cue]

    public init(looks: IDTable<Look> = IDTable(), cues: [Cue] = []) {
        self.looks = looks; self.cues = cues
    }

    public var isEmpty: Bool { looks.isEmpty && cues.isEmpty }

    public func cueIndex(_ id: CueID) -> Int? { cues.firstIndex { $0.id == id } }

    /// Looks sorted by name (then ID), for lists.
    public var looksByName: [Look] {
        looks.values.sorted { a, b in
            let c = a.name.localizedStandardCompare(b.name)
            return c != .orderedSame ? c == .orderedAscending : a.id < b.id
        }
    }

    /// The fixture states a cue plays (empty when its look is missing).
    public func states(of cue: Cue) -> [NodeID: FixtureLookState] { looks[cue.lookID]?.states ?? [:] }

    /// The display label of a cue: its name, else its look's name.
    public func label(of cue: Cue) -> String {
        cue.name.isEmpty ? (looks[cue.lookID]?.name ?? "") : cue.name
    }

    /// Fixture IDs that looks reference but `document` no longer contains (playback skips them).
    public func missingFixtures(in document: StageDocument) -> Set<NodeID> {
        var out: Set<NodeID> = []
        for look in looks.values { for id in look.states.keys where !document.contains(id) { out.insert(id) } }
        return out
    }
}

extension StageDocument {
    /// The document's looks and cue list (empty when it has none). Setting an empty program
    /// stores nothing, so documents without looks save exactly as before L3-01.
    public var lightingProgram: LightingProgram {
        get { lighting ?? LightingProgram() }
        set { lighting = newValue.isEmpty ? nil : newValue }
    }
}
