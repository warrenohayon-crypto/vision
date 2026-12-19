import Foundation
import simd

// 2D curve math for drafting and the plan view (D2-01): flattening, bounds, distance, handles,
// fill loops and triangulation. Pure functions over `Curve2D`, so every device can use them.

/// A point of a curve that tools and dimensions can grab: an end, the centre, or a vertex.
public struct CurveHandle: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable { case start, end, center, mid, vertex }
    public var kind: Kind
    /// Vertex index for ``Kind/vertex`` (polyline points, Bézier anchors); 0 otherwise.
    public var index: Int

    public init(_ kind: Kind, index: Int = 0) { self.kind = kind; self.index = index }

    public static let start = CurveHandle(.start)
    public static let end = CurveHandle(.end)
    public static let center = CurveHandle(.center)
    public static let mid = CurveHandle(.mid)
    public static func vertex(_ i: Int) -> CurveHandle { CurveHandle(.vertex, index: i) }
}

extension Curve2D {
    /// Counter-clockwise sweep of an arc in degrees, in (0, 360]; equal angles mean a full circle.
    /// Each angle is reduced on its own first, so huge angles (±1e308 from a damaged file) can't
    /// overflow the difference; a non-finite angle gives a full circle.
    public static func sweepDegrees(start: Double, end: Double) -> Double {
        guard start.isFinite, end.isFinite else { return 360 }
        var sweep = (end.truncatingRemainder(dividingBy: 360) - start.truncatingRemainder(dividingBy: 360))
            .truncatingRemainder(dividingBy: 360)
        if sweep <= 1e-12 { sweep += 360 }
        return sweep
    }

    /// `degrees` reduced into (−360, 360), so `degrees * π / 180` keeps its precision; 0 if not finite.
    public static func reducedDegrees(_ degrees: Double) -> Double {
        degrees.isFinite ? degrees.truncatingRemainder(dividingBy: 360) : 0
    }

    /// The curve as a polyline whose chords stay within `tolerance` metres of the true curve
    /// (arcs, circles and Béziers; lines and polylines are exact). A closed curve repeats its
    /// first point at the end. Arcs use at most `maxSegments` chords per full turn.
    public func flattened(tolerance: Double = 0.002, maxSegments: Int = 256) -> [SIMD2<Double>] {
        switch self {
        case let .line(start, end):
            return [start, end]
        case let .arc(center, radius, startAngle, endAngle):
            let sweep = Self.sweepDegrees(start: startAngle, end: endAngle)
            return Self.arcPoints(center: center, radius: radius, startDegrees: startAngle, sweepDegrees: sweep,
                                  tolerance: tolerance, maxSegments: maxSegments)
        case let .circle(center, radius):
            return Self.arcPoints(center: center, radius: radius, startDegrees: 0, sweepDegrees: 360,
                                  tolerance: tolerance, maxSegments: maxSegments)
        case let .polyline(points, isClosed):
            guard isClosed, points.count > 2, let first = points.first, points.last != first else { return points }
            return points + [first]
        case let .cubicBezier(points, isClosed):
            var pts = points
            if isClosed, pts.count >= 3, pts.count % 3 == 0, let first = pts.first { pts.append(first) }
            guard pts.count >= 4 else { return pts }
            var out: [SIMD2<Double>] = [pts[0]]
            var i = 0
            while i + 3 < pts.count {
                let p0 = pts[i], c1 = pts[i + 1], c2 = pts[i + 2], p1 = pts[i + 3]
                // Control-polygon length bounds the flattening error; 8–64 pieces per span.
                let hull = simd_distance(p0, c1) + simd_distance(c1, c2) + simd_distance(c2, p1)
                let pieces = (hull / max(tolerance, 1e-6)).squareRoot().rounded(.up)
                let n = pieces.isFinite ? Int(min(64, max(8, pieces))) : 64
                for k in 1...n {
                    let t = Double(k) / Double(n), u = 1 - t
                    out.append(u * u * u * p0 + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * p1)
                }
                i += 3
            }
            return out
        }
    }

