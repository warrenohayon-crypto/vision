import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("MVR importer")
struct MVRImporterTests {
    static func id(_ n: Int) -> NodeID { NodeID(UUID(uuidString: Synth.uuid(n))!) }
    let registry = FormatRegistry(importers: [MVRImporter(), GDTFImporter()])

    func importRig(_ data: Data = Synth.rig(), options: ImportOptions = ImportOptions()) throws -> ImportResult {
        var result = try MVRImporter().importData(data, fileName: "rig.mvr", options: options)
        try ImportFinisher.finish(&result, options: options)
        return result
    }

    // MARK: Scene graph

    @Test func objectCountsAndKinds() throws {
        let result = try importRig()
        let doc = result.fragment
        #expect(doc.layers.map(\.name) == ["Stage", "Video"])
        #expect(doc.layers.map(\.id.rawValue) == [UUID(uuidString: Synth.uuid(1))!, UUID(uuidString: Synth.uuid(2))!])
        #expect(doc.sceneNodeIDs().count == 11)
        #expect(doc.nodeCount == 13)   // + content of two symdefs (the 3DS-only and the empty one have none)
        func kind(_ n: Int) -> NodeKind.Tag? { doc.node(Self.id(n))?.kind.tag }
        #expect(kind(20) == .group)
        #expect(kind(21) == .geometry)
        #expect(kind(100) == .fixture && kind(101) == .fixture)
        #expect(kind(50) == .focusPoint)
        #expect(doc.node(Self.id(22))?.kind.parametric?.typeID == .truss)
        #expect(doc.node(Self.id(24))?.kind.parametric?.typeID == .support)
        #expect(doc.node(Self.id(30))?.kind.parametric?.typeID == .videoScreen)
        #expect(doc.node(Self.id(31))?.kind.parametric?.typeID == .projector)
        #expect(doc.node(Self.id(22))?.childIDs == [Self.id(100), Self.id(101)])
        #expect(doc.symbols.count == 4)
        #expect(doc.classes.count == 3)   // two + None
        #expect(doc.hangingPositions.count == 1)
        #expect(doc.meshes.count == 2)    // truss.glb + the GDTF base model
        #expect(doc.fixtureTypes.count == 1)
        #expect(doc.validate().isEmpty)
        #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
        #expect(result.report.tally("object.Fixture").converted == 2)
        #expect(result.report.tally("layer").converted == 2)
        // Everything in a layer keeps that layer, children included.
        #expect(doc.node(Self.id(100))?.layerID == LayerID(UUID(uuidString: Synth.uuid(1))!))
    }

