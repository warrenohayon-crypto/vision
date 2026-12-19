import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// Parametric decks (D1-01) in the exporters: MVR, DXF (3D and plan), the box-geometry fallback
/// for glTF/USDZ/OBJ, and the equipment-list CSV.
@Suite("Deck export")
struct DeckExportTests {
    let doc: StageDocument
    let deck: DeckParameters
    let deckID: NodeID

    init() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers = [layer]
        deck = DeckParameters(width: 4, depth: 2, height: 0.8, skirtEdges: [.front], railEdges: [.back],
                              stairs: [.init(edge: .front, offset: 0, width: 1)], system: "Litedeck")
        let node = deck.makeNode(name: "Deck", position: [1, 2, 0], layerID: layer.id)
        deckID = node.id
        try doc.add(node)
        self.doc = doc
    }

    static func bounds(_ points: [SIMD3<Double>]) -> (SIMD3<Double>, SIMD3<Double>) {
        points.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }

    @Test func mvrWritesTheDecksGeometryNotABox() throws {
        let (data, report) = try MVRExporter().exportData(doc, scope: .document, options: ExportOptions())
        #expect(report.tally("parametric.geometry").approximated == 0)   // not drawn as a box
        #expect(report.tally("parametric").approximated == 1)            // its parameters are not MVR
        let zip = try ZipArchive(data: data)
        let glbs = zip.entries.filter { $0.name.hasSuffix(".glb") }
        #expect(glbs.count == 1)

        // VisionStage reads the deck's parameters back from its UserData block (PERF-02) …
        let own = try MVRImporter().importData(data, fileName: "deck.mvr", options: ImportOptions())
        #expect(own.fragment.nodes.values.first?.kind == .parametric(ParametricObject(typeID: .deck, parameters: deck.parameterValues)))
        #expect(own.fragment.meshes.isEmpty)
        // … another application sees only the geometry: read it without the block.
        var files: [String: Data] = [:]
        for e in zip.entries where !e.isDirectory { files[e.name] = try zip.read(e) }
        let xml = String(decoding: files.removeValue(forKey: "GeneralSceneDescription.xml")!, as: UTF8.self)
        let stripped = xml.replacingOccurrences(of: #"<UserData>[\s\S]*</UserData>"#, with: "", options: .regularExpression)
        #expect(stripped != xml)
        var z = ZipWriter()
        try z.add("GeneralSceneDescription.xml", Data(stripped.utf8))
        for (name, d) in files.sorted(by: { $0.key < $1.key }) { try z.add(name, d) }

        var result = try MVRImporter().importData(try z.finish(), fileName: "deck.mvr", options: ImportOptions())
        try ImportFinisher.finish(&result, options: ImportOptions())
        let meshes = result.fragment.meshes.sortedByID
        #expect(meshes.count == 1)
        let mesh = try #require(meshes.first)
        let layout = DeckLayout(deck)
        #expect(mesh.parts.count == layout.surfaces.count)
        let expected = layout.mesh()
        #expect(mesh.parts.map(\.indices.count) == expected.parts.map(\.indices.count))
        // Placed where the deck is, the right size.
        let node = try #require(result.fragment.nodes.values.first { !$0.kind.geometryItems.isEmpty })
        let world = result.fragment.worldTransform(of: node.id)!
        var points: [SIMD3<Double>] = []
        for item in node.kind.geometryItems {
            guard case .mesh(let ref) = item.source, let m = result.fragment.meshes[ref.meshID] else { continue }
            let t = world.matrix * item.transform.matrix
            points += m.positions.map { (t * SIMD4(SIMD3<Double>($0), 1)).xyz }
        }
        let (lo, hi) = Self.bounds(points)
        #expect(abs(lo.x - (1 - 2)) < 0.05 && abs(hi.x - (1 + 2)) < 0.05)
        #expect(abs(lo.z) < 1e-3 && abs(hi.z - (0.8 + 1.1 + 0.024)) < 0.01)
    }

    @Test func dxfWritesPolyfacesIn3DAndPlatformOutlinesInPlan() throws {
        let (data, _) = try DXFExportHelpers.export(doc, name: "deck-3d.dxf")
        let pairs = DXFPairs.parse(data)
        let entities = DXFPairs.section(pairs, "ENTITIES")
        let polyfaces = entities.filter { $0 == (100, "AcDbPolyFaceMesh") }.count
        #expect(polyfaces == DeckLayout(deck).surfaces.count)
        // Vertex coordinates (millimetres): the deck spans x 1 ± 2 m.
        var xs: [Double] = []
        let list = Array(entities)
        for (i, pair) in list.enumerated() where pair.0 == 100 && pair.1 == "AcDbPolyFaceMeshVertex" {
            if let next = list[(i + 1)...].first(where: { $0.0 == 10 }), let x = Double(next.1.trimmingCharacters(in: .whitespaces)) {
                xs.append(x)
            }
        }
        #expect(abs((xs.min() ?? 0) + 1000) < 50 && abs((xs.max() ?? 0) - 3000) < 50)

        let (plan, _) = try DXFExportHelpers.export(doc, settings: [DXFExporter.viewSetting: "plan"], name: "deck-plan.dxf")
        let planEntities = DXFPairs.section(DXFPairs.parse(plan), "ENTITIES")
        #expect(planEntities.filter { $0 == (0, "LWPOLYLINE") }.count == DeckLayout(deck).platforms.count)
        #expect(planEntities.filter { $0 == (100, "AcDbPolyFaceMesh") }.isEmpty)
    }

    @Test func boxFallbackDrawsTheDeckToo() throws {
        let source = BoxProductGeometry()
        let node = doc.node(deckID)!
        let geometry = try #require(source.geometry(for: node, in: doc))
        #expect(!geometry.isApproximation)
        #expect(geometry.parts.count == DeckLayout(deck).surfaces.count)
        #expect(geometry.parts.allSatisfy { !$0.indices.isEmpty && $0.normals.count == $0.positions.count })
        #expect(source.geometryKey(for: node, in: doc)?.hasPrefix("deck") == true)
    }

    @Test func equipmentCSVListsDeckPlatformsAndLegs() throws {
        let (data, _) = EquipmentListCSVExporter.exportData(doc)
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        let platforms = lines.filter { $0.hasPrefix("Deck platform,") }
        let legs = lines.filter { $0.hasPrefix("Deck leg,") }
        #expect(platforms == ["Deck platform,Staging,Litedeck,2 × 1 m,,0.7,4,,,,,,,,"])
        #expect(legs == ["Deck leg,Staging,Litedeck,Square leg,,0.7,16,,,,,,,,"])
        let total = try #require(lines.first { $0.hasPrefix("Total,,,All items") })
        let platform = try #require(ProductCatalog.bundled.product(id: "litedeck-2-1-m-h80-cm"))
        #expect(total.contains(",\(4 * platform.weight),"))   // the deck's catalog weight is in the totals
    }
}
