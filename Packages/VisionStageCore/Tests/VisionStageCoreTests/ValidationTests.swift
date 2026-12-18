import Foundation
import Testing
@testable import VisionStageCore

@Suite("Validation")
struct ValidationTests {
    @Test func detectsDanglingReferences() throws {
        var (doc, layer) = makeEmptyDoc()
        let ghostLayer = LayerID(), ghostClass = ClassID(), ghostMesh = MeshID(), ghostMaterial = MaterialID()
        let ghostType = FixtureTypeID(), ghostPosition = HangingPositionID(), ghostFormat = RecordFormatID(), ghostSymbol = SymbolID()
        let plain = try doc.add(StageNode(name: "plain", kind: .group, layerID: layer))
        let a = try doc.add(StageNode(name: "a", kind: .geometry(.mesh(MeshReference(meshID: ghostMesh, materials: [ghostMaterial, nil]))),
                                      layerID: ghostLayer, classID: ghostClass, records: [RecordInstance(formatID: ghostFormat)]))
        let f = try doc.add(StageNode(name: "f", kind: .fixture(FixtureData(
            gdtf: GDTFReference(fixtureTypeID: ghostType), patch: DMXPatch(universe: 1, address: 600),
            focusPointID: plain, hangingPositionID: ghostPosition, multipatchParentID: plain)), layerID: layer))
        let s = try doc.add(StageNode(name: "s", kind: .symbolInstance(SymbolInstance(symbolID: ghostSymbol)), layerID: nil))

        let issues = Set(doc.validate())
        let expected: Set<ValidationIssue> = [
            .unknownLayer(a, ghostLayer), .unknownClass(a, ghostClass), .unknownMesh(a, ghostMesh), .unknownMaterial(a, ghostMaterial),
            .unknownRecordFormat(a, ghostFormat), .unknownFixtureType(f, ghostType), .unknownHangingPosition(f, ghostPosition),
            .invalidFocusPoint(f, plain), .invalidMultipatchParent(f, plain), .invalidDMXAddress(f, DMXAddress(universe: 1, address: 600)),
            .unknownSymbol(s, ghostSymbol), .missingLayer(s),
        ]
        #expect(issues == expected)
    }

    @Test func detectsTableProblems() {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer, layer]
        doc.classes[StageClass.noneID] = nil
        var mesh = SampleDocuments.boxMesh(name: "bad", size: SIMD3(1, 1, 1))
        mesh.parts[0].indices.append(999)
        doc.meshes.upsert(mesh)
        let issues = doc.validate()
        #expect(issues.contains(.missingNoneClass))
        #expect(issues.contains(.duplicateLayerID(layer.id)))
        #expect(issues.contains { if case .invalidMesh(mesh.id, _) = $0 { true } else { false } })
    }

    @Test func detectsCorruptTreeFromDecodedFile() throws {
        // A hand-edited or corrupt file: a child listed under the wrong parent, and an orphan.
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let b = try doc.add(group("B", layer: layer), under: a)
        var json = try jsonString(doc)
        // Make B claim the scene as its parent while A still lists it.
        json = json.replacingOccurrences(of: "\"parent\":{\"id\":\"\(a)\",\"type\":\"node\"}", with: "\"parent\":{\"type\":\"scene\"}")
        let broken = try JSONDecoder().decode(StageDocument.self, from: Data(json.utf8))
        #expect(broken.validate().contains(.brokenParentLink(b)))
        #expect(broken.validate().contains(.unreachableNode(b)))
    }
}
