import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

// FIX-A regressions for review-01 #1: the renderer trapped on an arc at ±1.7e308 (Int(NaN) in the
// tessellator) and on parametric sizes of 1e308 (Int(inf) / endless seam loops), so a poisoned
// document crashed the 3D view on every open. These documents are built in memory, without the
// file reader's repairs, so the renderer's own arithmetic is what is tested.

@MainActor
@Suite("Renderer: poisoned values (review-01)")
struct PoisonedValueRenderTests {
    static let extremes: [Double] = [.nan, .infinity, -.infinity, 1.7e308, -1.7e308, 1e200, 1e17, 0]

    @Test func tessellatingExtremeCurvesNeverTraps() {
        for x in Self.extremes {
            let curves: [Curve2D] = [
                .arc(center: .zero, radius: 1, startAngle: -x, endAngle: x),
                .arc(center: .zero, radius: x, startAngle: x, endAngle: 0),
                .circle(center: SIMD2(x, 0), radius: x),
                .polyline(points: [SIMD2(x, x), .zero], isClosed: true),
                .cubicBezier(points: [.zero, SIMD2(x, x), SIMD2(-x, x), SIMD2(1, 1)], isClosed: true),
            ]
            for curve in curves {
                for n in [48, 0, -5, Int.max] { #expect(curve.polyline(segmentsPerCircle: n).count <= 4_200) }
            }
        }
    }

    /// The review's proof: one arc from −1.7e308° to 1.7e308° trapped `DocumentRenderer.load`.
    @Test(.timeLimit(.minutes(5))) func overflowingArcLoads() throws {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "A")]
        try doc.insert(StageNode(name: "Arc", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [
            .arc(center: .zero, radius: 1, startAngle: -1.7e308, endAngle: 1.7e308)]))), layerID: doc.layers[0].id))
        let renderer = DocumentRenderer()
        renderer.load(doc)
        #expect(renderer.isLoaded)
    }

    @Test(.timeLimit(.minutes(5))) func poisonedGeometryAndParametricSizesLoad() throws {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "A", elevation: 1e300)]
        let layer = doc.layers[0].id
        var curves: [Curve2D] = []
        for x in Self.extremes {
            curves += [.arc(center: SIMD2(x, -x), radius: x, startAngle: -x, endAngle: x), .circle(center: .zero, radius: x),
                       .line(start: SIMD2(-x, 0), end: SIMD2(x, 0))]
        }
        var big = matrix_identity_double4x4
        big.columns.0.x = 1e308; big.columns.1.y = 1e308; big.columns.2.z = 1e308
        big.columns.3 = SIMD4(1e308, -1e308, 1e308, 1)
        try doc.insert(StageNode(name: "Curves", kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves))), layerID: layer))
        try doc.insert(StageNode(name: "Huge", kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves))),
                                 transform: StageTransform(big), layerID: layer))
        for type in [ParametricTypeID.deck, .stairs, "riser", "ledWall", "lineArray", "truss"] {
            for value in [1e308, .nan, -.infinity] {
                var p = ParametricObject(typeID: type)
                for name in ["width", "depth", "height", "length", "count", "columns", "rows", "boxCount", "quantity"] {
                    p.parameters[name] = .length(value)
                }
                try doc.insert(StageNode(name: "\(type.rawValue) \(value)", kind: .parametric(p), layerID: layer))
            }
        }
        let renderer = DocumentRenderer()
        renderer.load(doc)
        #expect(renderer.isLoaded)
    }
}
