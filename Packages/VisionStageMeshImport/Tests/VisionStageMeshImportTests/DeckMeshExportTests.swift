import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// D1-01: glTF and USDZ export a parametric deck as its derived geometry (seams, legs, skirt,
/// rails), not as the 12-triangle bounding box, and at the deck's real size.
@Suite("Parametric deck in glTF/USDZ export (D1-01)")
struct DeckMeshExportTests {
    static func deckDocument() throws -> (StageDocument, DeckParameters) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers.append(layer)
        let deck = DeckParameters(width: 6, depth: 4, height: 1, skirtEdges: [.front], railEdges: [.back])
        try doc.insert(deck.makeNode(name: "Deck", position: [0, 0, 0], layerID: layer.id))
        return (doc, deck)
    }

    @Test func glbCarriesTheDeckGeometryAtItsSize() throws {
        let (doc, deck) = try Self.deckDocument()
        let result = try MeshExporters.exporter().exportFiles(doc, fileName: "deck.glb", format: .glb)
        #expect(result.report.tally("object.parametric").converted == 1)
        #expect(result.report.count(.approximated) == 0)
        let asset = try MeshAsset(gltf: result.files[0].data)
        // 12 platforms × (frame + top) alone are 288 triangles; legs, skirt and rails add more.
        #expect(asset.triangleCount > 500, "\(asset.triangleCount) triangles: box fallback?")
        let bounds = try #require(result.report.bounds)
        #expect(abs(bounds.max.x - bounds.min.x - deck.width) < 0.06)
        #expect(abs(bounds.max.y - bounds.min.y - deck.depth) < 0.06)
        #expect(bounds.max.z > deck.height + 0.5, "handrail above the top")
    }

    @Test func usdzExportsTheSameDeck() throws {
        let (doc, _) = try Self.deckDocument()
        let glb = try MeshExporters.exporter().exportFiles(doc, fileName: "deck.glb", format: .glb).report
        let usdz = try MeshExporters.exporter().exportFiles(doc, fileName: "deck.usdz", format: .usdz)
        #expect(usdz.report.tally("object.parametric").converted == 1)
        #expect(usdz.report.bounds == glb.bounds)
        #expect(usdz.files.first.map { $0.data.count > 10_000 } == true)
    }
}
