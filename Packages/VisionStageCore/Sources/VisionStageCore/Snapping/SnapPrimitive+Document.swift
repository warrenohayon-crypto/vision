import Foundation
import simd

// Builders that turn document geometry (Curve2D, StageMesh) into world-space snap primitives.

extension SnapPrimitive {
    /// Snap primitives for a 2D curve drawn in a node's local XY plane, placed by `transform`
    /// (usually the node's world transform).
    ///
    /// - Arcs: `startAngle == endAngle` (mod 360) is read as a full circle. Non-uniform scale in
    ///   the curve's plane would make an ellipse; the radius then follows the start direction.
    /// - Bézier curves are flattened into a ``Shape/curve(_:)`` with `segmentsPerSpan` pieces per
    ///   span; their anchor points become endpoint markers.
    public static func primitives(for curve: Curve2D, transform: StageTransform = .identity, owner: NodeID? = nil,
                                  segmentsPerSpan: Int = 16) -> [SnapPrimitive] {
        func p(_ v: SIMD2<Double>) -> SIMD3<Double> { transform.apply(toPoint: SIMD3(v.x, v.y, 0)) }
        switch curve {
        case let .line(start, end):
            return [.segment(p(start), p(end), owner: owner)]
        case let .arc(center, radius, startAngle, endAngle):
            var sweep = (endAngle - startAngle).truncatingRemainder(dividingBy: 360)
            if sweep <= 1e-12 { sweep += 360 }
            guard let arc = arc(center: center, radius: radius, startDegrees: startAngle, sweepDegrees: sweep, transform: transform) else { return [] }
            return [.arc(arc, owner: owner)]
        case let .circle(center, radius):
            guard let arc = arc(center: center, radius: radius, startDegrees: 0, sweepDegrees: 360, transform: transform) else { return [] }
            return [.arc(arc, owner: owner)]
        case let .polyline(points, isClosed):
            var world = points.map(p)
            if isClosed, world.count > 2, let first = world.first, world.last != first { world.append(first) }
            return zip(world, world.dropFirst()).map { .segment($0, $1, owner: owner) }
        case let .cubicBezier(points, isClosed):
            var pts = points
            if isClosed, pts.count >= 3, pts.count % 3 == 0, let first = pts.first { pts.append(first) }
            guard pts.count >= 4 else { return [] }
            let spans = (pts.count - 1) / 3
            let n = max(segmentsPerSpan, 1)
            var flattened: [SIMD3<Double>] = [p(pts[0])]
            var markers: [SnapPrimitive] = [.marker(p(pts[0]), kind: .endpoint, owner: owner)]
            for s in 0..<spans {
                let p0 = pts[3 * s], c1 = pts[3 * s + 1], c2 = pts[3 * s + 2], p1 = pts[3 * s + 3]
                for k in 1...n {
                    let t = Double(k) / Double(n), u = 1 - t
                    let b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t
                    let q = b0 * p0 + b1 * c1 + b2 * c2 + b3 * p1
                    flattened.append(p(q))
                }
                markers.append(.marker(p(p1), kind: .endpoint, owner: owner))
            }
            return [SnapPrimitive(.curve(flattened), owner: owner)] + markers
        }
    }

    private static func arc(center: SIMD2<Double>, radius: Double, startDegrees: Double, sweepDegrees: Double,
                            transform: StageTransform) -> SnapArc? {
        guard radius > 0, radius.isFinite else { return nil }
        let s = startDegrees * .pi / 180
        let localStart = SIMD3(cos(s), sin(s), 0), localPerp = SIMD3(-sin(s), cos(s), 0)
        let tu = transform.apply(toVector: localStart), tv = transform.apply(toVector: localPerp)
        // The normal follows the transformed axes, so a mirrored transform keeps the sweep on the curve.
        guard let u = SnapMath.normalized(tu), let n = SnapMath.normalized(simd_cross(tu, tv)) else { return nil }
        let c = transform.apply(toPoint: SIMD3(center.x, center.y, 0))
        return SnapArc(center: c, normal: n, radius: radius * simd_length(tu), startDirection: u,
                       sweep: min(sweepDegrees, 360) * .pi / 180)
    }

    /// Snap primitives for a mesh placed by `transform`: one triangle per face (for face snapping)
    /// and one segment per unique edge (for endpoints, midpoints and intersections).
    public static func primitives(for mesh: StageMesh, transform: StageTransform = .identity, owner: NodeID? = nil,
                                  includeFaces: Bool = true, includeEdges: Bool = true) -> [SnapPrimitive] {
        // Widen to Double before transforming, so placement far from the origin stays precise.
        let world = mesh.positions.map { transform.apply(toPoint: SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z))) }
        var out: [SnapPrimitive] = []
        var seenEdges = Set<SIMD2<UInt32>>()
        for part in mesh.parts {
            var k = 0
            while k + 2 < part.indices.count {
                let tri = (part.indices[k], part.indices[k + 1], part.indices[k + 2])
                k += 3
                guard Int(tri.0) < world.count, Int(tri.1) < world.count, Int(tri.2) < world.count else { continue }
                if includeFaces {
                    out.append(.triangle(world[Int(tri.0)], world[Int(tri.1)], world[Int(tri.2)], owner: owner))
                }
                if includeEdges {
                    for (a, b) in [(tri.0, tri.1), (tri.1, tri.2), (tri.2, tri.0)] {
                        let key = SIMD2(min(a, b), max(a, b))
                        if a != b, seenEdges.insert(key).inserted { out.append(.segment(world[Int(a)], world[Int(b)], owner: owner)) }
                    }
                }
            }
        }
        return out
    }
}
