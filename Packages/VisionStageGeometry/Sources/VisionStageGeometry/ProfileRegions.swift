import Foundation
import simd
import VisionStageCore

/// One piece of a profile: an outer loop (counter-clockwise) and the holes inside it (clockwise).
public struct ProfileRegion: Sendable, Equatable {
    public var outer: [SIMD2<Double>]
    public var holes: [[SIMD2<Double>]]

    public var loops: [[SIMD2<Double>]] { [outer] + holes }
    public var area: Double { CurveMath.signedArea(outer) + holes.reduce(0) { $0 + CurveMath.signedArea($1) } }
    public var vertexCount: Int { loops.reduce(0) { $0 + $1.count } }

    /// Area centroid of the outer loop (the point a taper scales about).
    public var centroid: SIMD2<Double> {
        var a = 0.0, c = SIMD2<Double>.zero
        for i in outer.indices {
            let p = outer[i], q = outer[(i + 1) % outer.count]
            let cross = p.x * q.y - q.x * p.y
            a += cross; c += (p + q) * cross
        }
        guard abs(a) > 1e-18 else { return outer.reduce(.zero, +) / Double(max(outer.count, 1)) }
        return c / (3 * a)
    }
}

/// Turns profile curves into regions: flattens them into closed loops, rejects crossings, and
/// nests the loops (a loop inside an odd number of loops is a hole of the smallest loop around it).
public enum ProfileRegions {
    public static func regions(of curves: [Curve2D], tolerance: Double = Extrusion.defaultTolerance) throws -> [ProfileRegion] {
        var loops = CurveMath.closedLoops(curves, tolerance: tolerance, joinTolerance: 1e-6).map(cleaned).filter {
            $0.count >= 3 && abs(CurveMath.signedArea($0)) > 1e-12
        }
        guard !loops.isEmpty else { throw SolidError.noClosedProfile }
        if hasCrossings(loops) { throw SolidError.selfIntersectingProfile }

        // Nesting depth of each loop (loops don't cross, so one vertex decides containment).
        let areas = loops.map { abs(CurveMath.signedArea($0)) }
        let boxes = loops.map(box)
        var parents = [Int?](repeating: nil, count: loops.count)
        var depth = [Int](repeating: 0, count: loops.count)
        for i in loops.indices {
            let p = loops[i][0]
            var smallest: Int?
            for j in loops.indices where j != i && areas[j] > areas[i] {
                guard boxes[j].contains(p), contains(loops[j], p) else { continue }
                depth[i] += 1
                if smallest.map({ areas[j] < areas[$0] }) ?? true { smallest = j }
            }
            parents[i] = smallest
        }
        var regions: [Int: ProfileRegion] = [:]
        for i in loops.indices where depth[i] % 2 == 0 {
            if CurveMath.signedArea(loops[i]) < 0 { loops[i].reverse() }
            regions[i] = ProfileRegion(outer: loops[i], holes: [])
        }
        for i in loops.indices where depth[i] % 2 == 1 {
            guard let parent = parents[i] else { continue }
            var hole = loops[i]
            if CurveMath.signedArea(hole) > 0 { hole.reverse() }
            regions[parent]?.holes.append(hole)
        }
        return regions.keys.sorted().compactMap { regions[$0] }
    }

    /// Drops repeated points (closing point included).
    static func cleaned(_ loop: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        out.reserveCapacity(loop.count)
        for p in loop where out.last.map({ simd_distance_squared($0, p) > 1e-20 }) ?? true { out.append(p) }
        while out.count > 1, let f = out.first, let l = out.last, simd_distance_squared(f, l) <= 1e-20 { out.removeLast() }
        return out
    }

    struct Box {
        var min: SIMD2<Double>, max: SIMD2<Double>
        func contains(_ p: SIMD2<Double>) -> Bool { p.x >= min.x && p.x <= max.x && p.y >= min.y && p.y <= max.y }
    }

    static func box(_ loop: [SIMD2<Double>]) -> Box {
        Box(min: loop.reduce(loop[0], simd_min), max: loop.reduce(loop[0], simd_max))
    }

    /// Even-odd point in polygon.
    static func contains(_ polygon: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// True when two non-adjacent edges of the loops touch or cross. A sweep over edges sorted by
    /// their left end keeps it near O(n log n) for ordinary profiles.
    static func hasCrossings(_ loops: [[SIMD2<Double>]]) -> Bool {
        struct Edge { var a: SIMD2<Double>, b: SIMD2<Double>, loop: Int, index: Int, count: Int, minX: Double, maxX: Double }
        var edges: [Edge] = []
        for (l, loop) in loops.enumerated() {
            for i in loop.indices {
                let a = loop[i], b = loop[(i + 1) % loop.count]
                edges.append(Edge(a: a, b: b, loop: l, index: i, count: loop.count, minX: min(a.x, b.x), maxX: max(a.x, b.x)))
            }
        }
        edges.sort { $0.minX < $1.minX }
        for i in edges.indices {
            let e = edges[i]
            var j = i + 1
            while j < edges.count, edges[j].minX <= e.maxX {
                let f = edges[j]
                j += 1
                if e.loop == f.loop {
                    let d = abs(e.index - f.index)
                    if d == 1 || d == e.count - 1 { continue }   // neighbours share a vertex
                }
                if max(min(e.a.y, e.b.y), min(f.a.y, f.b.y)) > min(max(e.a.y, e.b.y), max(f.a.y, f.b.y)) { continue }
                if segmentsTouch(e.a, e.b, f.a, f.b) { return true }
            }
        }
        return false
    }

    static func segmentsTouch(_ p1: SIMD2<Double>, _ p2: SIMD2<Double>, _ q1: SIMD2<Double>, _ q2: SIMD2<Double>) -> Bool {
        func orient(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let scale = max(simd_length_squared(p2 - p1), simd_length_squared(q2 - q1))
        let eps = 1e-14 * scale
        let d1 = orient(q1, q2, p1), d2 = orient(q1, q2, p2), d3 = orient(p1, p2, q1), d4 = orient(p1, p2, q2)
        if ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps)) && ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps)) { return true }
        func onSegment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>, _ d: Double) -> Bool {
            abs(d) <= eps && p.x >= min(a.x, b.x) - 1e-12 && p.x <= max(a.x, b.x) + 1e-12
                && p.y >= min(a.y, b.y) - 1e-12 && p.y <= max(a.y, b.y) + 1e-12
        }
        return onSegment(q1, q2, p1, d1) || onSegment(q1, q2, p2, d2) || onSegment(p1, p2, q1, d3) || onSegment(p1, p2, q2, d4)
    }
}
