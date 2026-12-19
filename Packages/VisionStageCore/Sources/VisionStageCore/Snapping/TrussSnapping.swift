import Foundation
import simd

// Snapping a fixture onto a truss chord while it is dragged (card D5-01). Pure functions over a
// prebuilt index, shared by the headset (a pinch point, or a ray at full size) and the Mac/iPad
// viewport (a cursor ray). World space here is model space: metres, Z up. Rigging points (chain
// hoists) snap the same way with the ``TrussMounting/pick`` mounting: hook on top of the span,
// centred between its top chords, and they become the span's child too (DEMO-02).
//
//     // drag start (once):
//     let index = TrussSnapIndex(document: doc, catalog: .bundled, excluding: Set(doc.subtreeIDs(of: fixtureID)))
//     let mounting = TrussMounting.of(node, world: startWorld, catalog: .bundled)
//     // each sample:
//     snap = TrussSnapper.snap(probe, in: index, mounting: mounting, fixtureWorld: startWorld,
//                              settings: .headset(displayScale: 1.0 / 20), current: snap)
//     // drag end (same interaction key, so the drag stays one undo step):
//     if let command = TrussSnapper.settleCommand(for: fixtureID, snap: snap, in: doc) { … }

// MARK: - Mounting

/// Which side of a truss a fixture goes on.
public enum TrussMount: String, Sendable, Equatable, CaseIterable {
    /// Under a bottom chord, origin (the mounting point) on the chord's underside, body below.
    case hung
    /// On a top chord, origin on the chord's top, body above.
    case standing
}

/// How a fixture sits on a truss, by the F-07 rule (``StageItems/isFlown(_:world:catalog:)``):
/// a hangable light fixture that is not upside down hangs under a bottom chord; anything else
/// stands on a top chord, and a hangable fixture standing is turned 180° about its X axis.
/// A rigging point (a chain hoist) is a ``pick``: its hook sits on top of the span, centred between
/// the top chords (DEMO-02).
public struct TrussMounting: Sendable, Equatable {
    public var mount: TrussMount
    /// The fixture's local Z points down (a hangable fixture standing, F-07).
    public var isFlipped: Bool
    /// Slides on the span's top centre line (midway between its top chords, on top of them)
    /// instead of on one chord: where a hoist picks a truss up. Only with ``TrussMount/standing``.
    public var isCentred: Bool

    public init(mount: TrussMount, isFlipped: Bool = false, isCentred: Bool = false) {
        self.mount = mount; self.isFlipped = isFlipped; self.isCentred = isCentred && mount == .standing
    }

    public static let hung = TrussMounting(mount: .hung)
    /// A rigging point: hook (the node's origin) on top of the span, centred, body above.
    public static let pick = TrussMounting(mount: .standing, isCentred: true)

    /// True for a node that picks a truss up: a `support` parametric node (a chain hoist, or a
    /// generic rigging point) that is not a sling (catalog `spanset`), as ``RiggingAnalysis`` counts them.
    public static func isRiggingPoint(_ node: StageNode, catalog: ProductCatalog) -> Bool {
        guard let p = node.kind.parametric, p.typeID == .support else { return false }
        return p.catalogProductID.flatMap { catalog.product(id: $0) }?.shape != .spanset
    }

    /// The mounting a node keeps when it is snapped, from its world transform when the drag started.
    public static func of(_ node: StageNode, world: StageTransform, catalog: ProductCatalog) -> TrussMounting {
        if isRiggingPoint(node, catalog: catalog) { return .pick }
        if StageItems.isFlown(node, world: world, catalog: catalog) { return .hung }
        var hangable = false
        if let f = node.kind.fixture {
            let shape = f.catalogProductID.flatMap { catalog.product(id: $0) }?.shape
            hangable = shape.map { CatalogProduct.hangableFixtureShapes.contains($0) } ?? true
        }
        return TrussMounting(mount: .standing, isFlipped: hangable)
    }
}

// MARK: - Settings

