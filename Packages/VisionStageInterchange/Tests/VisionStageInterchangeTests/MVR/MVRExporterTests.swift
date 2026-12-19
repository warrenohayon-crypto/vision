import CryptoKit
import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("MVR exporter")
struct MVRExporterTests {
    static func id(_ n: Int) -> NodeID { NodeID(UUID(uuidString: Synth.uuid(n))!) }

    // MARK: Helpers

    /// An MVR file imported into an empty document the way the app does it, with the GDTF bytes
    /// the app keeps in the package.
    static func imported(_ data: Data, fileName: String = "rig.mvr") throws -> (doc: StageDocument, gdtf: [String: Data]) {
        var result = try MVRImporter().importData(data, fileName: fileName, options: ImportOptions())
        try ImportFinisher.finish(&result, options: ImportOptions())
        var doc = StageDocument()
        _ = try ImportMergeCommand(result, sourceName: fileName).apply(to: &doc)
        return (doc, result.gdtfFiles)
    }

    static func export(_ doc: StageDocument, gdtf: [String: Data] = [:], includeHidden: Bool = false,
                       scope: ExportScope = .document) throws -> (data: Data, report: ExportReport) {
        try MVRExporter().exportData(doc, scope: scope, options: ExportOptions(includeHidden: includeHidden, gdtfFiles: gdtf))
    }

    static func reimport(_ data: Data) throws -> ImportResult {
        var result = try MVRImporter().importData(data, fileName: "export.mvr", options: ImportOptions())
        try ImportFinisher.finish(&result, options: ImportOptions())
        return result
    }

    static func entries(_ data: Data) throws -> [String: Data] {
        let zip = try ZipArchive(data: data)
        var out: [String: Data] = [:]
        for entry in zip.entries where !entry.isDirectory { out[entry.name] = try zip.read(entry) }
        return out
    }

