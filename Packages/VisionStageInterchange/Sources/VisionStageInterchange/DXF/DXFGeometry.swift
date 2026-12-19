import Foundation
import simd
import VisionStageCore

/// Geometry helpers for DXF: the object coordinate system (OCS), bulges, splines and ellipses.
enum DXFGeometry {
    // MARK: Frames

    /// The OCS → WCS rotation for an extrusion direction (DXF reference, "Arbitrary Axis
    /// Algorithm"). Columns are the OCS X, Y and Z axes in WCS.
    static func ocsBasis(_ extrusion: SIMD3<Double>) -> simd_double3x3 {
        let az = simd_normalize(extrusion)
        let ax: SIMD3<Double>
        if abs(az.x) < 1.0 / 64, abs(az.y) < 1.0 / 64 {
            ax = simd_normalize(simd_cross(SIMD3(0, 1, 0), az))
        } else {
            ax = simd_normalize(simd_cross(SIMD3(0, 0, 1), az))
        }
        let ay = simd_normalize(simd_cross(az, ax))
        return simd_double3x3(columns: (ax, ay, az))
    }

    static func isDefaultExtrusion(_ e: SIMD3<Double>) -> Bool {
        abs(e.x) < 1e-12 && abs(e.y) < 1e-12 && e.z > 0
    }

    /// A 4×4 from a rotation and a translation.
    static func matrix(_ basis: simd_double3x3, _ origin: SIMD3<Double>) -> simd_double4x4 {
        simd_double4x4(columns: (SIMD4(basis.columns.0, 0), SIMD4(basis.columns.1, 0), SIMD4(basis.columns.2, 0), SIMD4(origin, 1)))
    }

    static func translation(_ t: SIMD3<Double>) -> simd_double4x4 { matrix(matrix_identity_double3x3, t) }

    static func rotationZ(degrees: Double) -> simd_double4x4 {
        // Reduced first: 1e308° times π/180 is infinite (cos = NaN). A NaN angle stays NaN, so the
        // importer's limit check drops the entity.
        let r = (degrees.isFinite ? degrees.truncatingRemainder(dividingBy: 360) : degrees) * .pi / 180
        let c = cos(r), s = sin(r)
        return matrix(simd_double3x3(columns: (SIMD3(c, s, 0), SIMD3(-s, c, 0), SIMD3(0, 0, 1))), .zero)
    }

    static func scale(_ s: SIMD3<Double>) -> simd_double4x4 {
        simd_double4x4(diagonal: SIMD4(s, 1))
    }

    /// The frame of a planar OCS entity: OCS axes, origin at the elevation along the extrusion.
    static func ocsFrame(extrusion: SIMD3<Double>, elevation: Double) -> simd_double4x4 {
        if isDefaultExtrusion(extrusion) { return translation(SIMD3(0, 0, elevation)) }
        let b = ocsBasis(extrusion)
        return matrix(b, b.columns.2 * elevation)
    }

