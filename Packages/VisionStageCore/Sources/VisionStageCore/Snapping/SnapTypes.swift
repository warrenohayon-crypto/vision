import Foundation
import simd

/// The kinds of snap point. `allCases` order is the default priority (first wins ties).
public enum SnapKind: String, Sendable, Codable, CaseIterable, Hashable {
    /// A vertex: segment and arc ends, mesh vertices, explicit markers.
    case endpoint
    /// Where two segments, arcs or curves cross.
    case intersection
    /// The middle of a segment or an arc.
    case midpoint
    /// The centre of an arc or circle, or an explicit centre marker.
    case center
    /// A point at a multiple of ``SnapSettings/alongLineStep`` from either end of a segment.
    case alongLine
    /// A point on a mesh face (closest point, or where a ray hits it).
    case face
    /// A node of the working-plane grid.
    case grid
}

/// What the user is pointing with.
public enum SnapProbe: Sendable, Equatable {
    /// A 3D position: Mac and iPad cursor on the working plane, or a pinched hand on the headset.
    case point(SIMD3<Double>)
    /// A ray: headset gaze or a pointer ray. `direction` need not be normalised.
    case ray(origin: SIMD3<Double>, direction: SIMD3<Double>)
}

/// A circular arc in 3D. Angles run counter-clockwise about ``normal`` from ``startDirection``.
public struct SnapArc: Sendable, Equatable {
    public var center: SIMD3<Double>
    /// Unit normal of the arc's plane.
    public var normal: SIMD3<Double>
    public var radius: Double
    /// Unit vector in the plane from the centre towards the start point.
    public var startDirection: SIMD3<Double>
    /// Sweep in radians, in (0, 2π]. 2π (or more) is a full circle.
    public var sweep: Double

    public init(center: SIMD3<Double>, normal: SIMD3<Double>, radius: Double, startDirection: SIMD3<Double>, sweep: Double) {
        self.center = center; self.normal = normal; self.radius = radius
        self.startDirection = startDirection; self.sweep = sweep
    }

    /// A full circle in the plane with `normal`.
    public static func circle(center: SIMD3<Double>, radius: Double, normal: SIMD3<Double> = SIMD3(0, 0, 1)) -> SnapArc {
        let n = SnapMath.normalized(normal) ?? SIMD3(0, 0, 1)
        return SnapArc(center: center, normal: n, radius: radius, startDirection: SnapMath.anyPerpendicular(to: n), sweep: 2 * .pi)
    }

    public var isFullCircle: Bool { sweep >= 2 * .pi - 1e-12 }
    var perpendicular: SIMD3<Double> { simd_cross(normal, startDirection) }

    public func point(atAngle angle: Double) -> SIMD3<Double> {
        center + radius * (cos(angle) * startDirection + sin(angle) * perpendicular)
    }
    public var startPoint: SIMD3<Double> { point(atAngle: 0) }
    public var endPoint: SIMD3<Double> { point(atAngle: min(sweep, 2 * .pi)) }
    public var midPoint: SIMD3<Double> { point(atAngle: min(sweep, 2 * .pi) / 2) }

    /// The angle of `p` (projected into the plane) from the start, in [0, 2π).
    func angle(of p: SIMD3<Double>) -> Double {
        let d = p - center
        var a = atan2(simd_dot(d, perpendicular), simd_dot(d, startDirection))
        if a < 0 { a += 2 * .pi }
        return a
    }

    func contains(angle a: Double, tolerance: Double = 1e-9) -> Bool {
        isFullCircle || a <= sweep + tolerance || a >= 2 * .pi - tolerance
    }

    var isValid: Bool {
        radius > 0 && radius.isFinite && sweep > 0 && simd_length(normal) > 0.5 && simd_length(startDirection) > 0.5
    }
}