/// Where a fixture may stop along a span.
public enum AlongTrussGrid: Sendable, Equatable {
    /// Anywhere.
    case free
    /// Every `step` metres from the span's start end (local −X).
    case step(Double)
    /// On the lacing nodes (``TrussSection/segmentSpacing``).
    case lacing

    /// `x` (metres from the start end) on the grid, kept on the span.
    public func snap(_ x: Double, section: TrussSection) -> Double {
        let step: Double? = switch self {
        case .free: nil
        case .step(let s): s > 0 && s.isFinite ? s : nil
        case .lacing: section.segmentSpacing
        }
        let x = min(max(x, 0), section.length)
        guard let step else { return x }
        let v = (x / step).rounded() * step
        // Past the far end (a length that is not a multiple of the step): the last grid point on it.
        return v > section.length + 1e-9 ? (section.length / step).rounded(.down) * step : v
    }
}

/// When a dragged fixture catches a truss and when it lets go, in model metres.
///
/// A truss is caught when the probe comes within ``captureDistance`` of a mounting line and kept
/// until the probe is further than ``releaseDistance`` (hysteresis, so the fixture does not flicker
/// at the edge). For a ray probe each tolerance grows with the distance along the ray by the
/// matching angle, so a far truss is as easy to point at as a near one.
public struct TrussSnapSettings: Sendable, Equatable {
    public var captureDistance: Double
    public var releaseDistance: Double
    /// Radians; ray probes only.
    public var captureAngle: Double
    public var releaseAngle: Double
    public var grid: AlongTrussGrid

    public init(captureDistance: Double, releaseDistance: Double? = nil, captureAngle: Double = 0, releaseAngle: Double? = nil,
                grid: AlongTrussGrid = .step(TrussSnapSettings.defaultGridStep)) {
        self.captureDistance = captureDistance
        self.releaseDistance = max(releaseDistance ?? 2 * captureDistance, captureDistance)
        self.captureAngle = captureAngle
        self.releaseAngle = max(releaseAngle ?? 2 * captureAngle, captureAngle)
        self.grid = grid
    }

    /// Default spacing of positions along a span, metres.
    public static let defaultGridStep = 0.25
    /// Headset capture and release radii around the pinch, in real-world metres (the same at
    /// every display scale).
    public static let headsetCaptureReal = 0.03
    public static let headsetReleaseReal = 0.06
    /// Headset angles for a pointing ray (full size), radians.
    public static let headsetCaptureAngle = 3 * Double.pi / 180
    public static let headsetReleaseAngle = 6 * Double.pi / 180
    /// The smallest capture radius, model metres (a hand at 1:1 is never more precise than this).
    public static let minimumCapture = 0.02

    /// A real-world distance as model metres at `displayScale` (real metres per model metre, e.g.
    /// 0.02 at 1:50), never below `minimum`.
    public static func modelDistance(real: Double, displayScale: Double, minimum: Double = minimumCapture) -> Double {
        guard displayScale > 0, displayScale.isFinite else { return max(real, minimum) }
        return max(minimum, real / displayScale)
    }

    /// Headset settings: 3 cm to catch and 6 cm to let go, measured in the real world, so a truss
    /// catches the hand the same way at 1:50, 1:20 and 1:1.
    public static func headset(displayScale: Double, grid: AlongTrussGrid = .step(defaultGridStep)) -> TrussSnapSettings {
        TrussSnapSettings(captureDistance: modelDistance(real: headsetCaptureReal, displayScale: displayScale),
                          releaseDistance: modelDistance(real: headsetReleaseReal, displayScale: displayScale, minimum: 2 * minimumCapture),
                          captureAngle: headsetCaptureAngle, releaseAngle: headsetReleaseAngle, grid: grid)
    }