    static func arcPoints(center: SIMD2<Double>, radius: Double, startDegrees: Double, sweepDegrees: Double,
                          tolerance: Double, maxSegments: Int) -> [SIMD2<Double>] {
        guard radius > 0, radius.isFinite, center.x.isFinite, center.y.isFinite else { return [center] }
        // Damaged values (NaN tolerance, huge angles) fall back to safe ones: this runs for every
        // curve the plan and the renderer draw, so it must never trap.
        let sweepDegrees = sweepDegrees.isFinite && sweepDegrees > 0 ? min(sweepDegrees, 360) : 360
        let sweep = sweepDegrees * .pi / 180
        let tolerance = tolerance.isFinite && tolerance > 0 ? tolerance : 0.002
        let maxSegments = min(max(maxSegments, 8), 65_536)
        // Chord error r(1 − cos(θ/2)) ≤ tolerance.
        let ratio = min(max(1 - tolerance / radius, -1), 1)
        let byTolerance = 2 * acos(ratio)
        let step = max(byTolerance.isFinite ? byTolerance : 0, 2 * .pi / Double(maxSegments))
        let n = min(max(2, Int((sweep / step).rounded(.up))), maxSegments + 1)
        let s = Self.reducedDegrees(startDegrees) * .pi / 180
        return (0...n).map { k in
            let a = s + sweep * Double(k) / Double(n)
            return center + radius * SIMD2(cos(a), sin(a))
        }
    }

    /// True for curves that enclose an area by themselves (circles, closed polylines and Béziers).
    public var isClosed: Bool {
        switch self {
        case .circle: true
        case let .arc(_, _, s, e): Self.sweepDegrees(start: s, end: e) >= 360 - 1e-9
        case let .polyline(_, closed), let .cubicBezier(_, closed): closed
        case .line: false
        }
    }

    /// Axis-aligned bounds of the curve (exact for lines, polylines and circles; Béziers use
    /// their control points, which contain the curve).
    public var bounds: (min: SIMD2<Double>, max: SIMD2<Double>) {
        let pts: [SIMD2<Double>]
        switch self {
        case let .circle(c, r): return (c - SIMD2(repeating: abs(r)), c + SIMD2(repeating: abs(r)))
        case .arc: pts = flattened(tolerance: 1e-4)
        case let .line(a, b): pts = [a, b]
        case let .polyline(p, _), let .cubicBezier(p, _): pts = p
        }
        guard let first = pts.first else { return (.zero, .zero) }
        return (pts.reduce(first, simd_min), pts.reduce(first, simd_max))
    }

    /// The handles of this curve: ends and vertices, mid-points of lines and arcs, centres of arcs and circles.
    public var handles: [CurveHandle] {
        switch self {
        case .line: [.start, .end, .mid]
        case .arc: [.start, .end, .mid, .center]
        case .circle: [.center]
        case let .polyline(points, _): points.indices.map(CurveHandle.vertex)
        case let .cubicBezier(points, _): stride(from: 0, to: points.count, by: 3).map(CurveHandle.vertex)
        }
    }

    /// Where a handle is, in the curve's plane; nil when the curve has no such handle.
    public func point(at handle: CurveHandle) -> SIMD2<Double>? {
        switch (self, handle.kind) {
        case let (.line(a, _), .start): return a
        case let (.line(_, b), .end): return b
        case let (.line(a, b), .mid): return (a + b) / 2
        case let (.arc(c, r, s, _), .start): return c + r * SIMD2(cos(s * .pi / 180), sin(s * .pi / 180))
        case let (.arc(c, r, _, e), .end): return c + r * SIMD2(cos(e * .pi / 180), sin(e * .pi / 180))
        case let (.arc(c, r, s, e), .mid):
            let m = (Self.reducedDegrees(s) + Self.sweepDegrees(start: s, end: e) / 2) * .pi / 180
            return c + r * SIMD2(cos(m), sin(m))
        case let (.arc(c, _, _, _), .center), let (.circle(c, _), .center): return c
        case let (.polyline(p, _), .vertex), let (.cubicBezier(p, _), .vertex):
            return p.indices.contains(handle.index) ? p[handle.index] : nil
        case let (.polyline(p, closed), .start): return closed ? nil : p.first
        case let (.polyline(p, closed), .end): return closed ? nil : p.last
        default: return nil
        }
    }

    /// The curve moved by `offset`.
    public func translated(by offset: SIMD2<Double>) -> Curve2D {
        switch self {
        case let .line(a, b): .line(start: a + offset, end: b + offset)
        case let .arc(c, r, s, e): .arc(center: c + offset, radius: r, startAngle: s, endAngle: e)
        case let .circle(c, r): .circle(center: c + offset, radius: r)
        case let .polyline(p, closed): .polyline(points: p.map { $0 + offset }, isClosed: closed)
        case let .cubicBezier(p, closed): .cubicBezier(points: p.map { $0 + offset }, isClosed: closed)
        }
    }