    @Test func positionsAndRotationsMatchTheMVRMatrices() throws {
        let doc = try importRig().fragment
        let world = doc.worldTransforms()
        // R-01 §3.3: a child at local (2000, 0, 0) mm in a group at (1000, 0, 0) rotated 90° lands at (1, 2, 0) m.
        expectClose(try #require(world[Self.id(21)]).translation, SIMD3(1, 2, 0), tolerance: 1e-9)
        let deck = try #require(world[Self.id(21)])
        expectClose(deck.apply(toVector: SIMD3(1, 0, 0)), SIMD3(0, 1, 0), tolerance: 1e-12)
        // Fixture 6 m above a truss at 6 m.
        expectClose(try #require(world[Self.id(100)]).translation, SIMD3(0.5, 0, 12), tolerance: 1e-9)
        // Layer elevation 2.5 m.
        #expect(doc.layers[1].elevation == 2.5)
        expectClose(try #require(world[Self.id(30)]).translation, SIMD3(0, -4, 2.5), tolerance: 1e-9)
        expectClose(try #require(world[Self.id(31)]).translation, SIMD3(0, 8, 3.5), tolerance: 1e-9)
        // Local transforms are in metres with the basis unscaled.
        let group = try #require(doc.node(Self.id(20))).transform
        #expect(group.isApproximatelyEqual(to: StageTransform(mvrU: SIMD3(0, 1, 0), v: SIMD3(-1, 0, 0), w: SIMD3(0, 0, 1), o: SIMD3(1, 0, 0))))
    }

    @Test func geometryAndSymbols() throws {
        let doc = try importRig().fragment
        // The glTF triangle's +Y vertex is up (+Z) in the model.
        let mesh = try #require(doc.meshes.values.first { $0.source?.fileName == "truss.glb" })
        #expect(mesh.positions.contains(SIMD3(0, 0, 1)))
        let deckItems = try #require(doc.node(Self.id(21))?.kind.geometryItems)
        #expect(deckItems.count == 1)
        guard case .mesh(let ref) = deckItems[0].source else { Issue.record("expected a mesh"); return }
        #expect(ref.meshID == mesh.id)
        // Nested symbol: Symdef 11 holds a Symbol of Symdef 10, 100 mm up, with its UUID kept.
        let nested = SymbolID(UUID(uuidString: Synth.uuid(11))!)
        let contentID = try #require(doc.symbol(nested)?.rootNodeIDs.first)
        let item = try #require(doc.node(contentID)?.kind.geometryItems.first)
        #expect(item.source == .symbol(SymbolID(UUID(uuidString: Synth.uuid(10))!)))
        expectClose(item.transform.translation, SIMD3(0, 0, 0.1), tolerance: 1e-12)
        #expect(item.sourceID == UUID(uuidString: Synth.uuid(12)))
        // The truss places the nested symbol; the empty and the 3DS-only symdef have no content.
        #expect(doc.node(Self.id(22))?.kind.geometryItems.first?.sourceID == UUID(uuidString: Synth.uuid(23)))
        #expect(doc.symbol(SymbolID(UUID(uuidString: Synth.uuid(14))!))?.rootNodeIDs == [])
        #expect(doc.symbol(SymbolID(UUID(uuidString: Synth.uuid(13))!))?.rootNodeIDs == [])
    }

    @Test func fixturePatchFocusAndIDs() throws {
        let result = try importRig()
        let doc = result.fragment
        let a = try #require(doc.node(Self.id(100))?.kind.fixture)
        #expect(a.patch == DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 1, address: 1)]))   // break 1 is 0 = unpatched
        #expect(a.modeName == "Mode 1 - Standard 16 - bit")
        #expect(a.focusPointID == Self.id(50))
        #expect(a.hangingPositionID == HangingPositionID(UUID(uuidString: Synth.uuid(60))!))
        #expect(a.fixtureID == "101" && a.fixtureIDNumeric == 101 && a.unitNumber == 1)
        #expect(a.customID == 7 && a.customIDType == 1)
        #expect(a.color == CIEColor(x: 0.312712, y: 0.329008, luminance: 100))
        #expect(a.gobo == "gobo1")
        #expect(a.invertPan && !a.invertTilt && a.castsShadows)
        #expect(a.catalogProductID == "robe-megapointe")
        let typeID = try #require(a.gdtf?.fixtureTypeID)
        let type = try #require(doc.fixtureTypes[typeID])
        #expect(type.fileName == "Robin MegaPointe.gdtf")
        #expect(type.details?.modes.count == 2)
        #expect(doc.node(Self.id(100))?.classID == ClassID(UUID(uuidString: Synth.uuid(70))!))
        #expect(doc.node(Self.id(100))?.foreignData["mvr.Connections"]?.hasPrefix("<Connections><Connection") == true)

        let b = try #require(doc.node(Self.id(101))?.kind.fixture)
        #expect(b.patch == DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 1, address: 40)]))
        #expect(b.multipatchParentID == Self.id(100))
        #expect(result.report.tally("focus").converted == 1)
        #expect(result.report.tally("multipatch").converted == 1)
        #expect(result.report.tally("gdtf.fixtureType").converted == 1)
    }

    @Test func dmxAddressForms() {
        #expect(MVRMatrix.dmxAddress("0", dmxBreak: 0) == .unpatched)
        #expect(MVRMatrix.dmxAddress("", dmxBreak: 0) == .unpatched)
        #expect(MVRMatrix.dmxAddress("0.0", dmxBreak: 0) == .unpatched)
        #expect(MVRMatrix.dmxAddress("513", dmxBreak: 1) == .address(DMXAddress(dmxBreak: 1, universe: 2, address: 1)))
        #expect(MVRMatrix.dmxAddress("512", dmxBreak: 0) == .address(DMXAddress(universe: 1, address: 512)))
        #expect(MVRMatrix.dmxAddress("3.17", dmxBreak: 0) == .address(DMXAddress(universe: 3, address: 17)))
        #expect(MVRMatrix.dmxAddress("3.600", dmxBreak: 0) == .invalid)
        #expect(MVRMatrix.dmxAddress("abc", dmxBreak: 0) == .invalid)
        #expect(MVRMatrix.dmxAddress("-4", dmxBreak: 0) == .invalid)
    }

    @Test func parametricObjectsAndOpaqueData() throws {
        let result = try importRig()
        let doc = result.fragment
        let support = try #require(doc.node(Self.id(24))?.kind.parametric)
        #expect(support[parameter: "chainLength"] == .length(2))
        let truss = try #require(doc.node(Self.id(22))?.kind.parametric)
        #expect(truss.function == "FOH bar")
        #expect(truss.hangingPositionID == HangingPositionID(UUID(uuidString: Synth.uuid(60))!))
        #expect(doc.node(Self.id(30))?.foreignData["mvr.Sources"]?.contains("Feed1") == true)
        #expect(doc.node(Self.id(31))?.foreignData["mvr.Projections"]?.contains("movie.mov") == true)
        #expect(doc.node(Self.id(32))?.foreignData["mvr.FutureThing"] == "<FutureThing a=\"1\"/>")
        #expect(doc.foreignData["mvr.MappingDefinitions"]?.contains("Wall feed") == true)
        #expect(doc.foreignData["mvr.UserData"]?.contains("Synthetic") == true)
        // The 3DS mesh is reported, not fatal.
        #expect(result.report.tally("mesh").lost == 1)
        #expect(result.report.messages(for: .lost).contains { $0.text.contains("legacy.3ds") })
        #expect(result.report.tally("element.FutureThing").approximated == 1)
    }

    @Test func unitAndAxisOverridesAndGLTFSettings() throws {
        // A glTF exported in millimetres, declared through the format setting.
        let options = ImportOptions(formatSettings: ["mvr.gltfUnit": "mm"])
        let doc = try importRig(options: options).fragment
        let mesh = try #require(doc.meshes.values.first { $0.source?.fileName == "truss.glb" })
        #expect(mesh.positions.contains(SIMD3(0, 0, 0.001)))
        // A scene-unit override applies to the scene, not to the glTF meshes.
        let cm = try importRig(options: ImportOptions(unitOverride: .centimetre)).fragment
        expectClose(try #require(cm.worldTransforms()[Self.id(21)]).translation, SIMD3(10, 20, 0), tolerance: 1e-9)
        #expect(cm.meshes.values.first { $0.source?.fileName == "truss.glb" }?.positions.contains(SIMD3(0, 0, 1)) == true)
    }

    // MARK: Re-import

    @Test func reimportThroughTheMergeIsIdempotent() async throws {
        let url = try TestFiles.write(Synth.rig(), named: "rig.mvr")
        #expect(try registry.importFormat(for: url).id == "mvr")
        let first = try await registry.importFile(at: url)
        #expect(!first.report.notes.contains { $0.text.contains("inconsistent") })
        var doc = try SampleDocuments.demoRig()
        let before = doc.nodeCount
        _ = try ImportMergeCommand(first).apply(to: &doc)
        #expect(doc.nodeCount == before + first.fragment.nodeCount)
        #expect(doc.validate().isEmpty)

        // Same file again: nothing to do.
        let second = try await registry.importFile(at: url)
        let plan = try ImportMergeCommand(second).plan(for: doc)
        #expect(plan.isNoOp, "re-import changed: \(plan.summary)")

        // The fixture moved in the source: one node updated in place, nothing added.
        let movedURL = try TestFiles.write(Synth.rig(fixtureAX: 1500), named: "rig.mvr")
        let moved = try await registry.importFile(at: movedURL)
        let movedPlan = try ImportMergeCommand(moved).plan(for: doc)
        #expect(movedPlan.summary.addedNodes.isEmpty)
        #expect(movedPlan.summary.updatedNodes == [Self.id(100)])
        _ = try ImportMergeCommand(moved).apply(to: &doc)
        expectClose(try #require(doc.worldTransform(of: Self.id(100))).translation, SIMD3(1.5, 0, 12), tolerance: 1e-9)
        #expect(doc.nodeCount == before + first.fragment.nodeCount)
    }

    // MARK: Damaged and unusual files

    @Test func malformedArchivesThrowClearErrors() throws {
        let importer = MVRImporter()
        #expect(throws: InterchangeError.self) { try importer.importData(Data("PK not really".utf8), fileName: "a.mvr") }
        #expect(throws: InterchangeError.self) { try importer.importData(Synth.rig().prefix(200), fileName: "a.mvr") }
        var noScene = ZipWriter()
        try noScene.add("other.xml", Data("<x/>".utf8))
        #expect(throws: InterchangeError.self) { try importer.importData(try noScene.finish(), fileName: "a.mvr") }
        #expect(throws: InterchangeError.self) { try importer.importData(Synth.mvr(xml: "<GeneralSceneDescription><Scene>"), fileName: "a.mvr") }
        #expect(throws: InterchangeError.self) { try importer.importData(Synth.mvr(xml: "<Other/>"), fileName: "a.mvr") }
        // A corrupted entry (CRC mismatch) in the scene XML.
        var corrupt = Synth.mvr(xml: Synth.rigXML())
        let r = try #require(corrupt.range(of: Data("GeneralSceneDescription.xml".utf8)))
        corrupt[r.upperBound + 40] ^= 0xFF
        #expect(throws: InterchangeError.self) { try importer.importData(corrupt, fileName: "a.mvr") }
        // An empty scene imports as nothing, with a warning.
        let empty = try importer.importData(Synth.mvr(xml: "<GeneralSceneDescription verMajor=\"1\" verMinor=\"6\"/>"), fileName: "a.mvr")
        #expect(empty.fragment.nodeCount == 0)
        #expect(!empty.report.warnings.isEmpty)
    }

    @Test func missingOrBrokenReferencesAreReportedNotFatal() throws {
        let extra = """
        <Fixture name="Orphan" uuid="\(Synth.uuid(200))"><GDTFSpec>Missing@Thing@1.gdtf</GDTFSpec><Focus>\(Synth.uuid(21))</Focus><Addresses><Address break="0">9.999</Address></Addresses></Fixture>
        <Fixture name="Bad multipatch" uuid="\(Synth.uuid(201))" multipatch="\(Synth.uuid(999))"><GDTFSpec>Robin MegaPointe</GDTFSpec><GDTFMode>No such mode</GDTFMode></Fixture>
        <SceneObject name="Broken refs" uuid="\(Synth.uuid(202))"><Classing>\(Synth.uuid(998))</Classing><Matrix>{1,0}{oops}</Matrix><Geometries><Geometry3D fileName="nope.glb"/><Symbol uuid="\(Synth.uuid(203))" symdef="\(Synth.uuid(997))"/></Geometries></SceneObject>
        """
        let result = try importRig(Synth.rig(extraFixtures: extra))
        let doc = result.fragment
        #expect(doc.validate().isEmpty)
        let orphan = try #require(doc.node(Self.id(200))?.kind.fixture)
        #expect(orphan.focusPointID == nil)    // targets a SceneObject, not a FocusPoint
        #expect(orphan.patch == nil)
        let orphanType = try #require(orphan.gdtf?.fixtureTypeID)
        let placeholder = try #require(doc.fixtureTypes[orphanType])
        #expect(placeholder.manufacturer == "Missing" && placeholder.name == "Thing" && placeholder.revision == "1")
        #expect(placeholder.details == nil)
        // A GDTFSpec without the extension finds the archive file and shares the type.
        let bad = try #require(doc.node(Self.id(201))?.kind.fixture)
        #expect(bad.multipatchParentID == nil)
        let badType = try #require(bad.gdtf?.fixtureTypeID)
        #expect(doc.fixtureTypes[badType]?.details != nil)
        #expect(doc.node(Self.id(202))?.classID == StageClass.noneID)
        #expect(doc.node(Self.id(202))?.kind.geometryItems.isEmpty == true)
        let lost = result.report.messages(for: .lost).map(\.text)
        #expect(lost.contains { $0.contains("Missing@Thing@1.gdtf is not in the archive") })
        #expect(lost.contains { $0.contains("9.999") })
        #expect(lost.contains { $0.contains("not a FocusPoint") })
        #expect(lost.contains { $0.contains("not a fixture") })
        #expect(lost.contains { $0.contains("nope.glb") })
        #expect(lost.contains { $0.contains("unknown symdef") })
        #expect(lost.contains { $0.contains("unknown class") })
        #expect(result.report.messages(for: .approximated).contains { $0.text.contains("No such mode") })
        #expect(result.report.messages(for: .approximated).contains { $0.text.contains("unreadable matrix") })
    }

    @Test func badUUIDsGetStableDerivedIDs() throws {
        let extra = """
        <SceneObject name="No UUID"/>
        <SceneObject name="Bad UUID" uuid="not-a-uuid"/>
        <SceneObject name="Duplicate" uuid="\(Synth.uuid(21))"/>
        """
        let data = Synth.rig(extraLayerContent: extra)
        let first = try importRig(data).fragment
        let second = try importRig(data).fragment
        #expect(first.sceneNodeIDs().count == 14)
        #expect(first.sceneNodeIDs() == second.sceneNodeIDs())
        #expect(first.validate().isEmpty)
        #expect(Set(first.sceneNodeIDs()).count == 14)
    }

    @Test func cyclicSymbolsAreBroken() throws {
        let xml = """
        <GeneralSceneDescription verMajor="1" verMinor="6"><Scene><AUXData>
        <Symdef uuid="\(Synth.uuid(1))" name="A"><ChildList><Symbol uuid="\(Synth.uuid(3))" symdef="\(Synth.uuid(2))"/></ChildList></Symdef>
        <Symdef uuid="\(Synth.uuid(2))" name="B"><ChildList><Symbol uuid="\(Synth.uuid(4))" symdef="\(Synth.uuid(1))"/><Geometry3D fileName="t.glb"/></ChildList></Symdef>
        </AUXData><Layers><Layer uuid="\(Synth.uuid(5))" name="L"><ChildList>
        <SceneObject uuid="\(Synth.uuid(6))" name="Uses A"><Geometries><Symbol uuid="\(Synth.uuid(7))" symdef="\(Synth.uuid(1))"/></Geometries></SceneObject>
        </ChildList></Layer></Layers></Scene></GeneralSceneDescription>
        """
        let result = try MVRImporter().importData(Synth.mvr(xml: xml, files: ["t.glb": Synth.triangle]), fileName: "c.mvr")
        #expect(result.fragment.validate().isEmpty)
        #expect(result.report.messages(for: .lost).contains { $0.text.contains("contains itself") })
    }

    @Test func layerMatrixWithMoreThanElevationIsFolded() throws {
        let xml = """
        <GeneralSceneDescription verMajor="1" verMinor="6"><Scene><Layers>
        <Layer uuid="\(Synth.uuid(1))" name="Shifted">\(Synth.matrix(o: SIMD3(1000, 0, 3000)))<ChildList>
        <SceneObject uuid="\(Synth.uuid(2))" name="Thing">\(Synth.matrix(o: SIMD3(0, 500, 0)))</SceneObject>
        </ChildList></Layer></Layers></Scene></GeneralSceneDescription>
        """
        let result = try MVRImporter().importData(Synth.mvr(xml: xml), fileName: "l.mvr")
        #expect(result.fragment.layers[0].elevation == 3)
        expectClose(try #require(result.fragment.worldTransform(of: Self.id(2))).translation, SIMD3(1, 0.5, 3), tolerance: 1e-9)
        #expect(result.report.tally("layer").approximated == 1)
    }

    @Test func fileNameRules() throws {
        // The real R-01 sample has a file literally named ".3ds"; a name without extension means 3DS.
        #expect(MVRFragmentBuilder.fileExtension(".3ds") == "3ds")
        #expect(MVRFragmentBuilder.fileExtension("legacy") == nil)
        #expect(MVRFragmentBuilder.fileExtension("Geo.GLB") == "glb")
        let xml = """
        <GeneralSceneDescription verMajor="1" verMinor="4"><Scene><Layers><Layer uuid="\(Synth.uuid(1))" name="L"><ChildList>
        <SceneObject uuid="\(Synth.uuid(2))" name="Case"><Geometries><Geometry3D fileName="MESH.glb"/><Geometry3D fileName=".3ds"/></Geometries></SceneObject>
        </ChildList></Layer></Layers></Scene></GeneralSceneDescription>
        """
        let decoder: EmbeddedMeshDecoder = { _, name in
            #expect(name == ".3ds")
            return MeshAsset(primitives: [.init(positions: [SIMD3(0, 0, 0), SIMD3(1000, 0, 0), SIMD3(0, 0, 1000)], indices: [0, 1, 2])])
        }
        let result = try MVRImporter(meshDecoders: ["3ds": decoder])
            .importData(Synth.mvr(xml: xml, files: ["mesh.glb": Synth.triangle, ".3ds": Data("x".utf8)]), fileName: "f.mvr")
        let items = try #require(result.fragment.node(Self.id(2))?.kind.geometryItems)
        #expect(items.count == 2)
        // The 3DS decoder output is millimetres, Z up.
        let threeDS = try #require(result.fragment.meshes.values.first { $0.source?.fileName == ".3ds" })
        #expect(threeDS.positions.contains(SIMD3(0, 0, 1)))
    }

    @Test func manyFixturesStayFast() throws {
        let fixtures = (0..<2000).map { i in
            "<Fixture name=\"Wash \(i)\" uuid=\(String(format: "\"C0000000-0000-4000-8000-%012X\"", i))>\(Synth.matrix(o: SIMD3(Double(i % 100) * 600, Double(i / 100) * 600, 7000)))<GDTFSpec>Robin MegaPointe.gdtf</GDTFSpec><GDTFMode>Mode 1 - Standard 16 - bit</GDTFMode><Addresses><Address break=\"0\">\(1 + i * 39)</Address></Addresses></Fixture>"
        }.joined()
        let start = Date()
        let result = try MVRImporter().importData(Synth.rig(extraFixtures: fixtures), fileName: "big.mvr")
        #expect(Date().timeIntervalSince(start) < 20)
        #expect(result.report.tally("fixture").converted == 2002)
        #expect(result.fragment.fixtureTypes.count == 1)
        let last = try #require(result.fragment.node(NodeID(UUID(uuidString: String(format: "C0000000-0000-4000-8000-%012X", 1999))!))?.kind.fixture)
        #expect(last.patch?.primary == DMXAddress(universe: 153, address: 138))   // 1 + 1999 × 39 = 77962 = 152 × 512 + 138
    }

    @Test func cancellationStopsTheImport() async throws {
        let fixtures = (0..<1200).map { "<Fixture name=\"F\($0)\" uuid=\(String(format: "\"C0000000-0000-4000-8000-%012X\"", $0))/>" }.joined()
        let data = Synth.rig(extraFixtures: fixtures)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try MVRImporter().importData(data, fileName: "c.mvr")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
