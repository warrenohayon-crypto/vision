import Foundation
import simd

/// Pure geometric helpers used by snapping (double precision, no allocation-heavy work).
/// Every function handles degenerate input (zero-length segments, parallel lines, zero radius)
/// without producing NaN.
public enum SnapMath {
    static let epsilon = 1e-12

    /// `v` scaled to unit length, or nil if it is (nearly) zero or not finite.
    public static func normalized(_ v: SIMD3<Double>) -> SIMD3<Double>? {
        let len = simd_length(v)
        guard len.isFinite, len > epsilon else { return nil }
        return v / len
    }

    /// Some unit vector perpendicular to the unit vector `n`.
    public static func anyPerpendicular(to n: SIMD3<Double>) -> SIMD3<Double> {
        let helper: SIMD3<Double> = Swift.abs(n.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        return normalized(simd_cross(n, helper)) ?? SIMD3(1, 0, 0)
    }

    /// Closest point to `p` on segment `ab`, and its parameter t ∈ [0, 1].
    public static func closestPointOnSegment(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> (point: SIMD3<Double>, t: Double) {
        let d = b - a
        let len2 = simd_length_squared(d)
        guard len2 > epsilon * epsilon else { return (a, 0) }
        let t = min(max(simd_dot(p - a, d) / len2, 0), 1)
        return (a + t * d, t)
    }

    /// Closest points between `p1 + s·d1` (s ∈ range1) and `p2 + t·d2` (t ∈ range2). Ranges may be
    /// unbounded above (a ray uses `0...Double.infinity`). Based on Ericson, *Real-Time Collision
    /// Detection* §5.1.9. `parallel` is true when the directions are (nearly) parallel.
    public static func closestPoints(
        _ p1: SIMD3<Double>, _ d1: SIMD3<Double>, _ range1: ClosedRange<Double>,
        _ p2: SIMD3<Double>, _ d2: SIMD3<Double>, _ range2: ClosedRange<Double>
    ) -> (s: Double, t: Double, point1: SIMD3<Double>, point2: SIMD3<Double>, parallel: Bool) {
        func clamp(_ x: Double, _ r: ClosedRange<Double>) -> Double { min(max(x, r.lowerBound), r.upperBound) }
        let r = p1 - p2
        let a = simd_dot(d1, d1), e = simd_dot(d2, d2), f = simd_dot(d2, r)
        var s = range1.lowerBound, t = range2.lowerBound
        var parallel = false
        if a <= epsilon && e <= epsilon {
            parallel = true
        } else if a <= epsilon {
            t = clamp(f / e, range2)
        } else {
            let c = simd_dot(d1, r)
            if e <= epsilon {
                s = clamp(-c / a, range1)
            } else {
                let b = simd_dot(d1, d2)
                let denom = a * e - b * b
                parallel = denom <= 1e-12 * a * e
                s = parallel ? range1.lowerBound : clamp((b * f - c * e) / denom, range1)
                t = (b * s + f) / e
                if t < range2.lowerBound {
                    t = range2.lowerBound; s = clamp((t * b - c) / a, range1)
                } else if t > range2.upperBound {
                    t = range2.upperBound; s = clamp((t * b - c) / a, range1)
                }
            }
        }
        return (s, t, p1 + s * d1, p2 + t * d2, parallel)
    }

    /// Closest point to `p` on an arc (or circle). For `p` on the axis of a full circle the
    /// start point is returned.
    public static func closestPointOnArc(_ p: SIMD3<Double>, _ arc: SnapArc) -> SIMD3<Double> {
        let d = p - arc.center
        let inPlane = d - simd_dot(d, arc.normal) * arc.normal
        guard simd_length(inPlane) > epsilon else { return arc.startPoint }
        let a = arc.angle(of: p)
        if arc.contains(angle: a, tolerance: 0) { return arc.point(atAngle: a) }
        let s = arc.startPoint, e = arc.endPoint
        return simd_distance(p, s) <= simd_distance(p, e) ? s : e
    }

    /// Closest point to `p` on triangle abc (Ericson §5.1.5). Degenerate triangles fall back to
    /// their longest edge.
    public static func closestPointOnTriangle(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let ab = b - a, ac = c - a
        if simd_length_squared(simd_cross(ab, ac)) <= epsilon * epsilon {
            let candidates = [closestPointOnSegment(p, a, b).point, closestPointOnSegment(p, b, c).point, closestPointOnSegment(p, a, c).point]
            return candidates.min { simd_distance($0, p) < simd_distance($1, p) }!
        }
        let ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + (d1 / (d1 - d3)) * ab }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + (d2 / (d2 - d6)) * ac }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            return b + ((d4 - d3) / ((d4 - d3) + (d5 - d6))) * (c - b)
        }
        let denom = 1 / (va + vb + vc)
        return a + ab * (vb * denom) + ac * (vc * denom)
    }

    /// Ray parameter where the ray hits triangle abc (either side), or nil (Möller–Trumbore).
    public static func rayTriangle(origin: SIMD3<Double>, direction: SIMD3<Double>,
                                   _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double? {
        let e1 = b - a, e2 = c - a
        let pv = simd_cross(direction, e2)
        let det = simd_dot(e1, pv)
        let scale = simd_length(e1) * simd_length(e2) * simd_length(direction)
        guard scale > 0, Swift.abs(det) > 1e-12 * scale else { return nil }
        let inv = 1 / det
        let tv = origin - a
        let u = simd_dot(tv, pv) * inv
        guard u >= -1e-12, u <= 1 + 1e-12 else { return nil }
        let qv = simd_cross(tv, e1)
        let v = simd_dot(direction, qv) * inv
        guard v >= -1e-12, u + v <= 1 + 1e-12 else { return nil }
        let t = simd_dot(e2, qv) * inv
        return t >= 0 && t.isFinite ? t : nil
    }

    /// Ray parameter where the ray meets the plane, or nil if parallel or behind the origin.
    public static func rayPlane(origin: SIMD3<Double>, direction: SIMD3<Double>,
                                planePoint: SIMD3<Double>, normal: SIMD3<Double>) -> Double? {
        let denom = simd_dot(direction, normal)
        guard Swift.abs(denom) > epsilon else { return nil }
        let t = simd_dot(planePoint - origin, normal) / denom
        return t >= 0 && t.isFinite ? t : nil
    }

    // MARK: Intersections

    /// The crossing point of two segments in 3D, if they pass within `tolerance` of each other
    /// and are not parallel (collinear overlaps have no single crossing and are skipped).
    public static func intersection(segment a0: SIMD3<Double>, _ a1: SIMD3<Double>, segment b0: SIMD3<Double>, _ b1: SIMD3<Double>,
                                    tolerance: Double) -> SIMD3<Double>? {
        let r = closestPoints(a0, a1 - a0, 0...1, b0, b1 - b0, 0...1)
        guard !r.parallel, simd_distance(r.point1, r.point2) <= tolerance else { return nil }
        return (r.point1 + r.point2) / 2
    }

    /// Points where a segment meets an arc: in the arc's plane, or piercing the plane on the arc.
    public static func intersections(segment a: SIMD3<Double>, _ b: SIMD3<Double>, arc: SnapArc, tolerance: Double) -> [SIMD3<Double>] {
        guard arc.isValid else { return [] }
        let n = arc.normal
        let ha = simd_dot(a - arc.center, n), hb = simd_dot(b - arc.center, n)
        var result: [SIMD3<Double>] = []
        if Swift.abs(ha) <= tolerance && Swift.abs(hb) <= tolerance {
            // Coplanar: solve |a' + t·d' − c|² = r² with a', d' projected into the plane.
            let ap = a - ha * n, bp = b - hb * n
            let d = bp - ap, m = ap - arc.center
            let qa = simd_dot(d, d)
            guard qa > epsilon * epsilon else { return [] }
            let qb = 2 * simd_dot(d, m), qc = simd_dot(m, m) - arc.radius * arc.radius
            var disc = qb * qb - 4 * qa * qc
            // Treat near-tangent lines (within tolerance of the circle) as touching.
            let tangentSlack = 4 * qa * (2 * arc.radius * tolerance)
            if disc < 0 && disc > -tangentSlack { disc = 0 }
            guard disc >= 0 else { return [] }
            let root = disc.squareRoot()
            let ts = disc == 0 ? [-qb / (2 * qa)] : [(-qb - root) / (2 * qa), (-qb + root) / (2 * qa)]
            let tTol = tolerance / qa.squareRoot()
            for t in ts where t >= -tTol && t <= 1 + tTol {
                let tc = min(max(t, 0), 1)
                let p = a + tc * (b - a)
                if arc.contains(angle: arc.angle(of: p)) { result.append(p) }
            }
        } else if (ha < 0) != (hb < 0) {
            let t = ha / (ha - hb)
            let p = a + t * (b - a)
            let dist = simd_distance(p, arc.center)
            if Swift.abs(dist - arc.radius) <= tolerance && arc.contains(angle: arc.angle(of: p)) { result.append(p) }
        }
        return result
    }

    /// Points where two coplanar arcs or circles cross. Non-coplanar or concentric arcs give none.
    public static func intersections(arc a: SnapArc, arc b: SnapArc, tolerance: Double) -> [SIMD3<Double>] {
        guard a.isValid, b.isValid else { return [] }
        guard simd_length(simd_cross(a.normal, b.normal)) <= 1e-9,
              Swift.abs(simd_dot(b.center - a.center, a.normal)) <= tolerance else { return [] }
        let delta = b.center - a.center
        let d = simd_length(delta)
        guard d > epsilon else { return [] }
        guard d <= a.radius + b.radius + tolerance, d >= Swift.abs(a.radius - b.radius) - tolerance else { return [] }
        let along = (a.radius * a.radius - b.radius * b.radius + d * d) / (2 * d)
        let h = max(a.radius * a.radius - along * along, 0).squareRoot()
        let dir = delta / d
        let base = a.center + along * dir
        let perp = simd_cross(a.normal, dir)
        let points = h <= tolerance ? [base] : [base + h * perp, base - h * perp]
        return points.filter { a.contains(angle: a.angle(of: $0)) && b.contains(angle: b.angle(of: $0)) }
    }
}
