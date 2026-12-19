import Foundation
import simd

/// An orthographic view of the model for 2D drawings (D2-01): the plan from above and two
/// elevations. Each maps model space (metres, Z up, Y upstage) to drawing coordinates
/// (`x` to the right, `y` up the page), and keeps the distance toward the viewer as depth.
///
/// - ``top``: looking down. X right, Y (upstage) up the page.
/// - ``front``: from the audience (−Y) looking upstage. X right, Z up. Not mirrored: stage
///   left (+X) is on the right of the page, as the audience sees it.
/// - ``side``: from stage left (+X) looking toward stage right. Upstage (+Y) right, Z up.
public enum PlanProjection: String, Sendable, Hashable, Codable, CaseIterable {
    case top, front, side

    /// Unit vector of the page's x axis, in model space.
    public var right: SIMD3<Double> {
        switch self {
        case .top, .front: SIMD3(1, 0, 0)
        case .side: SIMD3(0, 1, 0)
        }
    }

    /// Unit vector of the page's y axis, in model space.
    public var up: SIMD3<Double> {
        switch self {
        case .top: SIMD3(0, 1, 0)
        case .front, .side: SIMD3(0, 0, 1)
        }
    }

    /// Unit vector from the drawing toward the viewer (right × up, so the basis is right-handed
    /// and the view is never mirrored).
    public var towardViewer: SIMD3<Double> { simd_cross(right, up) }

    /// The page point of a model point.
    @inline(__always)
    public func project(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p, right), simd_dot(p, up)) }

    /// How near the viewer a model point is (larger = in front).
    @inline(__always)
    public func depth(_ p: SIMD3<Double>) -> Double { simd_dot(p, towardViewer) }

    /// The model point at page point `q` and `depth`.
    public func unproject(_ q: SIMD2<Double>, depth: Double = 0) -> SIMD3<Double> {
        q.x * right + q.y * up + depth * towardViewer
    }

    /// A model-space transform's effect on the page: a 2D affine map (linear part and offset)
    /// taking a node's local XY curve coordinates to page coordinates. `isFlat` is false when the
    /// node's XY plane is seen edge-on (its curves collapse to lines in this view).
    public func pageMap(of transform: StageTransform) -> (linear: simd_double2x2, offset: SIMD2<Double>, facing: Double) {
        let m = transform.matrix
        let ex = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let ey = SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let o = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        let linear = simd_double2x2(columns: (project(ex), project(ey)))
        let n = simd_cross(ex, ey)
        let len = simd_length(n)
        return (linear, project(o), len > 0 ? simd_dot(n / len, towardViewer) : 0)
    }
}