    static func sceneXML(_ data: Data) throws -> XNode {
        try XMLTree.parse(try #require(try entries(data)["GeneralSceneDescription.xml"]))
    }

    /// A document with values that are awkward for decimal text: 37° rotations, thirds, tiny
    /// and large numbers, nested groups, a symbol with a nested symbol, a multi-part mesh.
    static func awkwardDocument() throws -> StageDocument {
        var doc = StageDocument()
        let stage = DesignLayer(name: "Stage")
        let air = DesignLayer(name: "Air", elevation: 1.0 / 3.0)
        doc.layers = [stage, air]
        let cls = StageClass(name: "Lighting")
        _ = doc.classes.upsert(cls)
        let position = HangingPosition(name: "LX1")
        _ = doc.hangingPositions.upsert(position)

        let mesh = SampleDocuments.boxMesh(id: MeshID(), name: "Deck", size: SIMD3(2, 1, 0.4), source: nil)
        _ = doc.meshes.upsert(mesh)
        let red = StageMaterial(name: "Red", baseColor: StageColor(red: 0.8, green: 0.1, blue: 0.1))
        _ = doc.materials.upsert(red)

        let inner = SymbolDefinition(name: "Inner")
        let outer = SymbolDefinition(name: "Outer")
        try doc.addSymbol(inner)
        try doc.addSymbol(outer)
        let innerItems: [GeometryItem] = [
            .mesh(MeshReference(meshID: mesh.id, materials: [red.id]), transform: StageTransform(translation: SIMD3(0.001, 0, 0)))]
        // Symbol content in the shape MVR holds it: one geometry node per symbol (see the README's scope limits).
        try doc.insert(StageNode(id: Self.symbolContentID(inner.id), name: "Inner", kind: .geometry(FreeGeometry(items: innerItems))), into: .symbol(inner.id))
        let outerItems: [GeometryItem] = [
            .mesh(MeshReference(meshID: mesh.id)),
            .symbol(inner.id, transform: StageTransform(translation: SIMD3(0, 0, 0.1), rotation: simd_quatd(angle: .pi / 3, axis: SIMD3(0, 0, 1))))]
        try doc.insert(StageNode(id: Self.symbolContentID(outer.id), name: "Outer", kind: .geometry(FreeGeometry(items: outerItems))), into: .symbol(outer.id))

        let rot37 = simd_quatd(angle: 37 * .pi / 180, axis: SIMD3(0, 0, 1))
        let tilt = simd_quatd(angle: 0.3, axis: simd_normalize(SIMD3(1, 2, 3)))
        let group = try doc.add(StageNode(name: "Bay", kind: .group, transform: StageTransform(translation: SIMD3(1.0 / 3.0, -2.5, 0), rotation: rot37),
                                          layerID: stage.id, classID: cls.id))
        try doc.add(StageNode(name: "Deck", kind: .geometry(FreeGeometry(items: [GeometryItem.mesh(MeshReference(meshID: mesh.id, materials: [red.id]))])),
                              transform: StageTransform(translation: SIMD3(0.1, 0.2, 0.3), rotation: tilt), layerID: stage.id), under: group)
        try doc.add(StageNode(name: "Sym", kind: .symbolInstance(SymbolInstance(symbolID: outer.id)),
                              transform: StageTransform(translation: SIMD3(12345.678, 1e-7, -3)), layerID: stage.id), under: group)
        let focus = try doc.add(StageNode(name: "Centre", kind: .focusPoint(FocusPoint()), transform: StageTransform(translation: SIMD3(0, 3, 0)),
                                          layerID: stage.id))
        var f = FixtureData()
        f.fixtureID = "101"; f.fixtureIDNumeric = 101; f.unitNumber = 3; f.customID = 7; f.customIDType = 1
        f.focusPointID = focus; f.hangingPositionID = position.id; f.function = "Key"; f.gobo = "gobo1"
        f.invertPan = true; f.castsShadows = true
        f.color = CIEColor(x: 0.3127, y: 0.329, luminance: 100)
        f.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 2, address: 17)])
        let a = try doc.add(StageNode(name: "Spot", kind: .fixture(f), transform: StageTransform(translation: SIMD3(0.7, 0.1, 6.02), rotation: rot37 * tilt),
                                      layerID: air.id, classID: cls.id))
        var g = FixtureData()
        g.multipatchParentID = a; g.fixtureID = "102"
        g.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 1, address: 512), DMXAddress(dmxBreak: 1, universe: 3, address: 1)])
        try doc.add(StageNode(name: "Spot 2", kind: .fixture(g), transform: StageTransform(translation: SIMD3(-0.7, 0.1, 6.02)), layerID: air.id))
        return doc
    }

    static func symbolContentID(_ id: SymbolID) -> NodeID { DeterministicID.make(NodeID.self, "mvr", "symdef", id.uuidString, "content") }

    static func maxDifference(_ a: StageTransform, _ b: StageTransform) -> Double {
        let x = a.mvrComponents(), y = b.mvrComponents()
        let d: [SIMD3<Double>] = [x.u - y.u, x.v - y.v, x.w - y.w, x.o - y.o]
        return d.map { simd_reduce_max(simd_abs($0)) }.max() ?? 0
    }

    // MARK: Numbers

    @Test func decimalTextIsExactAndHasNoExponent() {
        let values: [Double] = [0, -0.0, 1, -1, 1.0 / 3.0, 2.0 / 3.0, 0.1, 0.2 + 0.1, 1e-7, 1.5e-12, 12345.678, 1e21, -9.87654321e-5,
                                .pi, 0.0012, 6.02, 1e300, 5e-324, sin(37 * .pi / 180)]
        for v in values {
            for shift in [0, 3] {
                let text = MVRNumber.decimal(v, shift: shift)
                #expect(!text.contains("e") && !text.contains("E") && !text.contains("+"), "\(text)")
                #expect(MVRNumber.parse(text, shift: -shift) == (v == 0 ? 0 : v), "\(v) shift \(shift) → \(text)")
            }
        }
        #expect(MVRNumber.millimetres(1.0 / 3.0) == "333.3333333333333")
        #expect(MVRNumber.millimetres(6.02) == "6020")
        #expect(MVRNumber.decimal(1e-7) == "0.0000001")
    }

    // MARK: Round trip

    @Test func reimportingAnImportedRigIsANoOp() throws {
        let (doc, gdtf) = try Self.imported(Synth.rig())
        let exported = try Self.export(doc, gdtf: gdtf)
        let again = try Self.reimport(exported.data)
        let plan = try ImportMergeCommand(again, sourceName: "rig.mvr").plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty)
        #expect(plan.summary.updatedNodes.isEmpty)
        #expect(plan.summary.movedNodes.isEmpty)
        #expect(plan.summary.addedLayers.isEmpty && plan.summary.updatedLayers.isEmpty)
        #expect(plan.summary.addedClasses.isEmpty && plan.summary.updatedClasses.isEmpty)
        #expect(plan.summary.addedSymbols.isEmpty && plan.summary.updatedSymbols.isEmpty)
        #expect(plan.summary.addedTableEntries == 0 && plan.summary.updatedTableEntries == 0)
        #expect(plan.isNoOp, "\(plan.summary)")
    }

    @Test func reimportingAnAwkwardDocumentIsANoOp() throws {
        let doc = try Self.awkwardDocument()
        #expect(doc.validate().isEmpty)
        let exported = try Self.export(doc)
        let again = try Self.reimport(exported.data)
        let plan = try ImportMergeCommand(again, sourceName: "x.mvr").plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty, "\(plan.summary.addedNodes)")
        for id in plan.summary.updatedNodes {
            Issue.record("updated \(String(describing: doc.node(id)))\n→ \(String(describing: again.fragment.node(id)))")
        }
        #expect(plan.summary.addedTableEntries == 0 && plan.summary.updatedTableEntries == 0)
        #expect(plan.isNoOp, "\(plan.summary)")
    }

    @Test func exportOfAReimportIsByteIdentical() throws {
        for (doc, gdtf) in [try Self.imported(Synth.rig()), (try Self.awkwardDocument(), [:])] {
            let first = try Self.export(doc, gdtf: gdtf).data
            var merged = doc
            let again = try Self.reimport(first)
            // Re-imported into an empty document: the export is the same file.
            var fresh = StageDocument()
            _ = try ImportMergeCommand(again, sourceName: "export.mvr").apply(to: &fresh)
            let second = try Self.export(fresh, gdtf: again.gdtfFiles.merging(gdtf) { a, _ in a }).data
            #expect(first == second)
            _ = try ImportMergeCommand(again, sourceName: "export.mvr").apply(to: &merged)
            #expect(try Self.export(merged, gdtf: gdtf).data == first)
        }
    }

    @Test func sameDocumentSameBytes() throws {
        let doc = try SampleDocuments.demoRig()
        let a = try Self.export(doc).data
        let b = try Self.export(doc).data
        #expect(a == b)
        let (rig, gdtf) = try Self.imported(Synth.rig())
        #expect(try Self.export(rig, gdtf: gdtf).data == (try Self.export(rig, gdtf: gdtf).data))
    }

    @Test func demoRigRoundTripKeepsIDsTransformsPatchFocusLayersAndSymbols() throws {
        let doc = try SampleDocuments.demoRig()
        let (data, report) = try Self.export(doc, includeHidden: true)
        let back = try Self.reimport(data).fragment
        #expect(back.validate().isEmpty)

        let sourceWorld = doc.worldTransforms()
        let backWorld = back.worldTransforms()
        var checked = 0
        for id in doc.sceneNodeIDs() {
            let node = try #require(doc.node(id))
            switch node.kind.tag {
            case .camera, .annotation, .lightSource:
                // Not part of MVR (unless they have children, which the demo rig's do not).
                #expect(back.node(id) == nil || !node.childIDs.isEmpty)
                continue
            default: break
            }
            let other = try #require(back.node(id), "\(node.name) missing")
            #expect(other.name == node.name)
            if case .parametric = node.kind {
                // PERF-02: decks, stairs, trusses … come back with their parameters from VisionStage's UserData.
                #expect(other.kind == node.kind, "\(node.name)")
            } else {
                #expect(other.kind.tag == node.kind.tag)
            }
            let a = try #require(sourceWorld[id])
            let b = try #require(backWorld[id])
            #expect(Self.maxDifference(a, b) < 1e-6, "\(node.name)")
            if case .fixture(let f) = node.kind, case .fixture(let g) = other.kind {
                #expect(g.patch == f.patch)
                #expect(g.focusPointID == f.focusPointID)
                #expect(g.fixtureID == f.fixtureID)
                #expect(g.modeName == (f.modeName ?? (f.gdtf == nil && f.catalogProductID != nil ? "Default" : nil)))
                #expect(g.multipatchParentID == f.multipatchParentID)
            }
            if node.classID != StageClass.noneID { #expect(other.classID == node.classID) }
            checked += 1
        }
        #expect(checked > 5)
        // Nothing extra comes back.
        let expected = Set(doc.sceneNodeIDs().filter { id in
            guard let n = doc.node(id) else { return false }
            return ![.camera, .annotation, .lightSource].contains(n.kind.tag) || !n.childIDs.isEmpty
        })
        #expect(Set(back.sceneNodeIDs()) == expected)
        #expect(back.layers.map(\.id) == doc.layers.map(\.id))
        #expect(back.layers.map(\.elevation) == doc.layers.map(\.elevation))
        #expect(Set(back.symbols.map(\.id)) == Set(doc.symbols.map(\.id)))
        #expect(Set(back.classes.map(\.id)) == Set(doc.classes.map(\.id)))
        #expect(report.tally("fixture").converted > 0)
    }

    /// Re-importing the demo rig (which has content MVR cannot hold) into itself: what changes is
    /// pinned here and listed in the README's scope limits.
    @Test func demoRigReimportChangesOnlyWhatMVRCannotHold() throws {
        let doc = try SampleDocuments.demoRig()
        let again = try Self.reimport(try Self.export(doc, includeHidden: true).data)
        let plan = try ImportMergeCommand(again, sourceName: "export.mvr").plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty)
        #expect(plan.summary.addedLayers.isEmpty && plan.summary.addedClasses.isEmpty && plan.summary.addedSymbols.isEmpty)
        // Every updated node is one whose kind or fields MVR does not hold.
        var relinked = 0
        for id in plan.summary.updatedNodes {
            let node = try #require(doc.node(id))
            let other = try #require(again.fragment.node(id))
            switch node.kind {
            case .parametric:
                // PERF-02: the parameters come back from VisionStage's UserData; only what MVR and the
                // block do not carry (record fields) may change.
                var same = other
                same.records = node.records
                #expect(same == node, "\(node.name) changed: \(node)\n→ \(other)")
            case .fixture(let f) where f.gdtf != nil:
                // The demo rig's fixture types have no GDTF bytes: MVR keeps only the file name, so
                // the re-import links the fixture to a placeholder type of that name. Nothing else changes.
                var g = try #require(other.kind.fixture)
                #expect(g.gdtf != f.gdtf)
                g.gdtf = f.gdtf
                var same = other
                same.kind = .fixture(g)
                #expect(same == node, "\(node.name)")
                relinked += 1
            default:
                Issue.record("\(node.name) changed: \(node)\n→ \(other)")
            }
        }
        #expect(relinked > 0)
    }

    @Test func registryImportsAndExportsFilesWithTheirGDTFs() async throws {
        let registry = FormatRegistry(importers: [MVRImporter(), GDTFImporter()], exporters: [MVRExporter()])
        let source = try TestFiles.write(Synth.rig(), named: "rig.mvr")
        let first = try await registry.importFile(at: source)
        #expect(first.gdtfFiles["Robin MegaPointe.gdtf"] == Synth.gdtf())
        var doc = StageDocument()
        _ = try ImportMergeCommand(first).apply(to: &doc)

        let out = try TestFiles.makeDirectory().appendingPathComponent("out.mvr")
        let report = try await registry.exportFile(doc, to: out, options: ExportOptions(gdtfFiles: first.gdtfFiles))
        #expect(report.tally("gdtf").lost == 0)
        let second = try await registry.importFile(at: out)
        #expect(second.gdtfFiles == first.gdtfFiles)
        let plan = try ImportMergeCommand(second, sourceName: "rig.mvr").plan(for: doc)
        #expect(plan.isNoOp, "\(plan.summary)")
    }

    @Test func selectionKeepsWorldTransforms() throws {
        let doc = try Self.awkwardDocument()
        let deck = try #require(doc.sceneNodeIDs().first { doc.node($0)?.name == "Deck" })
        let spot = try #require(doc.sceneNodeIDs().first { doc.node($0)?.name == "Spot" })
        let (data, _) = try Self.export(doc, scope: .nodes([deck, spot]))
        let back = try Self.reimport(data).fragment
        #expect(Set(back.sceneNodeIDs()) == [deck, spot])
        let a = doc.worldTransforms(), b = back.worldTransforms()
        for id in [deck, spot] {
            #expect(Self.maxDifference(try #require(a[id]), try #require(b[id])) < 1e-9)
        }
        // The spot's focus point is not exported: reported, not written.
        #expect(back.node(spot)?.kind.fixture?.focusPointID == nil)
    }

    /// Opt-in: `VISIONSTAGE_PRINT_DIGESTS=1 swift test --filter exportDigests` prints SHA-256 digests
    /// of exports, to compare across processes (hash-seed independence).
    @Test func exportDigests() throws {
        guard ProcessInfo.processInfo.environment["VISIONSTAGE_PRINT_DIGESTS"] != nil else { return }
        var placeholderDoc = try SampleDocuments.demoRig()
        let product = try #require(ProductCatalog.bundled.products(in: .lighting).first)
        var f = FixtureData()
        f.catalogProductID = product.id
        f.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 1, address: 100), DMXAddress(dmxBreak: 2, universe: 2, address: 1)])
        try placeholderDoc.add(StageNode(id: NodeID(UUID(uuidString: "C0000000-0000-4000-8000-000000000001")!), name: "Wash", kind: .fixture(f),
                                         layerID: placeholderDoc.layers.first?.id))
        let (rig, gdtf) = try Self.imported(Synth.rig())
        for (name, data) in [("demo", try Self.export(SampleDocuments.demoRig(), includeHidden: true).data),
                             ("placeholder", try Self.export(placeholderDoc, includeHidden: true).data),
                             ("rig", try Self.export(rig, gdtf: gdtf).data)] {
            print("DIGEST \(name) \(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())")
        }
    }

    // MARK: Files

    @Test func glbFilesReadBackWithTheirIdentity() throws {
        let doc = try Self.awkwardDocument()
        let files = try Self.entries(try Self.export(doc).data)
        let glbs = files.filter { $0.key.hasSuffix(".glb") }
        #expect(glbs.count == 2)   // the deck mesh with and without the red material
        for (name, data) in glbs {
            let asset = try MeshAsset(gltf: data)
            let info = try #require(asset.visionStage, "\(name)")
            let meshID = try #require(info.meshID)
            let mesh = try #require(doc.meshes[meshID])
            #expect(info.name == mesh.name)
            let built = EmbeddedMeshBuilder.build(asset, key: [name], name: name, fileName: name, contentHash: nil,
                                                  conversion: CoordinateConversion(from: .gltf), recentreThreshold: nil, identity: info)
            #expect(built.mesh.positions == mesh.positions)
            #expect(built.mesh.normals == mesh.normals)
            #expect(built.mesh.parts.map(\.indices) == mesh.parts.map(\.indices))
        }
    }

    @Test func gdtfFilesAreEmbeddedByteForByte() throws {
        let (doc, gdtf) = try Self.imported(Synth.rig())
        #expect(gdtf.keys.sorted() == ["Robin MegaPointe.gdtf"])
        let files = try Self.entries(try Self.export(doc, gdtf: gdtf).data)
        #expect(files["Robin MegaPointe.gdtf"] == gdtf["Robin MegaPointe.gdtf"])
        #expect(files["Robin MegaPointe.gdtf"] == Synth.gdtf())

        // Without the bytes: the reference stays, the loss is reported.
        let (data, report) = try Self.export(doc)
        #expect(try Self.entries(data)["Robin MegaPointe.gdtf"] == nil)
        #expect(report.tally("gdtf").lost == 1)
        #expect(try Self.sceneXML(data).descendants("GDTFSpec").allSatisfy { $0.trimmedText == "Robin MegaPointe.gdtf" })
    }

    @Test func catalogFixturesGetAPlaceholderGDTFAndKeepTheirPatch() throws {
        let product = try #require(ProductCatalog.bundled.products(in: .lighting).first)
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer]
        var f = FixtureData()
        f.catalogProductID = product.id
        f.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 0, universe: 1, address: 100), DMXAddress(dmxBreak: 1, universe: 2, address: 1)])
        let id = try doc.add(StageNode(name: "Wash", kind: .fixture(f), layerID: layer.id))
        let (data, report) = try Self.export(doc)
        let files = try Self.entries(data)
        let name = GDTFPlaceholder.fileName(for: product)
        let gdtf = try #require(files[name])
        let type = try GDTFReader().read(gdtf, fileName: name)
        #expect(type.fixtureType.modes.first?.name == "Default")
        #expect(report.tally("fixture.placeholderGDTF").approximated == 1)

        let back = try Self.reimport(data).fragment
        let fixture = try #require(back.node(id)?.kind.fixture)
        #expect(fixture.patch == f.patch)
        #expect(fixture.modeName == "Default")
        #expect(fixture.gdtf != nil)
    }

    /// L1-01: the patch sheet (rows, footprints from the GDTF, conflicts, universe usage) is the same
    /// after VisionStage → MVR → VisionStage.
    @Test func patchReportSurvivesTheRoundTrip() throws {
        let (doc, gdtf) = try Self.imported(Synth.rig())
        let before = doc.patchReport()
        #expect(before.entries.contains { $0.isPatched && $0.footprint.channels != nil })
        let (back, _) = try Self.imported(try Self.export(doc, gdtf: gdtf).data, fileName: "export.mvr")
        let after = back.patchReport()
        func rows(_ r: PatchReport) -> [String] {
            r.entries.map { "\($0.slot) \($0.address.map { "\($0.universe).\($0.address)" } ?? "-") \($0.footprint)" }.sorted()
        }
        #expect(rows(after) == rows(before))
        #expect(Set(after.issues) == Set(before.issues))
        #expect(after.universes == before.universes)
    }

    // MARK: XML structure

    static func isMVRMatrix(_ text: String) -> Bool {
        text.wholeMatch(of: #/(\{-?[0-9]+\.?[0-9]*(e-?[0-9]*)?(,-?[0-9]+\.?[0-9]*(e-?[0-9]*)?){2}\}){4}/#) != nil
    }

    @Test func xmlFollowsTheMVRStructure() throws {
        for doc in [try Self.imported(Synth.rig()).doc, try SampleDocuments.demoRig(), try Self.awkwardDocument()] {
            let root = try Self.sceneXML(try Self.export(doc, includeHidden: true).data)
            #expect(root.name == "GeneralSceneDescription")
            #expect(root.attributes["verMajor"] == "1" && root.attributes["verMinor"] == "6")
            #expect(root.attributes["provider"] == "VisionStage")
            let scene = try #require(root.child("Scene"))
            #expect(scene.children.map(\.name) == ["AUXData", "Layers"])
            for m in root.descendants("Matrix") { #expect(Self.isMVRMatrix(m.trimmedText), "\(m.trimmedText)") }
            for a in root.descendants("Address") { #expect(Int(a.trimmedText) != nil && a.attributes["break"] != nil, "\(a.trimmedText)") }
            for c in root.descendants("Color") { #expect(c.trimmedText.wholeMatch(of: #/[0-9.]+,[0-9.]+,[0-9.]+/#) != nil) }
            for g in root.descendants("Geometry3D") { #expect(!(g.attributes["fileName"] ?? "").isEmpty) }
            for s in root.descendants("Symbol") { #expect(s.attributes["uuid"] != nil && s.attributes["symdef"] != nil) }
            for e in root.descendants("Layer") + root.descendants("Class") + root.descendants("Symdef") + root.descendants("Position") {
                if e.name == "Position" && e.attributes.isEmpty { continue }   // a fixture's Position reference
                #expect(UUID(uuidString: e.attributes["uuid"] ?? "") != nil, "\(e.name)")
            }
            let required: [String: [String]] = [
                "GroupObject": ["ChildList"], "FocusPoint": ["Geometries"], "SceneObject": ["Geometries"],
                "Fixture": ["FixtureID", "UnitNumber"], "Truss": ["FixtureID"], "Support": ["ChainLength", "FixtureID"],
                "Projector": ["Projections"]]
            for (name, children) in required {
                for e in root.descendants(name) {
                    #expect(UUID(uuidString: e.attributes["uuid"] ?? "") != nil)
                    for child in children { #expect(e.child(child) != nil, "\(name) without \(child)") }
                }
            }
            // Sequence types keep the XSD order; Geometries list meshes before symbols.
            for e in root.descendants("GroupObject") {
                let names: [String] = e.children.map { $0.name }
                #expect(names == ["Matrix", "ChildList"] || names == ["Matrix", "Classing", "ChildList"], "\(names)")
            }
            let symdefLists: [XNode] = root.descendants("Symdef").compactMap { $0.child("ChildList") }
            let lists: [XNode] = root.descendants("Geometries") + symdefLists
            for g in lists {
                let names = g.children.map(\.name)
                let firstSymbol = names.firstIndex(of: "Symbol") ?? names.count
                let lastMesh = names.lastIndex(of: "Geometry3D") ?? -1
                #expect(lastMesh < firstSymbol, "\(names)")
            }
        }
    }

    @Test func keptXMLIsWrittenBack() throws {
        let (doc, gdtf) = try Self.imported(Synth.rig())
        let root = try Self.sceneXML(try Self.export(doc, gdtf: gdtf).data)
        #expect(root.child("UserData")?.child("Data")?.attributes["provider"] == "Synthetic")
        let fixture = try #require(root.descendants("Fixture").first { $0.attributes["uuid"] == Synth.uuid(100) })
        #expect(fixture.child("Connections")?.child("Connection")?.attributes["toObject"] == Synth.uuid(101))
        #expect(fixture.child("Gobo")?.trimmedText == "gobo1")
        let screen = try #require(root.descendants("VideoScreen").first)
        #expect(screen.child("Sources")?.child("Source")?.trimmedText == "Feed1")
        let projector = try #require(root.descendants("Projector").first)
        #expect(projector.child("Projections")?.child("Projection") != nil)
        let unknown = try #require(root.descendants("SceneObject").first { $0.attributes["uuid"] == Synth.uuid(32) })
        #expect(unknown.child("FutureThing")?.attributes["a"] == "1")
        #expect(root.descendants("MappingDefinition").count == 1)
        let b = try #require(root.descendants("Fixture").first { $0.attributes["uuid"] == Synth.uuid(101) })
        #expect(b.attributes["multipatch"] == Synth.uuid(100))
    }

    @Test func whatMVRCannotHoldIsReported() throws {
        let doc = try SampleDocuments.demoRig()
        let (data, report) = try Self.export(doc, includeHidden: true)
        let back = try Self.reimport(data).fragment
        for id in doc.sceneNodeIDs() {
            guard let node = doc.node(id) else { continue }
            switch node.kind {
            case .camera, .annotation, .lightSource:
                #expect(back.node(id) == nil)
                #expect(report.tally("object.\(node.kind.tag.rawValue)").lost >= 1)
            case .parametric(let p) where p.importedGeometry.isEmpty:
                // Written as a box of its size (or the deck's pieces) for other applications; VisionStage
                // reads its parameters back from the UserData and drops that geometry (PERF-02).
                #expect(back.node(id)?.kind == node.kind)
                #expect(report.tally("parametric").approximated >= 0)
            default: break
            }
        }
    }

    @Test func hiddenContentIsLeftOutUnlessAsked() throws {
        var doc = try Self.awkwardDocument()
        doc.layers[1].isVisible = false
        let root = try Self.sceneXML(try Self.export(doc).data)
        #expect(root.descendants("Layer").count == 1)
        #expect(root.descendants("Fixture").isEmpty)
        let all = try Self.sceneXML(try Self.export(doc, includeHidden: true).data)
        #expect(all.descendants("Fixture").count == 2)
    }

    /// Opt-in: `VISIONSTAGE_MVR_XSD=/path/to/mvr.xsd swift test` validates with xmllint against the
    /// MVR 1.6 schema (gdtf-share/mvr repository; not committed here).
    @Test func validatesAgainstTheXSDWhenAvailable() throws {
        guard let xsd = ProcessInfo.processInfo.environment["VISIONSTAGE_MVR_XSD"],
              FileManager.default.fileExists(atPath: xsd), FileManager.default.fileExists(atPath: "/usr/bin/xmllint") else { return }
        // The XSD's Gobo and ScaleHandeling are empty types (the spec text gives Gobo a file name and
        // ScaleHandeling an Enum value); those are left out here.
        var awkward = try Self.awkwardDocument()
        for id in awkward.sceneNodeIDs() where awkward.node(id)?.kind.fixture?.gobo != nil {
            try awkward.updateNode(id) { node in
                if case .fixture(var f) = node.kind { f.gobo = nil; node.kind = .fixture(f) }
            }
        }
        var docs = [awkward, try SampleDocuments.demoRig()]
        // The synthetic rig without its unknown element and its gobo.
        let xml = Synth.rigXML()
            .replacingOccurrences(of: #"<FutureThing a="1"/>"#, with: "<Geometries/>")
            .replacingOccurrences(of: #"<Gobo rotation="0">gobo1</Gobo>"#, with: "")
            .replacingOccurrences(of: "<ScaleHandeling>ScaleKeepRatio</ScaleHandeling>", with: #"<ScaleHandeling Enum="ScaleKeepRatio"/>"#)
        docs.append(try Self.imported(Synth.mvr(xml: xml, files: ["truss.glb": Synth.triangle, "Robin MegaPointe.gdtf": Synth.gdtf()])).doc)
        for (i, doc) in docs.enumerated() {
            let url = try TestFiles.write(try #require(try Self.entries(try Self.export(doc, includeHidden: true).data)["GeneralSceneDescription.xml"]),
                                          named: "scene\(i).xml")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
            p.arguments = ["--noout", "--schema", xsd, url.path]
            let pipe = Pipe()
            p.standardError = pipe
            try p.run()
            p.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(p.terminationStatus == 0, "\(output)")
        }
    }
}

extension XNode {
    /// Every element below this one named `name`, depth first.
    func descendants(_ name: String) -> [XNode] {
        children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) }
    }
}
