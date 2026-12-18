import Foundation
import Testing
import VisionStageCore // deliberately NOT @testable: this is the API the app and Interchange see.

@Suite("Public API")
struct PublicAPITests {
    @Test func buildEditAndQueryWithPublicAPIOnly() throws {
        var doc = VisionStageCore.StageDocument(info: DocumentInfo(title: "Public"), units: DocumentUnits(displayUnit: .feetInches, displayPrecision: 16))
        let layer = DesignLayer(name: "Stage", elevation: 0.5)
        doc.layers.append(layer)
        let cls = StageClass(name: "Deck")
        doc.classes.upsert(cls)
        let format = RecordFormat(name: "Inventory", fields: [.init(name: "Tag", type: .string)])
        doc.recordFormats.upsert(format)
        let type = GDTFFixtureType(name: "Spot", manufacturer: "Generic", fileName: "Generic@Spot@1.gdtf", modes: [.init(name: "Std", footprint: 16)])
        doc.fixtureTypes.upsert(type)

        var deck = StageNode(name: "Deck", kind: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(2)])),
                             transform: StageTransform(translation: SIMD3(1, 0, 0)), layerID: layer.id, classID: cls.id)
        deck.setRecordValue(.string("D-1"), format: format.id, field: "Tag")
        let deckID = try doc.add(deck)
        let fixtureID = try doc.add(StageNode(name: "Spot", kind: .fixture(FixtureData(
            gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Std", patch: DMXPatch(universe: 2, address: 33))),
            transform: StageTransform(translation: SIMD3(0, 0, 1)), layerID: layer.id), under: deckID)

        try doc.updateNode(deckID) { $0.name = "Main deck" }
        #expect(doc.node(deckID)?.name == "Main deck")
        #expect(doc.node(fixtureID)?.parent == .node(deckID))
        #expect(doc.worldTransform(of: fixtureID)?.translation == SIMD3(1, 0, 1.5))
        #expect(doc.nodeIDs(inClass: cls.id) == [deckID])
        #expect(doc.fixtures().first?.fixture.patch?.universe == 2)
        #expect(doc.recordValue(of: deckID, format: format.id, field: "Tag") == .string("D-1"))
        #expect(doc.validate().isEmpty)

        let removed = try doc.removeNode(deckID)
        #expect(doc.nodeCount == 0)
        try doc.insertSubtree(removed)
        #expect(doc.nodeCount == 2)

        let data = try JSONEncoder().encode(doc)
        #expect(try JSONDecoder().decode(StageDocument.self, from: data) == doc)
        #expect(try SampleDocuments.demoRig().validate().isEmpty)
        #expect(!CorePackage.version.isEmpty)
    }
}