    /// Distance from `p` to the curve (to its outline, not its inside).
    public func distance(to p: SIMD2<Double>, tolerance: Double = 0.001) -> Double {
        switch self {
        case let .circle(c, r): return abs(simd_distance(p, c) - r)
        case let .line(a, b): return CurveMath.distance(p, toSegment: a, b)
        default:
            let pts = flattened(tolerance: tolerance)
            guard pts.count > 1 else { return pts.first.map { simd_distance($0, p) } ?? .infinity }
            var best = Double.infinity
            for i in 1..<pts.count { best = min(best, CurveMath.distance(p, toSegment: pts[i - 1], pts[i])) }
            return best
        }
    }
}

/// Small 2D helpers shared by the drafting code.
public enum CurveMath {
    public static func distance(_ p: SIMD2<Double>, toSegment a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a
        let len2 = simd_length_squared(ab)
        let t = len2 > 0 ? min(max(simd_dot(p - a, ab) / len2, 0), 1) : 0
        return simd_distance(p, a + t * ab)
    }

    /// Signed area of a polygon (positive when counter-clockwise).
    public static func signedArea(_ polygon: [SIMD2<Double>]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var sum = 0.0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    /// Closed loops formed by `curves`, flattened: closed curves on their own, plus open curves
    /// joined end to start when their ends meet within `joinTolerance` (the way DXF export chains
    /// curves for a HATCH, so the screen fill matches the exported one). Points are not repeated
    /// at the end of a loop.
    public static func closedLoops(_ curves: [Curve2D], tolerance: Double = 0.002, joinTolerance: Double = 1e-6) -> [[SIMD2<Double>]] {
        var loops: [[SIMD2<Double>]] = []
        var chain: [SIMD2<Double>] = []
        func closeChainIfLoop() {
            if chain.count > 3, let f = chain.first, let l = chain.last, simd_distance(f, l) <= joinTolerance {
                loops.append(Array(chain.dropLast()))
            }
            chain = []
        }
        for curve in curves {
            let pts = curve.flattened(tolerance: tolerance)
            if curve.isClosed {
                closeChainIfLoop()
                if pts.count > 3 { loops.append(Array(pts.dropLast())) }
                continue
            }
            guard let first = pts.first else { continue }
            if let last = chain.last, simd_distance(last, first) <= joinTolerance {
                chain += pts.dropFirst()
            } else {
                closeChainIfLoop()
                chain = pts
            }
        }
        closeChainIfLoop()
        return loops
    }

    /// Triangles (index triples into `polygon`) covering a simple polygon, by ear clipping.
    /// Either winding; self-intersecting input gives a best-effort result. Polygons with more
    /// than `fanAbove` points are fanned from the first point (exact only when convex), which
    /// keeps huge imported hatches O(n).
    public static func triangulate(_ polygon: [SIMD2<Double>], fanAbove: Int = 4096) -> [Int] {
        let n = polygon.count
        guard n >= 3 else { return [] }
        if n > fanAbove { return (1..<(n - 1)).flatMap { [0, $0, $0 + 1] } }
        let ccw = signedArea(polygon) >= 0
        var remaining = Array(0..<n)
        var out: [Int] = []
        out.reserveCapacity((n - 2) * 3)
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        func inside(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Bool {
            cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
        }
        var guardCount = 0
        var i = 0
        while remaining.count > 3 && guardCount < 2 * remaining.count + 8 {
            let m = remaining.count
            let ia = remaining[(i + m - 1) % m], ib = remaining[i % m], ic = remaining[(i + 1) % m]
            var a = polygon[ia], b = polygon[ib], c = polygon[ic]
            if !ccw { swap(&a, &c) }
            var isEar = cross(a, b, c) > 1e-18
            if isEar {
                for j in remaining where j != ia && j != ib && j != ic {
                    if inside(polygon[j], a, b, c) { isEar = false; break }
                }
            }
            if isEar {
                out += [ia, ib, ic]
                remaining.remove(at: i % m)
                guardCount = 0
                if i >= remaining.count { i = 0 }
            } else {
                i = (i + 1) % m
                guardCount += 1
            }
        }
        if remaining.count == 3 {
            out += remaining
        } else if remaining.count > 3 {
            // Degenerate rest (self-intersection): fan it so something is drawn.
            for k in 1..<(remaining.count - 1) { out += [remaining[0], remaining[k], remaining[k + 1]] }
        }
        return out
    }
}