    /// Mac and iPad settings for a cursor ray: 10 points to catch, 20 to let go, given the angle
    /// one point of the view spans.
    public static func viewport(radiansPerPoint: Double, grid: AlongTrussGrid = .step(defaultGridStep)) -> TrussSnapSettings {
        let a = radiansPerPoint > 0 && radiansPerPoint.isFinite ? radiansPerPoint : 0.001
        return TrussSnapSettings(captureDistance: minimumCapture, releaseDistance: 2 * minimumCapture,
                                 captureAngle: 10 * a, releaseAngle: 20 * a, grid: grid)
    }
}

// MARK: - Index

/// The truss spans a dragged fixture can snap to, in world space, built once when the drag starts.
///
/// Each span keeps a bounding sphere; a query tests the spheres first (a few nanoseconds each)
/// and measures chords only for spans that pass, so a sample stays in microseconds with thousands
/// of spans. Nearly vertical spans (legs, towers built from spans) are left out.
public struct TrussSnapIndex: Sendable {
    public struct Chord: Sendable, Equatable {
        /// Centre line of the chord tube, world.
        public var start: SIMD3<Double>
        public var end: SIMD3<Double>
        /// Height of the centre line along the span's ``Span/up``.
        public var height: Double
    }

    public struct Span: Sendable, Equatable {
        public var nodeID: NodeID
        public var world: StageTransform
        public var section: TrussSection
        /// Unit vector along the span (local +X), world.
        public var axis: SIMD3<Double>
        /// Unit vector perpendicular to ``axis``, as close to world up as possible: fixtures hang
        /// along −up and stand along +up, so a rolled or raked span still hangs them plumb.
        public var up: SIMD3<Double>
        public var chords: [Chord]
        /// Indices of the lowest and highest chords along ``up``.
        public var bottomChords: [Int]
        public var topChords: [Int]
        /// Chord tube radius, world metres.
        public var chordRadius: Double
        public var center: SIMD3<Double>
        public var radius: Double

        /// The line a fixture's origin slides on for chord `i`: the chord's underside (hung) or top.
        public func mountLine(chord i: Int, mount: TrussMount) -> (start: SIMD3<Double>, end: SIMD3<Double>) {
            let offset = (mount == .hung ? -chordRadius : chordRadius) * up
            return (chords[i].start + offset, chords[i].end + offset)
        }

        public func chords(for mount: TrussMount) -> [Int] { mount == .hung ? bottomChords : topChords }

        /// The line a rigging point's hook slides on: the middle of the top chords' centre lines,
        /// raised by the chord radius (on top of the truss, centred across it).
        public var pickLine: (start: SIMD3<Double>, end: SIMD3<Double>) {
            let top = topChords.isEmpty ? Array(chords.indices) : topChords
            let n = Double(max(top.count, 1))
            let a = top.reduce(SIMD3<Double>.zero) { $0 + chords[$1].start } / n
            let b = top.reduce(SIMD3<Double>.zero) { $0 + chords[$1].end } / n
            return (a + chordRadius * up, b + chordRadius * up)
        }

        /// The lines a node with `mounting` may slide on, as (chord index, line): the pick line
        /// (reported as the first top chord) for a centred mounting, else each eligible chord's.
        func mountLines(for mounting: TrussMounting) -> [(chord: Int, line: (start: SIMD3<Double>, end: SIMD3<Double>))] {
            if mounting.isCentred { return [(topChords.first ?? 0, pickLine)] }
            return chords(for: mounting.mount).map { ($0, mountLine(chord: $0, mount: mounting.mount)) }
        }
    }

    /// Spans whose axis rises more steeply than this (sine of the angle to the horizontal) are skipped.
    public static let maxAxisRise = 0.9

    public private(set) var spans: [Span] = []
    private var positions: [NodeID: Int] = [:]

    public init() {}

