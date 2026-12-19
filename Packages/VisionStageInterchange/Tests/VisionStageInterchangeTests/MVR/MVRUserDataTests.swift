import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// PERF-02: parametric parameters travel in VisionStage's own MVR `UserData` block, so
/// VisionStage → MVR → VisionStage keeps decks, trusses and supports editable, while other
/// applications see only the plain geometry.
@Suite("MVR UserData: parametric parameters (PERF-02)")
struct MVRUserDataTests {
    typealias T = MVRExporterTests

    static func document() throws -> StageDocument {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers.append(layer)
        let deck = DeckParameters(width: 6, depth: 4, height: 1, skirtEdges: [.front], railEdges: [.back])
        try doc.insert(deck.makeNode(name: "Deck", position: [1, 2, 0], layerID: layer.id))
        try doc.insert(StageNode(name: "Truss", kind: .parametric(ParametricObject(
            typeID: .truss, parameters: ["length": .length(3), "profile": .string("F34")], catalogProductID: "truss-test-3m",
            function: "Downstage")), transform: StageTransform(translation: [0, 0, 6]), layerID: layer.id))
        try doc.insert(StageNode(name: "Hoist", kind: .parametric(ParametricObject(
            typeID: .support, parameters: ["chainLength": .length(8.25), "capacity": .double(1000 / 3)])),
            transform: StageTransform(translation: [0.1, 0.2, 7]), layerID: layer.id))
        return doc
    }

    static func node(_ doc: StageDocument, named name: String) throws -> StageNode {
        try #require(doc.nodes.values.first { $0.name == name })
    }

    /// Rewrites the scene description of an `.mvr`.
    static func editXML(_ data: Data, _ edit: (String) -> String) throws -> Data {
        var files = try T.entries(data)
        let scene = files.removeValue(forKey: "GeneralSceneDescription.xml")
        let xml = String(decoding: try #require(scene), as: UTF8.self)
        return Synth.mvr(xml: edit(xml), files: files)
    }

    @Test func roundTripRestoresParametersAndOthersSeeGeometry() throws {
        let doc = try Self.document()
        let (data, report) = try T.export(doc)
        let root = try T.sceneXML(data)

        // Other applications: the deck is a SceneObject with real geometry, the truss a Truss.
        let deck = try Self.node(doc, named: "Deck")
        let deckXML = try #require(root.descendants("SceneObject").first { $0["uuid"] == deck.id.uuidString })
        #expect(deckXML.child("Geometries")?.children("Geometry3D").count == 1)
        // VisionStage's block: one entry per parametric object, before the Scene.
        #expect(root.children.map(\.name) == ["UserData", "Scene"])
        let data0 = try #require(root.child("UserData")?.children("Data").first)
        #expect(data0["provider"] == "VisionStage" && data0["ver"] == "1")
        #expect(data0.children("Parametric").count == 3)
        #expect(report.tally("parametric").approximated == 3)

        let back = try T.reimport(data)
        for name in ["Deck", "Truss", "Hoist"] {
            let a = try Self.node(doc, named: name), b = try Self.node(back.fragment, named: name)
            #expect(b.kind == a.kind, "\(name): \(b.kind)")
            #expect(b.transform == a.transform)
        }
        #expect(back.report.tally("parametric.userData").converted == 3)
        // The deck and box meshes the export generated are dropped with their geometry.
        #expect(back.fragment.meshes.isEmpty)
        #expect(back.fragment.foreignData["mvr.UserData"] == nil)
        // Merging the file back into its source changes nothing.
        let plan = try ImportMergeCommand(back, sourceName: "export.mvr").plan(for: doc)
        #expect(plan.summary.updatedNodes.isEmpty, "\(plan.summary)")
    }

    @Test func exportIsDeterministic() throws {
        let doc = try Self.document()
        #expect(try T.export(doc).data == T.export(doc).data)
    }

    @Test func geometryChangedElsewhereKeepsTheFileGeometry() throws {
        let doc = try Self.document()
        let deck = try Self.node(doc, named: "Deck")
        let (data, _) = try T.export(doc)
        let root = try T.sceneXML(data)
        let deckXML = try #require(root.descendants("SceneObject").first { $0["uuid"] == deck.id.uuidString })
        let file = try #require(deckXML.child("Geometries")?.child("Geometry3D")?["fileName"])
        // Another application scaled the deck's mesh.
        let edited = try Self.editXML(data) {
            $0.replacingOccurrences(of: "<Geometry3D fileName=\"\(file)\"/>",
                                    with: "<Geometry3D fileName=\"\(file)\"><Matrix>{2,0,0}{0,1,0}{0,0,1}{0,0,0}</Matrix></Geometry3D>")
        }
        let back = try T.reimport(edited)
        #expect(try Self.node(back.fragment, named: "Deck").kind.tag == .geometry)
        #expect(back.report.tally("parametric.userData").approximated == 1)
        // The others are untouched and still restored.
        #expect(try Self.node(back.fragment, named: "Truss").kind == Self.node(doc, named: "Truss").kind)
    }

    @Test func newerVersionIsNotRead() throws {
        let (data, _) = try T.export(try Self.document())
        let edited = try Self.editXML(data) { $0.replacingOccurrences(of: "provider=\"VisionStage\" ver=\"1\"", with: "provider=\"VisionStage\" ver=\"2\"") }
        let back = try T.reimport(edited)
        #expect(try Self.node(back.fragment, named: "Deck").kind.tag == .geometry)
        #expect(back.report.notes.contains { $0.text.contains("version 2") })
    }

    @Test func otherApplicationsBlocksAreKeptAndOursIsNotDuplicated() throws {
        var (doc, gdtf) = try T.imported(Synth.rig())
        #expect(doc.foreignData["mvr.UserData"]?.contains("Synthetic") == true)
        try doc.insert(DeckParameters(width: 2, depth: 1, height: 0.4).makeNode(name: "Riser", layerID: doc.layers.first?.id))
        let first = try T.export(doc, gdtf: gdtf).data
        let providers1 = try T.sceneXML(first).child("UserData")?.children("Data").map { $0["provider"] ?? "" }
        #expect(providers1 == ["Synthetic", "VisionStage"])

        let back = try T.reimport(first)
        #expect(back.fragment.foreignData["mvr.UserData"]?.contains("Synthetic") == true)
        #expect(back.fragment.foreignData["mvr.UserData"]?.contains("VisionStage") == false)
        var again = StageDocument()
        _ = try ImportMergeCommand(back, sourceName: "rig.mvr").apply(to: &again)
        let second = try T.export(again, gdtf: back.gdtfFiles).data
        let providers2 = try T.sceneXML(second).child("UserData")?.children("Data").map { $0["provider"] ?? "" }
        #expect(providers2 == ["Synthetic", "VisionStage"])
        #expect(try Self.node(again, named: "Riser").kind == Self.node(doc, named: "Riser").kind)
    }

    @Test func payloadSurvivesExactly() throws {
        let p = ParametricObject(typeID: .support, parameters: ["capacity": .double(1000 / 3), "chainLength": .length(0.1 + 0.2)],
                                 catalogProductID: "x/y", function: "a < b & \"c\"")
        let json = try MVRUserData.json(MVRUserData.Payload(p))
        let decoded = try JSONDecoder().decode(MVRUserData.Payload.self, from: Data(json.utf8))
        #expect(decoded == MVRUserData.Payload(p))
    }
}
