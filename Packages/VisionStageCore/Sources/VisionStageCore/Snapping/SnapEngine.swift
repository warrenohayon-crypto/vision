import Foundation
import simd

/// Snap candidates as pure functions over geometry, shared by every device.
///
/// ```swift
/// let ranked = SnapEngine.candidates(for: .point(cursor), in: primitives, settings: .precise(tolerance: pixelSize * 8))
/// let target = ranked.first?.point ?? cursor
/// ```
///
/// Each per-kind function returns only candidates within tolerance, unsorted.
/// ``candidates(for:in:settings:)`` combines the enabled kinds, merges duplicates, ranks them and
/// truncates to ``SnapSettings/maxCandidates``. Intersections are found pairwise, so pass geometry
/// near the probe (for example from a spatial query), not a whole document.
public enum SnapEngine {
    /// All enabled candidates, ranked best first.
    public static func candidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        guard probe.isValid else { return [] }
        let kinds = settings.enabledKinds
        var all: [SnapCandidate] = []
        all += markerCandidates(for: probe, in: primitives, settings: settings)
        if kinds.contains(.endpoint) { all += endpointCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.midpoint) { all += midpointCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.center) { all += centerCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.intersection) { all += intersectionCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.alongLine) { all += alongLineCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.face) { all += faceCandidates(for: probe, in: primitives, settings: settings) }
        if kinds.contains(.grid), let grid = settings.grid { all += gridCandidates(for: probe, grid: grid, settings: settings) }
        let ranked = rank(merge(all.filter { kinds.contains($0.kind) }), settings: settings, probe: probe)
        return Array(ranked.prefix(max(settings.maxCandidates, 0)))
    }

    /// The best candidate, or nil when nothing is within tolerance.
    public static func bestCandidate(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> SnapCandidate? {
        var s = settings
        s.maxCandidates = 1
        return candidates(for: probe, in: primitives, settings: s).first
    }

    // MARK: - Per kind

    /// Segment and arc ends, curve ends and triangle vertices.
    public static func endpointCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        var out: [SnapCandidate] = []
        for (i, prim) in primitives.enumerated() {
            let points: [SIMD3<Double>]
            switch prim.shape {
            case let .segment(a, b): points = [a, b]
            case let .arc(arc): points = arc.isValid && !arc.isFullCircle ? [arc.startPoint, arc.endPoint] : []
            case let .curve(pts): points = [pts.first, pts.last].compactMap { $0 }
            case let .triangle(a, b, c): points = [a, b, c]
            case .marker: points = []
            }
            for p in points { accept(.endpoint, p, sources: [i], probe: probe, settings: settings, into: &out) }
        }
        return out
    }

    /// Explicit markers, with the kind each marker carries.
    public static func markerCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        var out: [SnapCandidate] = []
        for (i, prim) in primitives.enumerated() {
            if case let .marker(p, kind) = prim.shape, settings.enabledKinds.contains(kind) {
                accept(kind, p, sources: [i], probe: probe, settings: settings, into: &out)
            }
        }
        return out
    }

    /// Midpoints of segments and of (partial) arcs.
    public static func midpointCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        var out: [SnapCandidate] = []
        for (i, prim) in primitives.enumerated() {
            switch prim.shape {
            case let .segment(a, b) where simd_distance(a, b) > SnapMath.epsilon:
                accept(.midpoint, (a + b) / 2, sources: [i], probe: probe, settings: settings, into: &out)
            case let .arc(arc) where arc.isValid && !arc.isFullCircle:
                accept(.midpoint, arc.midPoint, sources: [i], probe: probe, settings: settings, into: &out)
            default: break
            }
        }
        return out
    }

    /// Centres of arcs and circles.
    public static func centerCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        var out: [SnapCandidate] = []
        for (i, prim) in primitives.enumerated() {
            if case let .arc(arc) = prim.shape, arc.isValid {
                accept(.center, arc.center, sources: [i], probe: probe, settings: settings, into: &out)
            }
        }
        return out
    }

    /// Crossings between segments, arcs and curves (pairs from different primitives).
    public static func intersectionCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        enum Piece {
            case line(SIMD3<Double>, SIMD3<Double>), arc(SnapArc)
            func hasEnd(at p: SIMD3<Double>, tolerance: Double) -> Bool {
                switch self {
                case let .line(a, b): return simd_distance(a, p) <= tolerance || simd_distance(b, p) <= tolerance
                case let .arc(arc): return !arc.isFullCircle && (simd_distance(arc.startPoint, p) <= tolerance || simd_distance(arc.endPoint, p) <= tolerance)
                }
            }
        }
        // Only geometry that passes within tolerance of the probe can carry an intersection within
        // tolerance, so filter first (when the tolerance is metric).
        let metric = !probe.usesAngle(settings)
        var pieces: [(source: Int, piece: Piece)] = []
        for (i, prim) in primitives.enumerated() {
            switch prim.shape {
            case let .segment(a, b):
                if !metric || probe.distance(toSegment: a, b) <= settings.tolerance { pieces.append((i, .line(a, b))) }
            case let .curve(pts):
                for (a, b) in zip(pts, pts.dropFirst()) where !metric || probe.distance(toSegment: a, b) <= settings.tolerance {
                    pieces.append((i, .line(a, b)))
                }
            case let .arc(arc) where arc.isValid:
                if !metric || probe.distance(toArc: arc) <= settings.tolerance { pieces.append((i, .arc(arc))) }
            default: break
            }
        }
        var out: [SnapCandidate] = []
        let tol = settings.intersectionTolerance
        for x in 0..<pieces.count {
            for y in (x + 1)..<pieces.count where pieces[x].source != pieces[y].source {
                let points: [SIMD3<Double>]
                switch (pieces[x].piece, pieces[y].piece) {
                case let (.line(a0, a1), .line(b0, b1)):
                    points = SnapMath.intersection(segment: a0, a1, segment: b0, b1, tolerance: tol).map { [$0] } ?? []
                case let (.line(a, b), .arc(arc)), let (.arc(arc), .line(a, b)):
                    points = SnapMath.intersections(segment: a, b, arc: arc, tolerance: tol)
                case let (.arc(a), .arc(b)):
                    points = SnapMath.intersections(arc: a, arc: b, tolerance: tol)
                }
                let sources = [pieces[x].source, pieces[y].source].sorted()
                // Pieces that only meet end to end (a polyline corner, a shared mesh vertex) are an
                // endpoint, not a crossing; a T-junction (end of one, middle of the other) still counts.
                for p in points where !(pieces[x].piece.hasEnd(at: p, tolerance: tol) && pieces[y].piece.hasEnd(at: p, tolerance: tol)) {
                    accept(.intersection, p, sources: sources, probe: probe, settings: settings, into: &out)
                }
            }
        }
        return out
    }

    /// Points at whole multiples of ``SnapSettings/alongLineStep`` from either end of each segment,
    /// nearest to the probe. Points at the ends themselves are left to ``SnapKind/endpoint``.
    public static func alongLineCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        guard let step = settings.alongLineStep, step > 0, step.isFinite else { return [] }
        var out: [SnapCandidate] = []
        for (i, prim) in primitives.enumerated() {
            guard case let .segment(a, b) = prim.shape else { continue }
            let length = simd_distance(a, b)
            guard length > step * 1e-9, length.isFinite else { continue }
            let dir = (b - a) / length
            let foot = probe.closestParameter(onSegment: a, b) * length
            let fromStart = (foot / step).rounded() * step
            let fromEnd = length - ((length - foot) / step).rounded() * step
            let eps = step * 1e-9
            var used: [Double] = []
            for s in [fromStart, fromEnd] where s > eps && s < length - eps && !used.contains(where: { Swift.abs($0 - s) <= eps }) {
                used.append(s)
                accept(.alongLine, a + s * dir, sources: [i], probe: probe, settings: settings, into: &out, distanceAlong: s)
            }
        }
        return out
    }

    /// The nearest point on a face: the closest point to a point probe, or the first hit of a ray.
    /// At most one candidate (faces in front hide faces behind).
    public static func faceCandidates(for probe: SnapProbe, in primitives: [SnapPrimitive], settings: SnapSettings) -> [SnapCandidate] {
        var best: (point: SIMD3<Double>, key: Double, source: Int, normal: SIMD3<Double>)?
        for (i, prim) in primitives.enumerated() {
            guard case let .triangle(a, b, c) = prim.shape, let n = SnapMath.normalized(simd_cross(b - a, c - a)) else { continue }
            switch probe {
            case let .point(p):
                let q = SnapMath.closestPointOnTriangle(p, a, b, c)
                let d = simd_distance(p, q)
                if best == nil || d < best!.key { best = (q, d, i, n) }
            case let .ray(origin, direction):
                guard let dir = SnapMath.normalized(direction),
                      let t = SnapMath.rayTriangle(origin: origin, direction: dir, a, b, c) else { continue }
                if best == nil || t < best!.key { best = (origin + t * dir, t, i, n) }
            }
        }
        guard let best else { return [] }
        var out: [SnapCandidate] = []
        // Report the normal facing the probe.
        var normal = best.normal
        if case let .point(p) = probe, simd_dot(p - best.point, normal) < 0 { normal = -normal }
        if case let .ray(_, direction) = probe, simd_dot(direction, normal) > 0 { normal = -normal }
        accept(.face, best.point, sources: [best.source], probe: probe, settings: settings, into: &out, normal: normal)
        return out
    }

    /// The grid node nearest to the probe: a point is projected onto the grid plane; a ray is
    /// intersected with it.
    public static func gridCandidates(for probe: SnapProbe, grid: SnapGrid, settings: SnapSettings) -> [SnapCandidate] {
        guard grid.isValid else { return [] }
        let onPlane: SIMD3<Double>
        switch probe {
        case let .point(p): onPlane = p
        case let .ray(origin, direction):
            guard let t = SnapMath.rayPlane(origin: origin, direction: direction, planePoint: grid.origin, normal: grid.normal) else { return [] }
            onPlane = origin + t * direction
        }
        guard let node = grid.nearestNode(to: onPlane) else { return [] }
        var out: [SnapCandidate] = []
        accept(.grid, node, sources: [], probe: probe, settings: settings, into: &out)
        return out
    }

    // MARK: - Ranking

    private static func accept(_ kind: SnapKind, _ point: SIMD3<Double>, sources: [Int], probe: SnapProbe, settings: SnapSettings,
                               into out: inout [SnapCandidate], normal: SIMD3<Double>? = nil, distanceAlong: Double? = nil) {
        guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return }
        let (distance, angle) = probe.measure(point)
        if probe.usesAngle(settings) {
            guard let angle, angle <= settings.angularTolerance! else { return }
        } else {
            guard distance <= settings.tolerance else { return }
        }
        out.append(SnapCandidate(kind: kind, point: point, distance: distance, angularDistance: angle, sources: sources,
                                 normal: normal, distanceAlong: distanceAlong))
    }

    /// Merges candidates of the same kind at the same point (e.g. two segments sharing an end).
    static func merge(_ candidates: [SnapCandidate]) -> [SnapCandidate] {
        var out: [SnapCandidate] = []
        for c in candidates {
            if let j = out.firstIndex(where: { $0.kind == c.kind && simd_distance($0.point, c.point) <= 1e-9 }) {
                out[j].sources = Array(Set(out[j].sources + c.sources)).sorted()
            } else {
                out.append(c)
            }
        }
        return out
    }

    static func rank(_ candidates: [SnapCandidate], settings: SnapSettings, probe: SnapProbe) -> [SnapCandidate] {
        let angular = probe.usesAngle(settings)
        func key(_ c: SnapCandidate) -> Double { angular ? (c.angularDistance ?? .infinity) : c.distance }
        return candidates.sorted { l, r in
            let pl = settings.priorityIndex(l.kind), pr = settings.priorityIndex(r.kind)
            let kl = key(l), kr = key(r)
            switch settings.ranking {
            case .distance:
                if kl != kr { return kl < kr }
                if pl != pr { return pl < pr }
            case .priorityThenDistance:
                if pl != pr { return pl < pr }
                if kl != kr { return kl < kr }
            }
            if l.sources != r.sources { return l.sources.lexicographicallyPrecedes(r.sources) }
            return (l.point.x, l.point.y, l.point.z) < (r.point.x, r.point.y, r.point.z)
        }
    }
}