    /// A right-handed frame whose XY plane holds `points` (within a relative tolerance), with
    /// its origin at the first point. Nil if the points are not coplanar.
    /// Horizontal point sets get an axis-aligned frame, so their local XY equals world XY.
    static func planeFrame(for points: [SIMD3<Double>], preferredNormal: SIMD3<Double>? = nil) -> simd_double4x4? {
        guard let first = points.first else { return nil }
        var lo = first, hi = first
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let size = simd_length(hi - lo)
        let tolerance = max(size * 1e-9, 1e-9)
        if hi.z - lo.z <= tolerance { return translation(SIMD3(0, 0, first.z)) }

        // Newell's normal, or the preferred one, or one from the first non-collinear triple.
        var normal: SIMD3<Double> = .zero
        if let n = preferredNormal, simd_length(n) > 0 { normal = simd_normalize(n) } else {
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count]
                normal += SIMD3((a.y - b.y) * (a.z + b.z), (a.z - b.z) * (a.x + b.x), (a.x - b.x) * (a.y + b.y))
            }
            if simd_length(normal) <= tolerance * tolerance {
                // Collinear (or a figure that cancels out): take the direction of the points and a
                // vertical plane through them.
                guard let far = points.max(by: { simd_length($0 - first) < simd_length($1 - first) }) else { return nil }
                let d = far - first
                guard simd_length(d) > tolerance else { return translation(first) }
                var n = simd_cross(d, SIMD3(0, 0, 1))
                if simd_length(n) < 1e-12 { n = simd_cross(d, SIMD3(1, 0, 0)) }
                normal = simd_normalize(n)
            } else {
                normal = simd_normalize(normal)
            }
        }
        for p in points where abs(simd_dot(p - first, normal)) > tolerance { return nil }
        let basis = ocsBasis(normal)
        return matrix(basis, first)
    }

    /// Points into a frame's local coordinates (the inverse of a rigid frame).
    static func toLocal(_ p: SIMD3<Double>, frame: simd_double4x4) -> SIMD3<Double> {
        let r = simd_double3x3(columns: (frame.columns.0.xyz, frame.columns.1.xyz, frame.columns.2.xyz))
        return r.transpose * (p - frame.columns.3.xyz)
    }

    // MARK: Bulges

    /// Curves for a 2D polyline with bulges (DXF LWPOLYLINE/POLYLINE): straight runs become
    /// polylines, bulged segments become arcs. Coordinates are multiplied by `scale`.
    static func bulgeCurves(points: [SIMD2<Double>], bulges: [Double], closed: Bool, scale: Double) -> [Curve2D] {
        guard points.count >= 2 else {
            return []
        }
        let pts = points.map { $0 * scale }
        if !bulges.contains(where: { $0 != 0 }) {
            return [.polyline(points: pts, isClosed: closed)]
        }
        var curves: [Curve2D] = []
        var run: [SIMD2<Double>] = []
        func flush() {
            if run.count >= 2 { curves.append(.polyline(points: run, isClosed: false)) }
            run = []
        }
        let segmentCount = closed ? pts.count : pts.count - 1
        for i in 0..<segmentCount {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let bulge = i < bulges.count ? bulges[i] : 0
            if bulge == 0 || simd_distance(a, b) < 1e-12 {
                if run.isEmpty { run.append(a) }
                run.append(b)
            } else {
                flush()
                curves.append(arc(from: a, to: b, bulge: bulge))
            }
        }
        flush()
        return curves
    }

    /// The arc of a bulged segment from `a` to `b` (bulge = tan(θ/4), positive = counter-clockwise).
    static func arc(from a: SIMD2<Double>, to b: SIMD2<Double>, bulge: Double) -> Curve2D {
        let d = b - a
        let mid = (a + b) / 2
        let centre = mid + SIMD2(-d.y, d.x) * ((1 - bulge * bulge) / (4 * bulge))
        let radius = simd_length(d) * (1 + bulge * bulge) / (4 * abs(bulge))
        let angleA = atan2(a.y - centre.y, a.x - centre.x) * 180 / .pi
        let angleB = atan2(b.y - centre.y, b.x - centre.x) * 180 / .pi
        return bulge > 0 ? .arc(center: centre, radius: radius, startAngle: angleA, endAngle: angleB)
                         : .arc(center: centre, radius: radius, startAngle: angleB, endAngle: angleA)
    }

    // MARK: Ellipses

    /// Cubic Bézier points (p0, c1, c2, p1, …) for an ellipse arc in its own frame: centre at
    /// `centre`, major semi-axis vector `major`, minor = ratio × major rotated +90°, from
    /// parameter `t0` to `t1` (radians, counter-clockwise). At most 90° per segment, so the
    /// error is below 0.03 % of the radius.
    static func ellipseBezier(centre: SIMD2<Double>, major: SIMD2<Double>, ratio: Double, t0: Double, t1: Double) -> [SIMD2<Double>] {
        // Parameters from a damaged file (1e17, 1e300) made `end += 2π` loop for ever; reduce them
        // into one turn first (review-01 #2). Not finite: nothing to draw.
        guard t0.isFinite, t1.isFinite, ratio.isFinite else { return [] }
        let turn = 2 * Double.pi
        // The counter-clockwise span in (0, 2π], as `end += 2π` until past t0 used to give.
        var span = t1 - t0
        if !span.isFinite { span = t1.truncatingRemainder(dividingBy: turn) - t0.truncatingRemainder(dividingBy: turn) }
        if span <= 1e-12 {
            span = span.truncatingRemainder(dividingBy: turn)
            while span <= 1e-12 { span += turn }   // at most twice: span is now within one turn
        }
        span = min(span, turn)
        let t0 = t0.truncatingRemainder(dividingBy: turn)
        let end = t0 + span
        let minor = SIMD2(-major.y, major.x) * ratio
        func point(_ t: Double) -> SIMD2<Double> { centre + major * cos(t) + minor * sin(t) }
        func derivative(_ t: Double) -> SIMD2<Double> { -major * sin(t) + minor * cos(t) }
        let segments = max(1, Int(ceil((end - t0) / (.pi / 2) - 1e-9)))
        let step = (end - t0) / Double(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        var out: [SIMD2<Double>] = [point(t0)]
        for s in 0..<segments {
            let a = t0 + Double(s) * step, b = a + step
            out.append(point(a) + derivative(a) * k)
            out.append(point(b) - derivative(b) * k)
            out.append(point(b))
        }
        return out
    }

    // MARK: Splines

    struct SplineData {
        var degree: Int
        var knots: [Double]
        var controlPoints: [SIMD3<Double>]
        var weights: [Double]
        var fitPoints: [SIMD3<Double>]
        var isClosed: Bool
    }

    /// Converts a spline to 3D Bézier control points (p0, c1, c2, p1, …) when that is exact
    /// (non-rational, degree ≤ 3), else to sample points. `exact` says which.
    static func splineToBezier(_ s: SplineData) -> (points: [SIMD3<Double>], exact: Bool)? {
        let p = s.degree
        let n = s.controlPoints.count
        let rational = !s.weights.isEmpty && s.weights.count == n && s.weights.contains { abs($0 - s.weights[0]) > 1e-12 }
        guard p >= 1, n > p, s.knots.count == n + p + 1 else {
            // No usable control net: fall back to the fit points (or the control points) as a polyline.
            let pts = s.fitPoints.count >= 2 ? s.fitPoints : s.controlPoints
            return pts.count >= 2 ? (pts, false) : nil
        }
        let lo = s.knots[p], hi = s.knots[n]
        guard hi > lo else { return nil }
        // Distinct spans in the domain.
        var spans: [(Double, Double)] = []
        for i in p..<n where s.knots[i + 1] > s.knots[i] { spans.append((s.knots[i], s.knots[i + 1])) }

        func evaluate(_ u: Double) -> SIMD3<Double> {
            // de Boor in homogeneous coordinates.
            var k = p
            while k < n - 1, u >= s.knots[k + 1] { k += 1 }
            var d: [SIMD4<Double>] = (0...p).map { j in
                let cp = s.controlPoints[j + k - p]
                let w = rational ? s.weights[j + k - p] : 1
                return SIMD4(cp * w, w)
            }
            if p > 0 {
                for r in 1...p {
                    for j in stride(from: p, through: r, by: -1) {
                        let i = j + k - p
                        let denom = s.knots[i + p - r + 1] - s.knots[i]
                        let alpha = denom == 0 ? 0 : (u - s.knots[i]) / denom
                        d[j] = d[j - 1] * (1 - alpha) + d[j] * alpha
                    }
                }
            }
            let h = d[p]
            return h.w != 0 ? h.xyz / h.w : h.xyz
        }

        if p == 1 && !rational {
            var pts = [evaluate(lo)]
            for (_, b) in spans { pts.append(evaluate(b)) }
            // Degree 1: the polyline through the span ends, drawn as straight Bézier segments.
            var out: [SIMD3<Double>] = [pts[0]]
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                out += [a + (b - a) / 3, a + (b - a) * 2 / 3, b]
            }
            return (out, true)
        }
        if p <= 3 && !rational {
            // Each span is a polynomial of degree ≤ 3: interpolate it exactly at 0, 1/3, 2/3, 1.
            var out: [SIMD3<Double>] = []
            for (a, b) in spans {
                let p0 = evaluate(a), p3 = evaluate(b)
                let q1 = evaluate(a + (b - a) / 3), q2 = evaluate(a + (b - a) * 2 / 3)
                let aa = q1 * 27 - p0 * 8 - p3
                let bb = q2 * 27 - p0 - p3 * 8
                let c1 = (aa * 2 - bb) / 18
                let c2 = (bb * 2 - aa) / 18
                if out.isEmpty { out.append(p0) }
                out += [c1, c2, p3]
            }
            return (out, true)
        }
        // Rational or higher degree: sample.
        var out: [SIMD3<Double>] = []
        for (idx, (a, b)) in spans.enumerated() {
            let steps = 16
            for i in (idx == 0 ? 0 : 1)...steps { out.append(evaluate(a + (b - a) * Double(i) / Double(steps))) }
        }
        return (out, false)
    }
}

extension SIMD4 where Scalar == Double {
    var xyz: SIMD3<Double> { SIMD3(x, y, z) }
}