    /// The visible straight truss spans of a document's scene, minus `excluded` (pass the dragged
    /// node's subtree). `worldTransforms` (from ``StageDocument/worldTransforms()``) is computed if
    /// not given.
    ///
    /// With `excludingLocked` (the default), spans that are locked, sit under a locked node or on
    /// a locked layer (theirs or an ancestor's) are left out: a fixture snapped onto one would
    /// become its child and could no longer be dragged off.
    public init(document: StageDocument, catalog: ProductCatalog, excluding excluded: Set<NodeID> = [],
                excludingLocked: Bool = true, worldTransforms: [NodeID: StageTransform]? = nil) {
        let worlds = worldTransforms ?? document.worldTransforms()
        for id in document.visibleSceneNodeIDs() where !excluded.contains(id) {
            guard let node = document.node(id), let section = TrussSection.resolve(node, catalog: catalog),
                  let world = worlds[id] else { continue }
            if excludingLocked && Self.isMoveLocked(id, in: document) { continue }
            add(nodeID: id, world: world, section: section)
        }
    }

    /// The node, an ancestor, or the layer of either is locked.
    static func isMoveLocked(_ id: NodeID, in document: StageDocument) -> Bool {
        for nid in [id] + document.ancestorIDs(of: id) {
            guard let node = document.node(nid) else { continue }
            if node.isLocked { return true }
            if let layerID = node.layerID, document.layer(layerID)?.isLocked == true { return true }
        }
        return false
    }

    public var count: Int { spans.count }
    public func span(for id: NodeID) -> Span? { positions[id].map { spans[$0] } }

    /// Adds a span placed by `world`. Returns false (and adds nothing) for a degenerate or nearly
    /// vertical span.
    @discardableResult
    public mutating func add(nodeID: NodeID, world: StageTransform, section: TrussSection) -> Bool {
        guard positions[nodeID] == nil, let span = Self.makeSpan(nodeID: nodeID, world: world, section: section) else { return false }
        positions[nodeID] = spans.count
        spans.append(span)
        return true
    }

    static func makeSpan(nodeID: NodeID, world: StageTransform, section: TrussSection) -> Span? {
        guard section.isValid, let axis = SnapMath.normalized(world.apply(toVector: SIMD3(1, 0, 0))),
              Swift.abs(axis.z) <= maxAxisRise else { return nil }
        let worldUp = SIMD3<Double>(0, 0, 1)
        guard let up = SnapMath.normalized(worldUp - simd_dot(worldUp, axis) * axis) else { return nil }
        let half = section.length / 2
        var chords: [Chord] = []
        for c in section.chordOffsets {
            let a = world.apply(toPoint: SIMD3(-half, c.x, c.y)), b = world.apply(toPoint: SIMD3(half, c.x, c.y))
            guard a.x.isFinite, a.y.isFinite, a.z.isFinite, b.x.isFinite, b.y.isFinite, b.z.isFinite else { return nil }
            chords.append(Chord(start: a, end: b, height: simd_dot((a + b) / 2, up)))
        }
        let sectionScale = (simd_length(world.apply(toVector: SIMD3(0, 1, 0))) + simd_length(world.apply(toVector: SIMD3(0, 0, 1)))) / 2
        let chordRadius = section.chordRadius * sectionScale
        let heights = chords.map(\.height)
        let lo = heights.min() ?? 0, hi = heights.max() ?? 0
        let tolerance = 1e-6 + 1e-3 * chordRadius
        let bottom = chords.indices.filter { chords[$0].height <= lo + tolerance }
        let top = chords.indices.filter { chords[$0].height >= hi - tolerance }
        let center = world.apply(toPoint: SIMD3(0, 0, section.height / 2))
        let radius = chords.reduce(0) { max($0, simd_distance($1.start, center), simd_distance($1.end, center)) } + chordRadius
        return Span(nodeID: nodeID, world: world, section: section, axis: axis, up: up, chords: chords,
                    bottomChords: bottom, topChords: top, chordRadius: chordRadius, center: center, radius: radius)
    }
}

// MARK: - Result

