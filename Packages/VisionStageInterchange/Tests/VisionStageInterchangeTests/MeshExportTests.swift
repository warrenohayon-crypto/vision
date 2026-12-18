import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// I-07 exporters without the renderer: scene building, spaces, writers and the USDZ zip layout.
/// (Round trips through the real loaders and the renderer's product models are in
/// `VisionStageMeshImport`'s `MeshExportTests`.)
@Suite("Generic 3D export")
struct GenericMeshExportTests {
    /// A 1 m cube mesh (base on z = 0) placed by several nodes.
    struct Fixture {
        var doc = StageDocument()
        let cube = SampleDocuments.boxMesh(name: "Cube", size: SIMD3(1, 1, 1))

        init() { _ = doc.meshes.upsert(cube) }

        func geometry() -> NodeKind { .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: cube.id))])) }

        @discardableResult
        mutating func add(_ name: String, at t: StageTransform, under parent: NodeID? = nil, visible: Bool = true, kind: NodeKind? = nil) throws -> NodeID {
            var node = StageNode(name: name, kind: kind ?? geometry(), transform: t)
            node.isVisible = visible
            try doc.insert(node, into: parent.map { .node($0) } ?? .scene)
            return node.id
        }
    }

    func build(_ doc: StageDocument, scope: ExportScope = .document, includeHidden: Bool = false,
               products: (any ProceduralGeometrySource)? = nil) throws -> (ExportScene, ExportReport) {
        var report = ExportReport(formatID: "glb", sourceName: "t.glb")
        let scene = try ExportSceneBuilder(document: doc, scope: scope, includeHidden: includeHidden, products: products).build(report: &report)
        return (scene, report)
    }

    @Test func selectedChildKeepsItsWorldPlacement() throws {
        var f = Fixture()
        let parent = try f.add("Parent", at: StageTransform(translation: SIMD3(10, 0, 0)))
        let child = try f.add("Child", at: StageTransform(translation: SIMD3(0, 5, 0)), under: parent)
        let (scene, _) = try build(f.doc, scope: .nodes([child]))
        #expect(scene.roots.count == 1)
        #expect(scene.nodes[scene.roots[0]].sourceID == child)
        let b = try #require(scene.bounds)
        #expect(b.min == SIMD3(9.5, 4.5, 0) && b.max == SIMD3(10.5, 5.5, 1))
        // The whole document has both cubes, sharing one mesh.
        let (all, _) = try build(f.doc)
        #expect(all.meshes.count == 1 && all.nodes.filter { $0.mesh != nil }.count == 2)
    }

    @Test func hiddenNodesAreLeftOutUnlessAsked() throws {
        var f = Fixture()
        try f.add("Shown", at: .identity)
        try f.add("Hidden", at: StageTransform(translation: SIMD3(3, 0, 0)), visible: false)
        let (scene, report) = try build(f.doc)
        #expect(scene.placedTriangleCount == 12)
        #expect(report.notes.contains { $0.text.contains("hidden") })
        let (all, _) = try build(f.doc, includeHidden: true)
        #expect(all.placedTriangleCount == 24)
    }

    @Test func symbolsAreExpandedAndRecursionIsCut() throws {
        var f = Fixture()
        let symbol = SymbolDefinition(name: "Cube symbol")
        try f.doc.addSymbol(symbol)
        let content = StageNode(name: "Content", kind: f.geometry(), transform: StageTransform(translation: SIMD3(0, 0, 1)))
        try f.doc.insert(content, into: .symbol(symbol.id))
        // (The document refuses symbol cycles; the builder guards against them anyway.)
        try f.add("A", at: StageTransform(translation: SIMD3(2, 0, 0)), kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)))
        try f.add("B", at: StageTransform(translation: SIMD3(-2, 0, 0)), kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)))
        let (scene, report) = try build(f.doc)
        #expect(scene.placedTriangleCount == 24)
        #expect(scene.meshes.count == 1)
        let b = try #require(scene.bounds)
        #expect(b.min == SIMD3(-2.5, -0.5, 1) && b.max == SIMD3(2.5, 0.5, 2))
        #expect(report.tally("object.symbolInstance").converted == 2)
    }

    @Test func productsWithoutASourceAreBoxesAndReported() throws {
        var f = Fixture()
        try f.add("Deck", at: .identity, kind: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .double(2), "depth": .double(1), "height": .double(0.4)])))
        try f.add("Light", at: .identity, kind: .lightSource(LightSource()))
        let (scene, report) = try build(f.doc, products: BoxProductGeometry())
        let b = try #require(scene.bounds)
        #expect(simd_length(b.min - SIMD3(-1, -0.5, 0)) < 1e-6 && simd_length(b.max - SIMD3(1, 0.5, 0.4)) < 1e-6)
        #expect(report.tally("object.parametric").approximated == 1)
        #expect(report.tally("object.lightSource").lost == 1)
        let (none, noneReport) = try build(f.doc, products: nil)
        #expect(none.placedTriangleCount == 0)
        #expect(noneReport.tally("object.parametric").lost == 1)
    }

    @Test func conversionToGLTFSpaceAndBack() throws {
        var f = Fixture()
        try f.add("Off centre", at: StageTransform(translation: SIMD3(4, -6, 1)))
        let (scene, _) = try build(f.doc)
        let gltf = scene.converted(to: .gltf)
        let b = try #require(gltf.bounds)
        // Model (x, y, z) → glTF (x, z, −y).
        #expect(simd_length(b.min - SIMD3(3.5, 1, 5.5)) < 1e-9 && simd_length(b.max - SIMD3(4.5, 2, 6.5)) < 1e-9)
        let mm = scene.converted(to: SourceSpace(unit: .millimetre, upAxis: .z))
        #expect(mm.bounds?.max == SIMD3(4500, -5500, 2000))
        let back = gltf.converted(to: .model)
        #expect(simd_length(back.bounds!.min - scene.bounds!.min) < 1e-9)
    }

    @Test func shearedNodesAreBakedForGLTF() throws {
        var f = Fixture()
        var shear = matrix_identity_double4x4
        shear.columns.1 = SIMD4(0.5, 1, 0, 0)   // y leans towards x: not TRS
        let parent = try f.add("Sheared", at: StageTransform(shear))
        try f.add("Child", at: StageTransform(translation: SIMD3(0, 2, 0)), under: parent)
        let (scene, _) = try build(f.doc)
        #expect(ExportScene.decompose(shear) == nil)
        let baked = scene.bakingNonTRS()
        #expect(baked.nodes.allSatisfy { ExportScene.decompose($0.transform) != nil })
        #expect(simd_length(baked.bounds!.min - scene.bounds!.min) < 1e-6 && simd_length(baked.bounds!.max - scene.bounds!.max) < 1e-6)
        // The writer output reads back with the same bounds.
        let asset = try MeshAsset(gltf: GLTFSceneWriter.glb(scene.converted(to: .gltf)))
        var hi = SIMD3<Double>(repeating: -.infinity)
        for p in asset.primitives { for q in p.positions { hi = simd_max(hi, CoordinateConversion(from: .gltf).point(q)) } }
        #expect(simd_length(hi - scene.bounds!.max) < 1e-5)
    }

    @Test func mirroredPlacementsKeepOutwardFacesInFlatFormats() throws {
        var f = Fixture()
        try f.add("Mirrored", at: StageTransform(simd_double4x4(diagonal: SIMD4(-1, 1, 1, 1))))
        let (scene, _) = try build(f.doc)
        let stl = STLWriter.write(scene, header: "test")
        #expect(signedVolumeOfSTL(stl) > 0.999)
        #expect(!String(decoding: stl.prefix(5), as: UTF8.self).lowercased().hasPrefix("solid"))
        // glTF keeps the mirror as a negative scale.
        let trs = try #require(ExportScene.decompose(scene.nodes[scene.roots[0]].transform))
        #expect(trs.scale.x == -1)
    }

    @Test func objNumbersNormalsSeparatelyFromVertices() throws {
        var f = Fixture()
        var bare = f.cube
        bare.id = MeshID(); bare.normals = []
        _ = f.doc.meshes.upsert(bare)
        try f.add("No normals", at: .identity, kind: .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: bare.id))])))
        try f.add("With normals", at: StageTransform(translation: SIMD3(2, 0, 0)))
        let (scene, _) = try build(f.doc)
        let text = String(decoding: OBJWriter.write(scene, mtlFileName: nil, header: "t").obj, as: UTF8.self)
        let lines = text.split(separator: "\n")
        let vCount = lines.filter { $0.hasPrefix("v ") }.count, vnCount = lines.filter { $0.hasPrefix("vn ") }.count
        var maxV = 0, maxVN = 0
        for line in lines where line.hasPrefix("f ") {
            for corner in line.dropFirst(2).split(separator: " ") {
                let parts = corner.split(separator: "/", omittingEmptySubsequences: false)
                maxV = max(maxV, Int(parts[0])!)
                if parts.count == 3 { maxVN = max(maxVN, Int(parts[2])!) }
            }
        }
        #expect(vCount == 48 && vnCount == 24)
        #expect(maxV == vCount && maxVN == vnCount)
    }

    @Test func zipAlignmentIsOptIn() throws {
        var plain = ZipWriter()
        try plain.add("a.txt", Data("hello".utf8), method: .store)
        let plainData = try plain.finish()
        #expect(plainData[28] == 0 && plainData[29] == 0, "no extra field by default")

        var aligned = ZipWriter()
        try aligned.add("first.usda", Data("x".utf8), method: .deflate, alignment: 64)
        try aligned.add("b.bin", Data(repeating: 7, count: 100), method: .deflate, alignment: 64)
        let data = try aligned.finish()
        let archive = try ZipArchive(data: data)
        for entry in archive.entries {
            let o = entry.localHeaderOffset
            let dataOffset = o + 30 + (Int(data[o + 26]) | Int(data[o + 27]) << 8) + (Int(data[o + 28]) | Int(data[o + 29]) << 8)
            #expect(dataOffset % 64 == 0, "\(entry.name) at \(dataOffset)")
            #expect(entry.method == 0)
        }
        #expect(try archive.read(named: "b.bin") == Data(repeating: 7, count: 100))
    }

    @Test func emptySelectionStillWritesValidFiles() throws {
        let exporter = MeshExporter()
        for format in [InterchangeFormat.glb, .gltf, .usdz, .obj, .stl] {
            let result = try exporter.exportFiles(StageDocument(), fileName: "empty.\(format.preferredExtension!)", format: format)
            #expect(!result.files[0].data.isEmpty)
            #expect(result.report.notes.contains { $0.text.contains("Nothing to export") })
        }
        _ = try MeshAsset(gltf: MeshExporter().exportFiles(StageDocument(), fileName: "e.glb", format: .glb).files[0].data)
        // glTF forbids an empty `nodes` array (validator EMPTY_ENTITY).
        let gltf = String(decoding: try MeshExporter().exportFiles(StageDocument(), fileName: "e.gltf", format: .gltf).files[0].data, as: UTF8.self)
        #expect(gltf.contains("\"scenes\":[{\"name\":\"Scene\"}]"))
    }

    @Test func glTFIgnoresATargetSpaceAndOBJUsesIt() throws {
        var f = Fixture()
        try f.add("Cube", at: .identity)
        let mm = SourceSpace(unit: .millimetre, upAxis: .z)
        let glb = try MeshExporter().exportFiles(f.doc, fileName: "c.glb", format: .glb, options: ExportOptions(targetSpace: mm))
        #expect(glb.report.sourceSpace?.space == .gltf)
        #expect(glb.report.notes.contains { $0.text.contains("glTF is always metres") })
        let obj = try MeshExporter().exportFiles(f.doc, fileName: "c.obj", format: .obj, options: ExportOptions(targetSpace: mm))
        #expect(obj.files.map(\.name) == ["c.obj", "c.mtl"])
        let text = String(decoding: obj.files[0].data, as: UTF8.self)
        #expect(text.contains("mtllib c.mtl") && text.contains("v 500 500 1000"))
    }
}

/// Signed volume of a binary STL's triangles (positive = faces point outwards).
func signedVolumeOfSTL(_ data: Data) -> Double {
    let bytes = [UInt8](data)
    func float(_ o: Int) -> Double {
        Double(Float(bitPattern: UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24))
    }
    let count = Int(bytes[80]) | Int(bytes[81]) << 8 | Int(bytes[82]) << 16 | Int(bytes[83]) << 24
    var volume = 0.0
    for t in 0..<count {
        let o = 84 + t * 50 + 12
        let v = (0..<3).map { SIMD3(float(o + $0 * 12), float(o + $0 * 12 + 4), float(o + $0 * 12 + 8)) }
        volume += simd_dot(v[0], simd_cross(v[1], v[2])) / 6
    }
    return volume
}
