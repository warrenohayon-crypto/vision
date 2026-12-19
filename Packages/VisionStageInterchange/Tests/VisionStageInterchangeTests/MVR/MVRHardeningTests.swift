import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// FIX-B: MVR files from the review's fuzzing (`build/review-01/fuzz/interchange-repros`) that
/// trapped, overflowed the stack or made the document unsaveable. Small repros are committed in
/// `Tests/Fixtures/MVRRepros`; big ones are generated here.
@Suite("MVR hardening (FIX-B)")
struct MVRHardeningTests {
    static let repros = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/MVRRepros", isDirectory: true)

    static func layerXML(_ content: String, aux: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?><GeneralSceneDescription verMajor="1" verMinor="6"><Scene><AUXData>\(aux)</AUXData><Layers>\
        <Layer uuid="\(Synth.uuid(1))" name="L"><ChildList>\(content)</ChildList></Layer></Layers></Scene></GeneralSceneDescription>
        """
    }

    /// Import, merge into an empty document, export, re-import: none of it may trap.
    @discardableResult
    static func roundTrip(_ data: Data) throws -> (doc: StageDocument, export: Data, reimported: ImportResult) {
        let (doc, gdtf) = try MVRExporterTests.imported(data)
        let exported = try MVRExporterTests.export(doc, gdtf: gdtf).data
        return (doc, exported, try MVRExporterTests.reimport(exported))
    }

    static func depth(of id: NodeID, in doc: StageDocument) -> Int { doc.ancestorIDs(of: id).count + 1 }

    // MARK: Nesting (m-deep-groups-*: SIGBUS at ~70 levels in readNode, at 1000 in the XML tree's release)

    @Test(arguments: [100, 1000])
    func deepGroupNestingIsCappedKeepingPositions(levels: Int) throws {
        var xml = ""
        for i in 0..<levels {
            xml += "<GroupObject uuid=\"\(Synth.uuid(1000 + i))\" name=\"g\(i)\">\(Synth.matrix(o: SIMD3(10, 0, 0)))<ChildList>"
        }
        xml += "<FocusPoint uuid=\"\(Synth.uuid(9999))\" name=\"leaf\">\(Synth.matrix(o: SIMD3(10, 0, 0)))</FocusPoint>"
        xml += String(repeating: "</ChildList></GroupObject>", count: levels)
        let data = Synth.mvr(xml: Self.layerXML(xml))

        let result = try MVRImporter().importData(data, fileName: "deep.mvr")
        let doc = result.fragment
        #expect(doc.nodeCount == levels + 1)
        let maxDepth = doc.sceneNodeIDs().map { Self.depth(of: $0, in: doc) }.max() ?? 0
        #expect(maxDepth <= MVRFragmentBuilder.maxNestingDepth)
        #expect((result.report.tallies["nesting"]?.approximated ?? 0) > 0)
        let leaf = NodeID(UUID(uuidString: Synth.uuid(9999))!)
        let world = try #require(doc.worldTransforms()[leaf])
        #expect(abs(world.translation.x - Double(levels + 1) * 0.01) < 1e-9)

        let (_, _, back) = try Self.roundTrip(data)
        #expect(back.fragment.nodeCount == levels + 1)
        let backWorld = try #require(back.fragment.worldTransforms()[leaf])
        #expect(abs(backWorld.translation.x - Double(levels + 1) * 0.01) < 1e-9)
    }

    /// A document built in the app can nest deeper than any import: the exporter flattens too.
    /// (60 levels: deeper documents hit recursion in the core's own queries first, which is
    /// outside this card.)
    @Test func exportFlattensADeepDocument() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer]
        var parent: NodeParent = .scene
        var last = NodeID()
        for i in 0..<60 {
            let node = StageNode(name: "g\(i)", kind: .group, transform: StageTransform(translation: SIMD3(0.01, 0, 0)), layerID: layer.id)
            try doc.insert(node, into: parent)
            parent = .node(node.id)
            last = node.id
        }
        let (data, report) = try MVRExporterTests.export(doc)
        #expect((report.tallies["nesting"]?.approximated ?? 0) > 0)
        let back = try MVRExporterTests.reimport(data).fragment
        #expect(back.nodeCount == 60)
        #expect(abs(try #require(back.worldTransforms()[last]).translation.x - 0.6) < 1e-9)
    }

    // MARK: Symdef chains (m-symdef-chain-20000: recursive cycle search overflowed; then the
    // core's validation and bounds took minutes on the 20,000-deep chain, so nesting is capped)

    @Test(.timeLimit(.minutes(1))) func longSymdefChainImportsAndExports() throws {
        let n = 20_000
        var aux = ""
        for i in 0..<n {
            let next = i + 1 < n ? "<Symbol uuid=\"\(Synth.uuid(500_000 + i))\" symdef=\"\(Synth.uuid(100_000 + i + 1))\"/>" : ""
            aux += "<Symdef uuid=\"\(Synth.uuid(100_000 + i))\" name=\"s\(i)\"><ChildList>\(next)</ChildList></Symdef>"
        }
        // And a cycle at the end, which must still be found and dropped.
        aux += "<Symdef uuid=\"\(Synth.uuid(300_000))\" name=\"c0\"><ChildList><Symbol uuid=\"\(Synth.uuid(300_002))\" symdef=\"\(Synth.uuid(300_001))\"/></ChildList></Symdef>"
        aux += "<Symdef uuid=\"\(Synth.uuid(300_001))\" name=\"c1\"><ChildList><Symbol uuid=\"\(Synth.uuid(300_003))\" symdef=\"\(Synth.uuid(300_000))\"/></ChildList></Symdef>"
        let scene = "<SceneObject uuid=\"\(Synth.uuid(7))\" name=\"o\"><Geometries><Symbol uuid=\"\(Synth.uuid(8))\" symdef=\"\(Synth.uuid(100_000))\"/></Geometries></SceneObject>"
        let data = Synth.mvr(xml: Self.layerXML(scene, aux: aux))
        let result = try MVRImporter().importData(data, fileName: "chain.mvr")
        #expect(result.fragment.symbols.count == n + 2)
        #expect(result.report.tallies["symbol"]?.lost == 1)
        #expect((result.report.tallies["symbol.nesting"]?.lost ?? 0) == (n - 1) / MVRFragmentBuilder.maxNestingDepth)
        try Self.roundTrip(data)
    }

    @Test func iterativeCycleSearchFindsTheSameEdges() {
        let ids = (0..<6).map { _ in SymbolID() }.sorted()
        let edges: [SymbolID: [SymbolID]] = [ids[0]: [ids[1], ids[2]], ids[1]: [ids[2], ids[0]], ids[2]: [ids[3]], ids[3]: [ids[1], ids[3]],
                                             ids[4]: [ids[5]], ids[5]: [ids[4]]]
        let closing = MVRFragmentBuilder.edgesClosingCycles(edges)
        typealias E = MVRFragmentBuilder.Edge
        #expect(closing == [E(from: ids[1], to: ids[0]), E(from: ids[3], to: ids[1]), E(from: ids[3], to: ids[3]), E(from: ids[5], to: ids[4])])
    }

    // MARK: Absurd numbers (x-glb-size-*: Int(Double) trapped on a mesh 6e38 m across)

    @Test(arguments: ["x-glb-size-0.mvr", "x-glb-size-1.mvr", "x-glb-size-2.mvr"])
    func absurdMeshIsRefusedNotTrapped(file: String) throws {
        let data = try Data(contentsOf: Self.repros.appendingPathComponent(file))
        let result = try MVRImporter().importData(data, fileName: file)
        #expect(result.fragment.meshes.isEmpty)
        #expect((result.report.tallies["mesh"]?.lost ?? 0) > 0)
        try Self.roundTrip(data)
    }

    @Test func absurdMatricesAreIgnored() throws {
        let huge = "<Matrix>{1,0,0}{0,1,0}{0,0,1}{1e300,0,0}</Matrix>"
        let scale = "<Matrix>{1e200,0,0}{0,1e200,0}{0,0,1e200}{0,0,0}</Matrix>"
        let xml = "<GroupObject uuid=\"\(Synth.uuid(10))\" name=\"a\">\(scale)<ChildList>"
            + "<GroupObject uuid=\"\(Synth.uuid(11))\" name=\"b\">\(scale)<ChildList>"
            + "<FocusPoint uuid=\"\(Synth.uuid(12))\" name=\"c\">\(huge)</FocusPoint></ChildList></GroupObject></ChildList></GroupObject>"
        let (doc, _, _) = try Self.roundTrip(Synth.mvr(xml: Self.layerXML(xml)))
        for t in doc.worldTransforms().values { #expect(MVRMatrix.isWritable(t)) }
    }

    @Test func addressZeroIsUnpatched() throws {
        let data = try Data(contentsOf: Self.repros.appendingPathComponent("m-address-0.mvr"))
        try Self.roundTrip(data)
    }

    // MARK: Export of values a document should never hold (MVRNumber precondition, DMX overflow)

    @Test func nonFiniteValuesAndAbsurdPatchesAreReportedOnExport() throws {
        var (doc, gdtf) = try MVRExporterTests.imported(Synth.rig())
        let fixtureA = MVRExporterTests.id(100), fixtureB = MVRExporterTests.id(101)
        try doc.updateNode(fixtureA) { n in
            n.transform = StageTransform(translation: SIMD3(.nan, 0, .infinity))
            if case .fixture(var f) = n.kind {
                f.color = CIEColor(x: .nan, y: 0.3, luminance: 100)
                f.patch = DMXPatch(addresses: [DMXAddress(universe: Int.max, address: 1), DMXAddress(dmxBreak: 1, universe: 18_014_398_509_481_985, address: 1)])
                n.kind = .fixture(f)
            }
        }
        try doc.updateNode(fixtureB) { n in
            if case .fixture(var f) = n.kind {
                f.patch = DMXPatch(addresses: [DMXAddress(universe: Int.min, address: Int.max)])
                n.kind = .fixture(f)
            }
        }
        doc.layers[0].elevation = .infinity
        let (data, report) = try MVRExporterTests.export(doc, gdtf: gdtf)
        let lost = report.tallies.filter { $0.value.lost > 0 }.keys
        #expect(lost.contains("matrix") && lost.contains("fixture.color") && lost.contains("patch") && lost.contains("layer"))
        let xml = String(decoding: try #require(try MVRExporterTests.entries(data)["GeneralSceneDescription.xml"]), as: UTF8.self)
        #expect(!xml.contains("nan") && !xml.contains("inf"))
        _ = try MVRExporterTests.reimport(data)
    }

    @Test func mvrNumberNeverTraps() {
        #expect(MVRNumber.decimal(.nan) == "0")
        #expect(MVRNumber.millimetres(.infinity) == "0")
        #expect(MVRMatrix.dmxAddress(String(Int.max), dmxBreak: 0) == .invalid)
        #expect(MVRMatrix.dmxAddress("\(DMXAddress.maximumUniverse + 1).1", dmxBreak: 0) == .invalid)
    }

    // MARK: GDTF specs that are not file names (#3: every save failed after such an import)

    /// Import → .vstage save → reopen → MVR export → re-import: the document saves, the GDTF
    /// comes back under its spec, and its bytes are identical all the way.
    @Test func gdtfInAFolderSurvivesSaveReopenAndExport() throws {
        let specs = ["fixtures/Robin MegaPointe.gdtf", "../up/Robin MegaPointe.gdtf"]
        for spec in specs {
            let gdtfBytes = Synth.gdtf()
            let xml = Synth.rigXML().replacingOccurrences(of: "<GDTFSpec>Robin MegaPointe.gdtf</GDTFSpec>", with: "<GDTFSpec>\(spec)</GDTFSpec>")
            #expect(xml.contains(spec))
            let data = Synth.mvr(xml: xml, files: ["truss.glb": Synth.triangle, spec: gdtfBytes])
            let (doc, gdtf) = try MVRExporterTests.imported(data)
            #expect(gdtf == [spec: gdtfBytes])

            let contents = try VStageWriter(appVersion: "test").fileContents(of: VStagePackage(document: doc, gdtfFiles: gdtf))
            #expect(contents.skippedResources.isEmpty)
            #expect(contents.files.keys.allSatisfy { !$0.contains("..") && $0.split(separator: "/").count <= 2 })
            let reopened = try VStageReader().read(contents)
            #expect(reopened.problems.filter { if case .validation = $0 { false } else { true } }.isEmpty, "\(reopened.problems)")
            #expect(reopened.package.gdtfFiles == [spec: gdtfBytes])

            let exported = try MVRExporterTests.export(reopened.document, gdtf: reopened.package.gdtfFiles).data
            let entries = try MVRExporterTests.entries(exported)
            #expect(entries[spec] == gdtfBytes)
            let scene = String(decoding: try #require(entries["GeneralSceneDescription.xml"]), as: UTF8.self)
            #expect(scene.contains("<GDTFSpec>\(spec)</GDTFSpec>"))
            let back = try MVRExporterTests.reimport(exported)
            #expect(back.gdtfFiles == [spec: gdtfBytes])
            #expect(back.fragment.fixtureTypes.sortedByID == doc.fixtureTypes.sortedByID)
        }
    }
}

extension MVRHardeningTests {
    @Test func symbolNestingIsCappedWithSharedChildren() {
        // A → B → C → D and A → C: with a cap of 3, only the reference that makes a chain of 4 goes.
        let ids = (0..<4).map { _ in SymbolID() }.sorted()
        let (a, b, c, d) = (ids[0], ids[1], ids[2], ids[3])
        let edges: [SymbolID: [SymbolID]] = [a: [b, c], b: [c], c: [d]]
        typealias E = MVRFragmentBuilder.Edge
        #expect(MVRFragmentBuilder.edgesNestingTooDeep(edges, excluding: [], maxDepth: 3) == [E(from: a, to: b)])
        #expect(MVRFragmentBuilder.edgesNestingTooDeep(edges, excluding: [], maxDepth: 4).isEmpty)
        // A chain of 100 at cap 32 keeps every chain within 32.
        let chain = (0..<100).map { _ in SymbolID() }
        var e2: [SymbolID: [SymbolID]] = [:]
        for i in 0..<99 { e2[chain[i]] = [chain[i + 1]] }
        let dropped = MVRFragmentBuilder.edgesNestingTooDeep(e2, excluding: [], maxDepth: 32)
        var longest = 0, run = 1
        for i in 0..<99 { if dropped.contains(E(from: chain[i], to: chain[i + 1])) { run = 1 } else { run += 1; longest = max(longest, run) } }
        #expect(longest <= 32 && dropped.count == 3)
    }
}