/// One piece of snappable geometry in world space (metres, Z up).
public struct SnapPrimitive: Sendable, Equatable {
    public enum Shape: Sendable, Equatable {
        /// A point that snaps as the given kind (for example an insertion point as ``SnapKind/endpoint``
        /// or an object's centre as ``SnapKind/center``).
        case marker(SIMD3<Double>, kind: SnapKind)
        case segment(SIMD3<Double>, SIMD3<Double>)
        case arc(SnapArc)
        /// A smooth curve flattened to a polyline (e.g. a Bézier): its two ends snap as endpoints
        /// and it takes part in intersections, but its inner vertices are not snap points.
        case curve([SIMD3<Double>])
        /// A face triangle, for ``SnapKind/face``.
        case triangle(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
    }

    public var shape: Shape
    /// The node the geometry belongs to, so a UI can highlight it.
    public var owner: NodeID?

    public init(_ shape: Shape, owner: NodeID? = nil) {
        self.shape = shape; self.owner = owner
    }

    public static func segment(_ a: SIMD3<Double>, _ b: SIMD3<Double>, owner: NodeID? = nil) -> SnapPrimitive {
        SnapPrimitive(.segment(a, b), owner: owner)
    }
    public static func arc(_ arc: SnapArc, owner: NodeID? = nil) -> SnapPrimitive { SnapPrimitive(.arc(arc), owner: owner) }
    public static func marker(_ p: SIMD3<Double>, kind: SnapKind = .endpoint, owner: NodeID? = nil) -> SnapPrimitive {
        SnapPrimitive(.marker(p, kind: kind), owner: owner)
    }
    public static func triangle(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, owner: NodeID? = nil) -> SnapPrimitive {
        SnapPrimitive(.triangle(a, b, c), owner: owner)
    }
}

/// A regular grid on a working plane (default: the XY ground plane at Z = 0).
public struct SnapGrid: Sendable, Equatable {
    public var origin: SIMD3<Double>
    /// Unit vector of the grid's first axis.
    public var uAxis: SIMD3<Double>
    /// Unit vector of the grid's second axis (perpendicular to ``uAxis``).
    public var vAxis: SIMD3<Double>
    /// Spacing along u and v, metres. Non-positive spacing disables the grid.
    public var spacing: SIMD2<Double>

    public init(origin: SIMD3<Double> = .zero, uAxis: SIMD3<Double> = SIMD3(1, 0, 0), vAxis: SIMD3<Double> = SIMD3(0, 1, 0),
                spacing: SIMD2<Double>) {
        self.origin = origin; self.uAxis = uAxis; self.vAxis = vAxis; self.spacing = spacing
    }

    public init(spacing: Double, origin: SIMD3<Double> = .zero) {
        self.init(origin: origin, spacing: SIMD2(spacing, spacing))
    }

    public var normal: SIMD3<Double> { SnapMath.normalized(simd_cross(uAxis, vAxis)) ?? SIMD3(0, 0, 1) }

    var isValid: Bool {
        spacing.x > 0 && spacing.y > 0 && spacing.x.isFinite && spacing.y.isFinite
            && simd_length(uAxis) > 0.5 && simd_length(vAxis) > 0.5 && simd_length(simd_cross(uAxis, vAxis)) > 1e-9
    }

