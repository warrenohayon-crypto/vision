import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// I-07: generic 3D export with the renderer's product geometry, re-imported through the I-06
/// loaders (and RealityKit for USDZ) to check size, placement and orientation.
@Suite struct MeshExportTests {
    static let formats: [InterchangeFormat] = [.glb, .gltf, .usdz, .obj, .stl]

    /// An off-centre, asymmetric object: a 1 × 2 × 3 m box (X × Y × Z) whose corner sits at
    /// (4, −6, 0.5), inside a group rotated 0° on a layer raised 0.25 m. A mirror, an axis swap
    /// or a unit error moves or reshapes these bounds.
    static func probeDocument() throws -> (StageDocument, ModelBounds) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Raised", elevation: 0.25)
        doc.layers.append(layer)
        let mesh = SampleDocuments.boxMesh(name: "Probe", size: SIMD3(1, 2, 3))
        _ = doc.meshes.upsert(mesh)
        let material = StageMaterial(name: "Red", baseColor: StageColor(red: 0.8, green: 0.1, blue: 0.1), metallic: 0.2, roughness: 0.4)
        _ = doc.materials.upsert(material)
        let group = StageNode(name: "Group", kind: .group, transform: StageTransform(translation: SIMD3(4.5, -5, 0)), layerID: layer.id)
        try doc.insert(group)
        let box = StageNode(name: "Probe box", kind: .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: mesh.id, materials: [material.id]))])),
                            transform: StageTransform(translation: SIMD3(0, 0, 0.25)), layerID: layer.id)
        try doc.insert(box, into: .node(group.id))
        // boxMesh: centred on X/Y, base at z = 0 → world x 4…5, y −6…−4, z 0.5…3.5.
        return (doc, ModelBounds(min: SIMD3(4, -6, 0.5), max: SIMD3(5, -4, 3.5)))
    }

    func export(_ doc: StageDocument, _ format: InterchangeFormat, options: ExportOptions = ExportOptions(),
                scope: ExportScope = .document) throws -> (URL, ExportReport) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vs-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "probe.\(format.preferredExtension!)"
        let result = try MeshExporters.exporter().exportFiles(doc, scope: scope, fileName: name, format: format, options: options)
        for file in result.files { try file.data.write(to: dir.appendingPathComponent(file.name)) }
        return (dir.appendingPathComponent(name), result.report)
    }

    // MARK: Round trips through the I-06 loaders

    @Test(arguments: [InterchangeFormat.obj, .stl, .usdz])
    func roundTripKeepsSizePlacementAndOrientation(format: InterchangeFormat) async throws {
        let (doc, expected) = try Self.probeDocument()
        let (url, report) = try export(doc, format)
        #expect(report.bounds == expected)
        let imported = try await Fixture.registry.importFile(at: url)
        expectBounds(imported.report.bounds, min: expected.min, max: expected.max)
        #expect(signedVolume(imported.fragment) > 5.99 && signedVolume(imported.fragment) < 6.01, "inside-out or mis-scaled")
    }

    static let sampleNames = ["festival", "demo-rig", "probe", "edge-cases"]

    static func sample(_ name: String) throws -> StageDocument {
        switch name {
        case "festival": try SampleDocuments.festivalDemo()
        case "demo-rig": try SampleDocuments.demoRig()
        case "edge-cases": try edgeCaseDocument()
        default: try probeDocument().0
        }
    }

    /// Every sample document, re-imported: the bounds match what the export reported.
    @Test(arguments: sampleNames, [InterchangeFormat.obj, .stl, .usdz])
    func sampleDocumentsRoundTrip(name: String, format: InterchangeFormat) async throws {
        let (url, report) = try export(try Self.sample(name), format)
        let expected = try #require(report.bounds)
        let imported = try await Fixture.registry.importFile(at: url)
        // Float32 files: allow 0.1 mm at festival scale.
        expectBounds(imported.report.bounds, min: expected.min, max: expected.max, tolerance: 1e-4 * max(1, simd_length(expected.max - expected.min)))
    }

    /// RealityKit's own USD loader on the bigger samples (shear, mirror, symbols, products).
    @MainActor @Test(arguments: ["festival", "edge-cases"])
    func sampleUSDZLoadsInRealityKitWithTheReportedBounds(name: String) async throws {
        let (url, report) = try export(try Self.sample(name), .usdz)
        let expected = try #require(report.bounds)
        let b = try await Entity(contentsOf: url).visualBounds(relativeTo: nil)
        let min = SIMD3<Float>(Float(expected.min.x), Float(expected.min.z), Float(-expected.max.y))
        let max = SIMD3<Float>(Float(expected.max.x), Float(expected.max.z), Float(-expected.min.y))
        let tolerance = 1e-3 * Swift.max(1, simd_length(max - min))
        #expect(simd_length(b.min - min) < tolerance, "min \(b.min) != \(min)")
        #expect(simd_length(b.max - max) < tolerance, "max \(b.max) != \(max)")
    }

    @Test func glbRoundTripThroughTheGLTFReader() throws {
        let (doc, expected) = try Self.probeDocument()
        let (url, _) = try export(doc, .glb)
        let asset = try MeshAsset(gltf: try Data(contentsOf: url))
        // MeshAsset bakes node transforms; glTF is metres, Y up.
        let toModel = CoordinateConversion(from: .gltf)
        var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
        var volume = 0.0
        for p in asset.primitives {
            let pts = p.positions.map(toModel.point)
            for q in pts { lo = simd_min(lo, q); hi = simd_max(hi, q) }
            var i = 0
            while i + 2 < p.indices.count {
                volume += simd_dot(pts[Int(p.indices[i])], simd_cross(pts[Int(p.indices[i + 1])], pts[Int(p.indices[i + 2])])) / 6
                i += 3
            }
        }
        expectBounds(ModelBounds(min: lo, max: hi), min: expected.min, max: expected.max)
        #expect(abs(volume - 6) < 1e-3)
        #expect(asset.materials.first?.name == "Red")
    }

    @Test(.enabled(if: MeshImportLoaders.hasGLTF))
    func glbRoundTripThroughGLTFKit2() async throws {
        let (doc, expected) = try Self.probeDocument()
        let (url, _) = try export(doc, .glb)
        let imported = try await Fixture.registry.importFile(at: url)
        expectBounds(imported.report.bounds, min: expected.min, max: expected.max)
    }

    @Test func objAndSTLHonourTheChosenUnitAndAxis() async throws {
        let (doc, expected) = try Self.probeDocument()
        for (format, space) in [(InterchangeFormat.obj, SourceSpace(unit: .millimetre, upAxis: .z)),
                                (.stl, SourceSpace(unit: .metre, upAxis: .y))] {
            let (url, report) = try export(doc, format, options: ExportOptions(targetSpace: space))
            #expect(report.sourceSpace?.space == space)
            let options = ImportOptions(unitOverride: space.unit, upAxisOverride: space.upAxis)
            let imported = try await Fixture.registry.importFile(at: url, options: options)
            expectBounds(imported.report.bounds, min: expected.min, max: expected.max)
        }
    }

    // MARK: USDZ

    @Test func usdzIsAnAlignedPackageWithStageMetadata() throws {
        let (doc, _) = try Self.probeDocument()
        let (url, _) = try export(doc, .usdz)
        let data = try Data(contentsOf: url)
        // First local header: name length at 26, extra length at 28, data after both.
        let nameLength = Int(data[26]) | Int(data[27]) << 8, extraLength = Int(data[28]) | Int(data[29]) << 8
        #expect((30 + nameLength + extraLength) % 64 == 0)
        #expect(data[8] == 0 && data[9] == 0, "stored, not deflated")
        let archive = try ZipArchive(data: data)
        #expect(archive.entries.map(\.name) == ["scene.usda"])
        let text = String(decoding: try archive.read(named: "scene.usda"), as: UTF8.self)
        #expect(text.contains("metersPerUnit = 1\n"))
        #expect(text.contains("upAxis = \"Y\""))
        #expect(text.contains("defaultPrim = \"probe\""))
        #expect(text.contains("UsdPreviewSurface"))
    }

    /// RealityKit reads USD with its own loader and applies `metersPerUnit` and `upAxis`: the
    /// nearest independent check of what AR Quick Look will show.
    @MainActor @Test func usdzLoadsInRealityKitAtTheRightSize() async throws {
        let (doc, expected) = try Self.probeDocument()
        let (url, _) = try export(doc, .usdz)
        let entity = try await Entity(contentsOf: url)
        let b = entity.visualBounds(relativeTo: nil)
        // RealityKit is Y up: model (x, y, z) → (x, z, −y).
        let min = SIMD3<Float>(Float(expected.min.x), Float(expected.min.z), Float(-expected.max.y))
        let max = SIMD3<Float>(Float(expected.max.x), Float(expected.max.z), Float(-expected.min.y))
        #expect(simd_length(b.min - min) < 1e-3, "min \(b.min) != \(min)")
        #expect(simd_length(b.max - max) < 1e-3, "max \(b.max) != \(max)")
    }

    // MARK: Product geometry and scope

    @Test func festivalDemoUsesTheRendererProductModels() throws {
        let doc = try SampleDocuments.festivalDemo()
        let result = try MeshExporters.exporter().exportFiles(doc, fileName: "festival.glb", format: .glb)
        let report = result.report
        #expect(report.count(.approximated) == 0, "\(report.messages.filter { $0.outcome == .approximated }.prefix(3))")
        #expect(report.tally("object.parametric").converted > 0)
        #expect(report.tally("object.fixture").converted > 0)
        #expect(report.tally("beam").lost > 0)
        let asset = try MeshAsset(gltf: result.files[0].data)
        #expect(asset.triangleCount > 10_000)

        // Without catalog products only the document's own meshes are left.
        var options = ExportOptions()
        options.formatSettings[MeshExportSettings.includeCatalogProducts] = "false"
        let bare = try MeshExporters.exporter().exportFiles(doc, fileName: "festival.glb", format: .glb, options: options)
        #expect(bare.report.tally("object.fixture").converted == 0)
        #expect(bare.files[0].data.count < result.files[0].data.count)
    }

    @Test func identicalProductsShareOneMesh() throws {
        let doc = try SampleDocuments.festivalDemo()
        let report = try MeshExporters.exporter().exportFiles(doc, fileName: "f.glb", format: .glb).report
        var r = report
        let scene = try ExportSceneBuilder(document: doc, products: RenderedProductGeometry()).build(report: &r)
        let placed = scene.nodes.filter { $0.mesh != nil }.count
        #expect(scene.meshes.count < placed, "\(scene.meshes.count) meshes for \(placed) placements")
    }

    @Test func exportersAreRegisteredWithTheLoaders() {
        let ids = Fixture.registry.exportableFormats.map(\.id)
        for f in Self.formats { #expect(ids.contains(f.id)) }
    }

    @Test func exportIsDeterministic() throws {
        let doc = try SampleDocuments.festivalDemo()
        for format in Self.formats {
            let a = try MeshExporters.exporter().exportFiles(doc, fileName: "f.\(format.preferredExtension!)", format: format)
            let b = try MeshExporters.exporter().exportFiles(doc, fileName: "f.\(format.preferredExtension!)", format: format)
            #expect(a.files.map(\.data) == b.files.map(\.data), "\(format.id)")
        }
    }

    // MARK: Samples for the validators

    /// Things the validators should see: a sheared node (baked for glTF), a mirrored one, a symbol
    /// placed twice, a translucent material, an emissive one and a mesh without normals.
    static func edgeCaseDocument() throws -> StageDocument {
        var (doc, _) = try probeDocument()
        let cube = SampleDocuments.boxMesh(name: "Cube", size: SIMD3(1, 1, 1))
        var bare = cube
        bare.id = MeshID(); bare.name = "No normals"; bare.normals = []
        _ = doc.meshes.upsert(cube); _ = doc.meshes.upsert(bare)
        let glass = StageMaterial(name: "Glass", baseColor: StageColor(red: 0.6, green: 0.8, blue: 1, alpha: 0.3), roughness: 0.1)
        let led = StageMaterial(name: "LED", baseColor: .white, emissiveColor: StageColor(red: 0, green: 1, blue: 0.2))
        _ = doc.materials.upsert(glass); _ = doc.materials.upsert(led)
        func geometry(_ mesh: StageMesh, _ material: StageMaterial?) -> NodeKind {
            .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: mesh.id, materials: [material?.id]))]))
        }
        var shear = matrix_identity_double4x4
        shear.columns.1 = SIMD4(0.5, 1, 0, 0)
        shear.columns.3 = SIMD4(-3, 0, 0, 1)
        let sheared = StageNode(name: "Sheared glass", kind: geometry(cube, glass), transform: StageTransform(shear))
        try doc.insert(sheared)
        try doc.insert(StageNode(name: "Child of sheared", kind: geometry(cube, led), transform: StageTransform(translation: SIMD3(0, 0, 2))),
                       into: .node(sheared.id))
        try doc.insert(StageNode(name: "Mirrored", kind: geometry(bare, nil), transform: StageTransform(simd_double4x4(diagonal: SIMD4(-1, 1, 1, 1)))))
        let symbol = SymbolDefinition(name: "Two cubes")
        try doc.addSymbol(symbol)
        try doc.insert(StageNode(name: "In symbol", kind: geometry(cube, led)), into: .symbol(symbol.id))
        for x in [6.0, 8.0] {
            try doc.insert(StageNode(name: "Instance \(x)", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)),
                                     transform: StageTransform(translation: SIMD3(x, 0, 0))))
        }
        return doc
    }

    /// `VISIONSTAGE_EXPORT_SAMPLES=<dir> swift test --filter writeValidatorSamples` writes every
    /// format for the demo documents; `scripts/validate-exports.sh` runs the validators on them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISIONSTAGE_EXPORT_SAMPLES"] != nil))
    func writeValidatorSamples() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VISIONSTAGE_EXPORT_SAMPLES"]!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (probe, _) = try Self.probeDocument()
        let documents: [(String, StageDocument)] = [("festival", try SampleDocuments.festivalDemo()), ("demo-rig", try SampleDocuments.demoRig()),
                                                    ("probe", probe), ("edge-cases", try Self.edgeCaseDocument()), ("empty", StageDocument())]
        for (name, doc) in documents {
            for format in Self.formats {
                let result = try MeshExporters.exporter().exportFiles(doc, fileName: "\(name).\(format.preferredExtension!)", format: format)
                for file in result.files { try file.data.write(to: dir.appendingPathComponent(file.name)) }
            }
        }
    }
}

/// Signed volume of every mesh in a fragment, in world space (negative = inside out).
func signedVolume(_ doc: StageDocument) -> Double {
    let world = doc.worldTransforms()
    var volume = 0.0
    for node in allNodes(doc) {
        guard let t = world[node.id] else { continue }
        for item in node.kind.geometryItems {
            guard case .mesh(let ref) = item.source, let mesh = doc.meshes[ref.meshID] else { continue }
            let m = t * item.transform
            let pts = mesh.positions.map { m.apply(toPoint: SIMD3<Double>($0)) }
            for part in mesh.parts {
                var i = 0
                while i + 2 < part.indices.count {
                    volume += simd_dot(pts[Int(part.indices[i])], simd_cross(pts[Int(part.indices[i + 1])], pts[Int(part.indices[i + 2])])) / 6
                    i += 3
                }
            }
        }
    }
    return volume
}