/// A fixture snapped onto a truss chord.
public struct TrussSnapResult: Sendable, Equatable {
    public var trussID: NodeID
    /// Index into the span's ``TrussSnapIndex/Span/chords``.
    public var chordIndex: Int
    public var mounting: TrussMounting
    /// The fixture's snapped world transform.
    public var worldTransform: StageTransform
    /// The same, relative to the truss: the fixture's local transform once it is the truss's child.
    public var localTransform: StageTransform
    /// The line the fixture slides on (chord underside or top), world: for a preview line.
    public var lineStart: SIMD3<Double>
    public var lineEnd: SIMD3<Double>
    /// Metres along the span from its start end, after the grid.
    public var distanceAlong: Double
    /// How far the probe is from the line (perpendicular distance for a ray), before the grid.
    public var distance: Double

    /// The snapped position (the fixture's origin), world.
    public var point: SIMD3<Double> { worldTransform.translation }
}

// MARK: - Snapper

public enum TrussSnapper {
    /// Snaps a fixture to the best truss chord near `probe`, or returns nil when none is close.
    ///
    /// - `probe`: where the fixture would be without snapping (a point), or a pointing ray.
    /// - `fixtureWorld`: the fixture's world transform when the drag started; its scale is kept and
    ///   its X axis decides which way along the span it faces.
    /// - `current`: the previous sample's result. While its truss is within the release tolerance
    ///   it is kept (the fixture may change chords on it); otherwise the nearest span within the
    ///   capture tolerance wins.
    public static func snap(_ probe: SnapProbe, in index: TrussSnapIndex, mounting: TrussMounting, fixtureWorld: StageTransform,
                            settings: TrussSnapSettings, current: TrussSnapResult? = nil) -> TrussSnapResult? {
        guard probe.isValid else { return nil }
        if let current, let span = index.span(for: current.trussID),
           let m = measure(span, probe, mounting: mounting),
           m.distance <= tolerance(settings.releaseDistance, settings.releaseAngle, rayDistance: m.rayDistance) {
            return result(span, m, mounting: mounting, fixtureWorld: fixtureWorld, grid: settings.grid)
        }
        var best: (span: TrussSnapIndex.Span, m: Measure, ratio: Double)?
        for span in index.spans where mayReach(span, probe, settings) {
            guard let m = measure(span, probe, mounting: mounting) else { continue }
            let tol = tolerance(settings.captureDistance, settings.captureAngle, rayDistance: m.rayDistance)
            guard m.distance <= tol else { continue }
            let ratio = tol > 0 ? m.distance / tol : 0
            if best == nil || ratio < best!.ratio { best = (span, m, ratio) }
        }
        return best.map { result($0.span, $0.m, mounting: mounting, fixtureWorld: fixtureWorld, grid: settings.grid) }
    }

    /// The command that settles the fixture's parent when its drag ends, applied under the drag's
    /// interaction key so the drag stays one undo step:
    /// - snapped: moved under the truss with `snap.localTransform` (moving the truss then carries it);
    /// - not snapped while hanging under a truss: moved to the top of the scene (its layer), keeping
    ///   its world transform;
    /// - otherwise nil (the parent stays; a fixture in an ordinary group stays in it).
    public static func settleCommand(for nodeID: NodeID, snap: TrussSnapResult?, in document: StageDocument,
                                     actionName: String = "Move") -> (any DocumentCommand)? {
        guard let node = document.node(nodeID) else { return nil }
        if let snap {
            guard document.contains(snap.trussID) else { return nil }
            if node.parent == .node(snap.trussID) {
                return node.transform == snap.localTransform ? nil
                    : SetTransformsCommand.setTransform(snap.localTransform, of: nodeID, actionName: actionName)
            }
            return CompositeCommand(actionName, [
                MoveNodeCommand(nodeID, to: .node(snap.trussID), actionName: actionName),
                SetTransformsCommand.setTransform(snap.localTransform, of: nodeID, actionName: actionName),
            ])
        }
        guard case .node(let parentID) = node.parent, document.node(parentID)?.kind.parametric?.typeID == .truss else { return nil }
        return MoveNodesCommand([nodeID], to: .scene, keepingWorldTransform: true, actionName: actionName)
    }

    // MARK: Internals

    struct Measure {
        var chord: Int
        /// Parameter along the mount line, 0…1.
        var t: Double
        var distance: Double
        /// Distance along a ray probe to the closest point (0 for a point probe).
        var rayDistance: Double
    }

