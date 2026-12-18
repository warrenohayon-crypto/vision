import Foundation
import Testing
@testable import VisionStageCore

/// One test per row of R-01 §7 (MVR → VisionStage), built the way the I-02 importer will build them.
/// MVR lengths are mm; the model is metres, so matrices use `lengthScale: 0.001`.
@Suite("MVR mapping (R-01 §7)")
struct MVRMappingTests {
    static func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "A0000000-0000-4000-8000-%012X", n))! }

    @Test func layerWithElevationKeepsUUID() throws {
        var doc = StageDocument()
        let layer = DesignLayer(id: LayerID(Self.uuid(1)), name: "Truss level", elevation: 6000 * 0.001)
        doc.layers.append(layer)
        let node = try doc.add(StageNode(name: "Thing", kind: .group, layerID: layer.id))
        #expect(doc.layer(LayerID(Self.uuid(1)))?.elevation == 6)
        #expect(doc.worldTransform(of: node)?.translation == SIMD3(0, 0, 6))
    }

    @Test func classWithUUID() throws {
        var doc = StageDocument()
        doc.classes.upsert(StageClass(id: ClassID(Self.uuid(2)), name: "BRB-_chords"))
        #expect(doc.stageClass(named: "BRB-_chords")?.id.rawValue == Self.uuid(2))
        #expect(doc.classes.count == 2) // plus None
    }

    @Test func groupObjectWithLocalTransform() throws {
        var (doc, layer) = makeEmptyDoc()
        let g = try doc.add(StageNode(id: NodeID(Self.uuid(3)), name: "Group", kind: .group,
                                      transform: StageTransform(mvrU: SIMD3(0, 1, 0), v: SIMD3(-1, 0, 0), w: SIMD3(0, 0, 1), o: SIMD3(1000, 0, 0), lengthScale: 0.001),
                                      layerID: layer))
        let child = try doc.add(StageNode(name: "Child", kind: .group, transform: StageTransform(translation: SIMD3(2, 0, 0)), layerID: layer), under: g)
        #expect(approx(doc.worldTransform(of: child)!.translation, SIMD3(1, 2, 0)))
    }

    @Test func sceneObjectWithSeveralGeometriesStaysOneNode() throws {
        var (doc, layer) = makeEmptyDoc()
        let mesh = SampleDocuments.boxMesh(name: "geo1.glb", size: SIMD3(1, 1, 1), source: .init(fileName: "geo1.glb"))
        doc.meshes.upsert(mesh)
        let symdef = SymbolDefinition(id: SymbolID(Self.uuid(4)), name: "Symdef")
        try doc.addSymbol(symdef)
        let obj = StageNode(id: NodeID(Self.uuid(5)), name: "Set piece", kind: .geometry(FreeGeometry(items: [
            .mesh(MeshReference(meshID: mesh.id), transform: StageTransform(translation: SIMD3(0.5, 0, 0))),
            .symbol(symdef.id, transform: StageTransform(translation: SIMD3(-0.5, 0, 0), rotation: .init(ix: 0, iy: 0, iz: 0, r: 1), scale: SIMD3(2, 2, 2))),
        ])), layerID: layer)
        try doc.insert(obj)
        #expect(doc.nodeCount == 1)
        #expect(doc.node(obj.id)?.kind.geometryItems.count == 2)
        #expect(doc.instanceIDs(of: symdef.id) == [obj.id])
        #expect(doc.validate().isEmpty)
    }

    @Test func symdefWithNestedSymbolsAndMeshes() throws {
        var (doc, layer) = makeEmptyDoc()
        let mesh = SampleDocuments.boxMesh(name: "leg.3ds", size: SIMD3(0.05, 0.05, 1))
        doc.meshes.upsert(mesh)
        let leg = SymbolDefinition(id: SymbolID(Self.uuid(6)), name: "Leg")
        let table = SymbolDefinition(id: SymbolID(Self.uuid(7)), name: "Table")
        try doc.addSymbol(leg)
        try doc.addSymbol(table)
        try doc.insert(StageNode(name: "Leg geo", kind: .geometry(.mesh(MeshReference(meshID: mesh.id)))), into: .symbol(leg.id))
        try doc.insert(StageNode(name: "Legs", kind: .geometry(FreeGeometry(items: [
            .symbol(leg.id, transform: StageTransform(translation: SIMD3(-0.5, -0.5, 0))),
            .symbol(leg.id, transform: StageTransform(translation: SIMD3(0.5, 0.5, 0))),
        ]))), into: .symbol(table.id))
        try doc.add(StageNode(id: NodeID(Self.uuid(8)), name: "Table 1", kind: .symbolInstance(SymbolInstance(symbolID: table.id)), layerID: layer))
        #expect(doc.symbolsReachable(from: table.id) == [leg.id])
        #expect(doc.validate().isEmpty)
    }

    @Test func fixtureCarriesAllMVRFields() throws {
        var (doc, layer) = makeEmptyDoc()
        let type = GDTFFixtureType(gdtfFixtureTypeID: Self.uuid(9), revision: "Rev 3", name: "MegaPointe", manufacturer: "Robe",
                                   fileName: "Robe@Robin_MegaPointe@Rev3.gdtf", modes: [.init(name: "Mode 1 - Standard 16 bit", footprint: 39)])
        doc.fixtureTypes.upsert(type)
        let position = HangingPosition(id: HangingPositionID(Self.uuid(10)), name: "FOH")
        doc.hangingPositions.upsert(position)
        let focus = try doc.add(StageNode(id: NodeID(Self.uuid(11)), name: "DSC", kind: .focusPoint(FocusPoint()), layerID: layer))
        // Two DMX breaks; the second given in MVR absolute form (513 → universe 2, address 1).
        let fixture = FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Mode 1 - Standard 16 bit",
                                  patch: DMXPatch(addresses: [DMXAddress(universe: 1, address: 1), DMXAddress(dmxBreak: 1, absolute: 513)!]),
                                  fixtureID: "A12", fixtureIDNumeric: 112, unitNumber: 3, customID: 7, customIDType: 2, function: "Key light",
                                  focusPointID: focus, hangingPositionID: position.id, color: CIEColor(x: 0.3127, y: 0.329, luminance: 100),
                                  gobo: "Gobo 1", invertPan: true, invertTilt: false, castsShadows: true)
        let id = try doc.add(StageNode(id: NodeID(Self.uuid(12)), name: "Spot 1", kind: .fixture(fixture), layerID: layer,
                                       foreignData: ["mvr.Protocols": "<Protocols><Protocol name=\"Art-Net\"/></Protocols>"]))
        let stored = try #require(doc.node(id)?.kind.fixture)
        #expect(stored == fixture)
        #expect(stored.patch?.addresses.last == DMXAddress(dmxBreak: 1, universe: 2, address: 1))
        #expect(doc.fixtureType(gdtfFixtureTypeID: Self.uuid(9), revision: "Rev 3")?.id == type.id)

        // Multipatch: a repeat of the fixture at another place and address.
        let repeatID = try doc.add(StageNode(name: "Spot 1 (multipatch)", kind: .fixture(FixtureData(
            gdtf: GDTFReference(fixtureTypeID: type.id), modeName: fixture.modeName, patch: DMXPatch(universe: 3, address: 1),
            multipatchParentID: id)), layerID: layer))
        #expect(doc.node(repeatID)?.kind.fixture?.multipatchParentID == id)
        #expect(doc.validate().isEmpty)
        #expect(try jsonRoundTrip(doc) == doc)
    }

    @Test func trussAsParametricWithImportedGeometryAndChildFixture() throws {
        var (doc, layer) = makeEmptyDoc()
        let mesh = SampleDocuments.boxMesh(name: "truss.glb", size: SIMD3(3, 0.3, 0.3))
        doc.meshes.upsert(mesh)
        let position = HangingPosition(name: "Mid truss")
        doc.hangingPositions.upsert(position)
        let truss = try doc.add(StageNode(id: NodeID(Self.uuid(13)), name: "Truss 3m", kind: .parametric(ParametricObject(
            typeID: .truss, parameters: ["length": .length(3)], hangingPositionID: position.id, function: "Lighting",
            importedGeometry: [.mesh(MeshReference(meshID: mesh.id))])), transform: StageTransform(translation: SIMD3(0, 0, 6)), layerID: layer))
        // A fixture in the truss's ChildList, and an accessory attached to a GDTF geometry of that fixture.
        let fixture = try doc.add(StageNode(id: NodeID(Self.uuid(14)), name: "Spot", kind: .fixture(FixtureData(hangingPositionID: position.id)),
                                            transform: StageTransform(translation: SIMD3(1, 0, -0.3)), layerID: layer), under: truss)
        let accessory = try doc.add(StageNode(id: NodeID(Self.uuid(15)), name: "Top hat", kind: .group, layerID: layer,
                                              attachmentPoint: "Base.Yoke.Head"), under: fixture)
        #expect(doc.node(accessory)?.attachmentPoint == "Base.Yoke.Head")
        #expect(approx(doc.worldTransform(of: fixture)!.translation, SIMD3(1, 0, 5.7)))
        #expect(doc.node(truss)?.kind.geometryItems.count == 1)
        #expect(doc.validate().isEmpty)
    }

    @Test func supportVideoScreenAndProjectorAsParametric() throws {
        var (doc, layer) = makeEmptyDoc()
        let hoist = try doc.add(StageNode(id: NodeID(Self.uuid(16)), name: "Hoist 1", kind: .parametric(ParametricObject(
            typeID: .support, parameters: ["chainLength": .length(12), "capacityKg": .double(1000)])), layerID: layer))
        let screen = try doc.add(StageNode(id: NodeID(Self.uuid(17)), name: "LED wall", kind: .parametric(ParametricObject(
            typeID: .videoScreen, parameters: [
                "sources": .array([.dictionary(["type": .string("NDI"), "value": .string("Main"), "linkedGeometry": .string("Display")])]),
            ])), layerID: layer))
        let projector = try doc.add(StageNode(id: NodeID(Self.uuid(18)), name: "Projector", kind: .parametric(ParametricObject(
            typeID: .projector, parameters: ["projections": .array([.dictionary(["source": .string("File"), "scaleHandling": .string("ScaleKeepRatio")])])])),
            layerID: layer))
        #expect(doc.node(hoist)?.kind.parametric?[parameter: "chainLength"] == .length(12))
        #expect(doc.node(screen)?.kind.parametric?.typeID == .videoScreen)
        #expect(doc.node(projector)?.kind.parametric?.typeID == .projector)
        #expect(try jsonRoundTrip(doc) == doc)
    }

    @Test func focusPointWithGeometry() throws {
        var (doc, layer) = makeEmptyDoc()
        let mesh = SampleDocuments.boxMesh(name: "marker", size: SIMD3(0.1, 0.1, 0.1))
        doc.meshes.upsert(mesh)
        let fp = try doc.add(StageNode(id: NodeID(Self.uuid(19)), name: "Focus", kind: .focusPoint(FocusPoint(geometry: [.mesh(MeshReference(meshID: mesh.id))])), layerID: layer))
        #expect(doc.nodeIDs(ofKind: .focusPoint) == [fp])
        #expect(doc.validate().isEmpty)
    }

    @Test func userDataAndConnectionsAreKeptOpaque() throws {
        var (doc, layer) = makeEmptyDoc()
        doc.foreignData["mvr.UserData"] = "<UserData><Data provider=\"X\"/></UserData>"
        let n = try doc.add(StageNode(name: "Obj", kind: .group, layerID: layer, foreignData: ["mvr.Connections": "<Connections/>"]))
        let decoded = try jsonRoundTrip(doc)
        #expect(decoded.foreignData["mvr.UserData"] == doc.foreignData["mvr.UserData"])
        #expect(decoded.node(n)?.foreignData["mvr.Connections"] == "<Connections/>")
    }

    /// Re-import: the importer looks nodes up by their MVR UUID and updates them in place.
    @Test func reimportUpdatesInsteadOfDuplicating() throws {
        var (doc, layer) = makeEmptyDoc()
        let mvrUUID = Self.uuid(20)
        func importFixture(address: Int, into doc: inout StageDocument) throws {
            let id = NodeID(mvrUUID)
            let kind = NodeKind.fixture(FixtureData(patch: DMXPatch(universe: 1, address: address)))
            if doc.contains(id) {
                try doc.updateNode(id) { $0.kind = kind }
            } else {
                try doc.insert(StageNode(id: id, name: "Spot", kind: kind, layerID: layer))
            }
        }
        try importFixture(address: 1, into: &doc)
        try importFixture(address: 101, into: &doc)
        #expect(doc.nodeCount == 1)
        #expect(doc.node(NodeID(mvrUUID))?.kind.fixture?.patch?.address == 101)
    }
}
