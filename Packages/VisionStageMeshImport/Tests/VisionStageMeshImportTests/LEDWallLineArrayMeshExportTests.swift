import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// D1-02: glTF and USDZ export parametric LED walls and line arrays as their cabinets, boxes and
/// rigging at their real size, without the line array's coverage preview.
@Suite("LED wall and line array in glTF/USDZ export (D1-02)")
struct LEDWallLineArrayMeshExportTests {
    static func document(coverage: Bool = true) throws -> (StageDocument, LEDWallParameters, LineArrayParameters) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers.append(layer)
        let wall = LEDWallParameters(columns: 8, rows: 4, curveAngle: 5, bottomHeight: 2)
        let array = LineArrayParameters(count: 8, trimHeight: 10, showsCoverage: coverage)
        try doc.insert(wall.makeNode(name: "Wall", position: [0, 8, 0], layerID: layer.id))
        try doc.insert(array.makeNode(name: "PA", position: [-8, 0, 0], layerID: layer.id))
        return (doc, wall, array)
    }

    @Test func glbCarriesTheirGeometryWithoutCoverage() throws {
        let (doc, wall, array) = try Self.document()
        let result = try MeshExporters.exporter().exportFiles(doc, fileName: "d102.glb", format: .glb)
        #expect(result.report.tally("object.parametric").converted == 2)
        #expect(result.report.count(.approximated) == 0)
        let bounds = try #require(result.report.bounds)
        // Wall top (with its header bar) and the array's frame are the highest points; the floor-level
        // coverage footprint is not exported, so nothing reaches down to the listening plane.
        #expect(abs(bounds.max.z - max(LEDWallLayout(wall).topHeight, array.trimHeight + 0.08)) < 0.02)
        #expect(bounds.min.z > 1.9)
        let off = try MeshExporters.exporter().exportFiles(try Self.document(coverage: false).0, fileName: "d102.glb", format: .glb)
        #expect(off.report.bounds == result.report.bounds)
    }

    @Test func usdzExportsTheSameObjects() throws {
        let (doc, _, _) = try Self.document()
        let glb = try MeshExporters.exporter().exportFiles(doc, fileName: "d102.glb", format: .glb).report
        let usdz = try MeshExporters.exporter().exportFiles(doc, fileName: "d102.usdz", format: .usdz)
        #expect(usdz.report.tally("object.parametric").converted == 2)
        #expect(usdz.report.bounds == glb.bounds)
    }
}