    static func tolerance(_ distance: Double, _ angle: Double, rayDistance: Double) -> Double {
        distance + (angle > 0 ? rayDistance * tan(min(angle, 1.2)) : 0)
    }

    /// Bounding-sphere test with the capture tolerance (conservative).
    static func mayReach(_ span: TrussSnapIndex.Span, _ probe: SnapProbe, _ settings: TrussSnapSettings) -> Bool {
        switch probe {
        case let .point(p):
            return simd_distance(p, span.center) - span.radius <= settings.captureDistance
        case let .ray(o, d):
            guard let dir = SnapMath.normalized(d) else { return false }
            let s = max(simd_dot(span.center - o, dir), 0)
            let gap = simd_distance(span.center, o + s * dir) - span.radius
            return gap <= tolerance(settings.captureDistance, settings.captureAngle, rayDistance: s + span.radius)
        }
    }

    /// The nearest eligible chord of `span` to the probe.
    static func measure(_ span: TrussSnapIndex.Span, _ probe: SnapProbe, mounting: TrussMounting) -> Measure? {
        var best: Measure?
        for (i, line) in span.mountLines(for: mounting) {
            let m: Measure
            switch probe {
            case let .point(p):
                let c = SnapMath.closestPointOnSegment(p, line.start, line.end)
                m = Measure(chord: i, t: c.t, distance: simd_distance(p, c.point), rayDistance: 0)
            case let .ray(o, d):
                guard let dir = SnapMath.normalized(d) else { return nil }
                let c = SnapMath.closestPoints(o, dir, 0...Double.infinity, line.start, line.end - line.start, 0...1)
                m = Measure(chord: i, t: c.t, distance: simd_distance(c.point1, c.point2), rayDistance: c.s)
            }
            guard m.distance.isFinite, m.t.isFinite else { continue }
            if best == nil || m.distance < best!.distance { best = m }
        }
        return best
    }

    static func result(_ span: TrussSnapIndex.Span, _ m: Measure, mounting: TrussMounting, fixtureWorld: StageTransform,
                       grid: AlongTrussGrid) -> TrussSnapResult {
        let length = span.section.length
        let along = grid.snap(m.t * length, section: span.section)
        let line = mounting.isCentred ? span.pickLine : span.mountLine(chord: m.chord, mount: mounting.mount)
        let point = line.start + (along / length) * (line.end - line.start)

        // Axes: X along the span (the way the fixture already faced), Z up (or down when flipped).
        let fixtureX = SnapMath.normalized(fixtureWorld.apply(toVector: SIMD3(1, 0, 0))) ?? span.axis
        let x = simd_dot(fixtureX, span.axis) < 0 ? -span.axis : span.axis
        let z = mounting.isFlipped ? -span.up : span.up
        let y = simd_cross(z, x)
        let s = fixtureWorld.scale
        let world = StageTransform(simd_double4x4(columns: (
            SIMD4(x * (s.x > 0 ? s.x : 1), 0), SIMD4(y * (s.y > 0 ? s.y : 1), 0), SIMD4(z * (s.z > 0 ? s.z : 1), 0), SIMD4(point, 1)
        )))
        return TrussSnapResult(trussID: span.nodeID, chordIndex: m.chord, mounting: mounting, worldTransform: world,
                               localTransform: span.world.inverse * world, lineStart: line.start, lineEnd: line.end,
                               distanceAlong: along, distance: m.distance)
    }
}

// MARK: - Document helper

extension StageDocument {
    /// The world transform of the frame a node's local transform is relative to: its parent's
    /// world transform, or, for a scene root, its layer's elevation. Nil if the node is unknown.
    /// (`world = parentFrame(of: id) * node.transform`.)
    public func parentFrame(of id: NodeID) -> StageTransform? {
        guard let node = node(id) else { return nil }
        return parentFrame(node.parent, nodeLayer: node.layerID)
    }
}
