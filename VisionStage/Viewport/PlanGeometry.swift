//
//  PlanGeometry.swift
//  VisionStage
//
//  The top-down plan view's geometry on Mac and iPad (card F-09): node footprints, picking, and
//  the mapping between the view and the model. Pure math (Foundation, simd and the core), so it
//  can be checked on a Mac.
//
//  Works in model space seen from above: X to the right, Y up the screen (toward the back of the
//  stage), metres. Z (height) only orders the drawing.
//

import CoreGraphics
import Foundation
import simd
import VisionStageCore

/// One node seen from above: the convex outline of its box, and its height range.
nonisolated struct PlanFootprint: Identifiable, Equatable {
    let id: NodeID
    /// Convex outline (counter-clockwise), in model X/Y. A single point for a node without a box.
    var outline: [SIMD2<Double>]
    /// Lowest and highest Z of the box.
    var bottom: Double
    var top: Double

    var isPoint: Bool { outline.count < 3 }
    var area: Double { PlanGeometry.area(outline) }
    var center: SIMD2<Double> {
        outline.isEmpty ? .zero : outline.reduce(.zero, +) / Double(outline.count)
    }
}

nonisolated enum PlanGeometry {
    /// The footprint of a box whose `corners` are given in model space (usually its 8 corners,
    /// so a rotated or tilted box gives its true outline).
    static func footprint(id: NodeID, corners: [SIMD3<Double>]) -> PlanFootprint? {
        guard let first = corners.first else { return nil }
        let zs = corners.map(\.z)
        let hull = convexHull(corners.map { SIMD2($0.x, $0.y) })
        return PlanFootprint(id: id, outline: hull.isEmpty ? [SIMD2(first.x, first.y)] : hull,
                             bottom: zs.min() ?? 0, top: zs.max() ?? 0)
    }

    /// The convex hull of `points`, counter-clockwise, without collinear points (Andrew's
    /// monotone chain). Fewer than three distinct points give those points.
    static func convexHull(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var pts = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        pts = pts.reduce(into: []) { result, p in
            if let last = result.last, simd_distance(last, p) < 1e-9 { return }
            result.append(p)
        }
        guard pts.count >= 3 else { return pts }
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Double>] = []
        for p in pts {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 1e-12 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [SIMD2<Double>] = []
        for p in pts.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 1e-12 { upper.removeLast() }
            upper.append(p)
        }
        let hull = Array(lower.dropLast() + upper.dropLast())
        return hull.count >= 3 ? hull : Array(pts.prefix(2))
    }

    /// Area of a polygon (shoelace formula); 0 for fewer than three points.
    static func area(_ polygon: [SIMD2<Double>]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var sum = 0.0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2
    }

    /// True if `p` is inside the convex counter-clockwise polygon (edges included).
    static func contains(_ polygon: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        guard polygon.count >= 3 else { return false }
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < -1e-9 { return false }
        }
        return true
    }

    /// The node to select for a tap at `p` (model X/Y): the smallest outline holding it, so a
    /// fixture on a deck wins over the deck; else the nearest point or outline centre within
    /// `tolerance` metres. Nil when the tap hits nothing.
    static func pick(_ footprints: [PlanFootprint], at p: SIMD2<Double>, tolerance: Double) -> NodeID? {
        let hits = footprints.filter { !$0.isPoint && contains($0.outline, p) }
        if let best = hits.min(by: { ($0.area, -$0.top) < ($1.area, -$1.top) }) { return best.id }
        let near = footprints
            .map { ($0.id, simd_distance($0.isPoint ? ($0.outline.first ?? .zero) : nearestPoint(on: $0.outline, to: p), p)) }
            .filter { $0.1 <= tolerance }
        return near.min { $0.1 < $1.1 }?.0
    }

    /// The point of the polygon's boundary closest to `p`.
    static func nearestPoint(on polygon: [SIMD2<Double>], to p: SIMD2<Double>) -> SIMD2<Double> {
        guard let first = polygon.first else { return p }
        var best = first, bestDistance = Double.infinity
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let ab = b - a
            let t = simd_length_squared(ab) > 0 ? simd_clamp(simd_dot(p - a, ab) / simd_length_squared(ab), 0, 1) : 0
            let q = a + t * ab
            let d = simd_distance(q, p)
            if d < bestDistance { best = q; bestDistance = d }
        }
        return best
    }

    /// The X/Y bounds of all footprints, or nil if there are none.
    static func bounds(of footprints: [PlanFootprint]) -> (min: SIMD2<Double>, max: SIMD2<Double>)? {
        let points = footprints.flatMap(\.outline)
        guard let first = points.first else { return nil }
        return (points.reduce(first, simd_min), points.reduce(first, simd_max))
    }
}

/// Maps model X/Y (metres, Y up) to a view's points (origin top-left, y down) and back.
nonisolated struct PlanViewTransform: Equatable {
    /// The model point at the centre of the view.
    var center: SIMD2<Double>
    /// View points per metre.
    var scale: Double

    static let scaleRange: ClosedRange<Double> = 2...2000

    init(center: SIMD2<Double> = .zero, scale: Double = 20) {
        self.center = center
        self.scale = scale.clamped(to: Self.scaleRange)
    }

    func viewPoint(_ p: SIMD2<Double>, in size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - center.x) * scale,
                y: size.height / 2 - (p.y - center.y) * scale)
    }

    func modelPoint(_ v: CGPoint, in size: CGSize) -> SIMD2<Double> {
        SIMD2(center.x + (v.x - size.width / 2) / scale,
              center.y - (v.y - size.height / 2) / scale)
    }

    /// Moves the plan with a drag of `translation` points.
    mutating func pan(by translation: CGSize) {
        center -= SIMD2(translation.width, -translation.height) / scale
    }

    /// Zooms by `factor` around the view point `anchor`, which keeps the model point under it.
    mutating func zoom(by factor: Double, around anchor: CGPoint, in size: CGSize) {
        guard factor > 0, factor.isFinite else { return }
        let fixed = modelPoint(anchor, in: size)
        scale = (scale * factor).clamped(to: Self.scaleRange)
        let moved = modelPoint(anchor, in: size)
        center += fixed - moved
    }

    /// Shows the box `min`…`max` in a view of `size`, with `margin` points around it.
    static func fitting(min lo: SIMD2<Double>, max hi: SIMD2<Double>, in size: CGSize, margin: Double = 40) -> PlanViewTransform {
        let extent = simd_max(hi - lo, SIMD2(1, 1))
        let usable = SIMD2(Swift.max(Double(size.width) - 2 * margin, 50), Swift.max(Double(size.height) - 2 * margin, 50))
        let scale = Swift.min(usable.x / extent.x, usable.y / extent.y)
        return PlanViewTransform(center: (lo + hi) / 2, scale: scale)
    }
}