// MARK: - Probe measurements

extension SnapProbe {
    var isValid: Bool {
        switch self {
        case let .point(p): return p.x.isFinite && p.y.isFinite && p.z.isFinite
        case let .ray(o, d): return o.x.isFinite && o.y.isFinite && o.z.isFinite && SnapMath.normalized(d) != nil
        }
    }

    func usesAngle(_ settings: SnapSettings) -> Bool {
        if case .ray = self, settings.angularTolerance != nil { return true }
        return false
    }

    /// Distance (metres) and, for rays, angle (radians) from the probe to `q`.
    func measure(_ q: SIMD3<Double>) -> (distance: Double, angle: Double?) {
        switch self {
        case let .point(p):
            return (simd_distance(p, q), nil)
        case let .ray(origin, direction):
            let dir = SnapMath.normalized(direction) ?? SIMD3(0, 0, -1)
            let v = q - origin
            let t = max(simd_dot(v, dir), 0)
            let perpendicular = simd_distance(q, origin + t * dir)
            guard let unit = SnapMath.normalized(v) else { return (0, 0) }
            return (perpendicular, acos(min(max(simd_dot(unit, dir), -1), 1)))
        }
    }

    func distance(toSegment a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        switch self {
        case let .point(p):
            return simd_distance(p, SnapMath.closestPointOnSegment(p, a, b).point)
        case let .ray(origin, direction):
            let r = SnapMath.closestPoints(origin, SnapMath.normalized(direction) ?? .zero, 0...Double.infinity, a, b - a, 0...1)
            return simd_distance(r.point1, r.point2)
        }
    }

    func distance(toArc arc: SnapArc) -> Double {
        switch self {
        case let .point(p):
            return simd_distance(p, SnapMath.closestPointOnArc(p, arc))
        case .ray:
            return 0 // no cheap exact bound: never filter arcs out for rays
        }
    }

    /// Parameter t ∈ [0, 1] of the point on segment ab nearest to the probe.
    func closestParameter(onSegment a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        switch self {
        case let .point(p):
            return SnapMath.closestPointOnSegment(p, a, b).t
        case let .ray(origin, direction):
            return SnapMath.closestPoints(origin, SnapMath.normalized(direction) ?? .zero, 0...Double.infinity, a, b - a, 0...1).t
        }
    }
}