    /// The grid node nearest to `p` (projected onto the plane along the normal).
    public func nearestNode(to p: SIMD3<Double>) -> SIMD3<Double>? {
        guard isValid else { return nil }
        let d = p - origin
        let i = (simd_dot(d, uAxis) / spacing.x).rounded()
        let j = (simd_dot(d, vAxis) / spacing.y).rounded()
        let node = origin + i * spacing.x * uAxis + j * spacing.y * vAxis
        return node.x.isFinite && node.y.isFinite && node.z.isFinite ? node : nil
    }
}

/// How candidates are ordered.
public enum SnapRanking: Sendable, Equatable {
    /// Nearest first; ties broken by ``SnapSettings/priority``.
    case distance
    /// Higher-priority kinds first (an endpoint beats a nearer grid node), then nearest. This is
    /// how desktop CAD behaves.
    case priorityThenDistance
}

/// Tolerances and filters. Use different values per device, e.g. ``coarse`` on the headset and
/// ``precise(tolerance:)`` on the Mac with the tolerance derived from a few screen pixels.
public struct SnapSettings: Sendable, Equatable {
    public var enabledKinds: Set<SnapKind>
    /// Maximum distance, metres, from the probe to a candidate (perpendicular distance for a ray).
    public var tolerance: Double
    /// For ray probes: if set, candidates are accepted and ranked by the angle (radians) between
    /// the ray and the direction to the candidate instead of by ``tolerance``, so far-away targets
    /// are as easy to hit as near ones.
    public var angularTolerance: Double?
    public var grid: SnapGrid?
    /// Step, metres, for ``SnapKind/alongLine``; nil or ≤ 0 disables it.
    public var alongLineStep: Double?
    public var ranking: SnapRanking
    /// Kind order used for ties and for ``SnapRanking/priorityThenDistance``; kinds left out rank last.
    public var priority: [SnapKind]
    public var maxCandidates: Int
    /// Two lines closer than this, metres, are treated as intersecting.
    public var intersectionTolerance: Double

    public init(enabledKinds: Set<SnapKind> = Set(SnapKind.allCases), tolerance: Double, angularTolerance: Double? = nil,
                grid: SnapGrid? = nil, alongLineStep: Double? = nil, ranking: SnapRanking = .distance,
                priority: [SnapKind] = SnapKind.allCases, maxCandidates: Int = 16, intersectionTolerance: Double = 1e-6) {
        self.enabledKinds = enabledKinds; self.tolerance = tolerance; self.angularTolerance = angularTolerance
        self.grid = grid; self.alongLineStep = alongLineStep; self.ranking = ranking; self.priority = priority
        self.maxCandidates = maxCandidates; self.intersectionTolerance = intersectionTolerance
    }

    /// Headset defaults: 5 cm, or 2° along a gaze ray; CAD-style priority.
    public static var coarse: SnapSettings {
        SnapSettings(tolerance: 0.05, angularTolerance: 2 * .pi / 180, ranking: .priorityThenDistance)
    }

    /// Mac/iPad defaults: a small tolerance (pass the size of a few pixels at the current zoom).
    public static func precise(tolerance: Double = 0.005) -> SnapSettings {
        SnapSettings(tolerance: tolerance, ranking: .distance)
    }

    func priorityIndex(_ kind: SnapKind) -> Int { priority.firstIndex(of: kind) ?? priority.count }
}

/// A possible snap point, ranked by ``SnapEngine/candidates(for:in:settings:)``.
public struct SnapCandidate: Sendable, Equatable {
    public var kind: SnapKind
    /// The snapped position, world metres.
    public var point: SIMD3<Double>
    /// Metres from the probe point, or perpendicular distance from a ray probe.
    public var distance: Double
    /// Radians between a ray probe and the direction to the point; nil for point probes.
    public var angularDistance: Double?
    /// Indices into the primitive array that produced the point (two for an intersection,
    /// several when segments share an end). Empty for grid points.
    public var sources: [Int]
    /// Face normal for ``SnapKind/face``.
    public var normal: SIMD3<Double>?
    /// For ``SnapKind/alongLine``: metres from the segment's first point.
    public var distanceAlong: Double?

    public init(kind: SnapKind, point: SIMD3<Double>, distance: Double, angularDistance: Double? = nil, sources: [Int] = [],
                normal: SIMD3<Double>? = nil, distanceAlong: Double? = nil) {
        self.kind = kind; self.point = point; self.distance = distance; self.angularDistance = angularDistance
        self.sources = sources; self.normal = normal; self.distanceAlong = distanceAlong
    }
}
