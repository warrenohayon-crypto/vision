import Foundation
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// Every fixture holds two 1 m cubes on the floor, 3 × 1 × 1 m in all (see scripts/make-fixtures.py),
/// in a different format, unit and up-axis. Imported correctly they land here (metres, Z up).
let expectedMin = SIMD3<Double>(-0.5, -0.5, 0)
let expectedMax = SIMD3<Double>(2.5, 0.5, 1)

enum Fixture {
    static func url(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"), "missing fixture \(name)")
    }

    static var registry: FormatRegistry {
        var r = FormatRegistry()
        MeshImportLoaders.register(in: &r)
        return r
    }

    static func importFile(_ name: String, options: ImportOptions = ImportOptions()) async throws -> ImportResult {
        try await registry.importFile(at: try url(name), options: options)
    }
}

/// Scene nodes in pre-order.
func allNodes(_ doc: StageDocument) -> [StageNode] {
    var out: [StageNode] = []
    func walk(_ id: NodeID) {
        guard let n = doc.node(id) else { return }
        out.append(n)
        n.childIDs.forEach(walk)
    }
    doc.sceneRootIDs.forEach(walk)
    return out
}

func expectBounds(_ bounds: ModelBounds?, min: SIMD3<Double> = expectedMin, max: SIMD3<Double> = expectedMax,
                  tolerance: Double = 1e-4, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let bounds else { Issue.record("no bounds", sourceLocation: sourceLocation); return }
    #expect(simd_length(bounds.min - min) <= tolerance, "min \(bounds.min) != \(min)", sourceLocation: sourceLocation)
    #expect(simd_length(bounds.max - max) <= tolerance, "max \(bounds.max) != \(max)", sourceLocation: sourceLocation)
}

/// Fixture, expected unit, up-axis, and whether the file states them (else assumed).
struct SpaceCase: Sendable, CustomTestStringConvertible {
    var file: String
    var unit: String
    var up: UpAxis
    var stated: Bool
    var options = ImportOptions()
    var testDescription: String { file }
}

var modelIOCases: [SpaceCase] {
    [
        SpaceCase(file: "cubes.obj", unit: "m", up: .y, stated: false),
        SpaceCase(file: "cubes_mm_zup.stl", unit: "mm", up: .z, stated: false),
        SpaceCase(file: "cubes.ply", unit: "m", up: .y, stated: false),
        // R-03: a centimetre USD came in 100× too large through Model I/O.
        SpaceCase(file: "cubes_cm.usda", unit: "cm", up: .y, stated: true),
        SpaceCase(file: "cubes_m_zup.usda", unit: "m", up: .z, stated: true),
        SpaceCase(file: "cubes_cm.usdz", unit: "cm", up: .y, stated: true),
        SpaceCase(file: "cubes_cm_zup.usdc", unit: "cm", up: .z, stated: true),
        SpaceCase(file: "cubes_crate_cm_zup.usdz", unit: "cm", up: .z, stated: true),
    ]
}

var gltfCases: [SpaceCase] {
    MeshImportLoaders.hasGLTF ? [SpaceCase(file: "cubes.gltf", unit: "m", up: .y, stated: true),
                                 SpaceCase(file: "cubes.glb", unit: "m", up: .y, stated: true)] : []
}

var assimpCases: [SpaceCase] {
    MeshImportLoaders.hasAssimp ? [
        SpaceCase(file: "cubes_cm.fbx", unit: "cm", up: .y, stated: true),
        SpaceCase(file: "cubes_m_zup.fbx", unit: "m", up: .z, stated: true),
        SpaceCase(file: "cubes_cm_zup.dae", unit: "cm", up: .z, stated: true),
        SpaceCase(file: "cubes_mm_zup.3ds", unit: "mm", up: .z, stated: false),
    ] : []
}

@Suite("Generic 3D import: size, orientation and units per format")
struct SizeAndOrientationTests {
    @Test(arguments: modelIOCases + gltfCases + assimpCases)
    func importsAtTheRightSizeAndOrientation(_ c: SpaceCase) async throws {
        let result = try await Fixture.importFile(c.file, options: c.options)
        expectBounds(result.report.bounds)
        let space = try #require(result.report.sourceSpace)
        #expect(space.space.unit.name == c.unit)
        #expect(space.space.upAxis == c.up)
        let origin: DecisionOrigin = c.stated ? .file : .assumed
        #expect(space.unitOrigin == origin)
        #expect(space.upAxisOrigin == origin)
        // Layerless nodes are expected: the merge puts them on a layer named after the file.
        #expect(result.fragment.validate().filter { if case .missingLayer = $0 { false } else { true } }.isEmpty)
        #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
    }

    @Test func zUpOBJNeedsTheOverride() async throws {
        // Unstated axis: assumed Y up, so the Z-up OBJ is turned (model = (x, −y, −z) of the original) …
        let assumed = try await Fixture.importFile("cubes_zup.obj")
        expectBounds(assumed.report.bounds, min: SIMD3(-0.5, -1, -0.5), max: SIMD3(2.5, 0, 0.5))
        // … and the override fixes it.
        let fixed = try await Fixture.importFile("cubes_zup.obj", options: ImportOptions(upAxisOverride: .z))
        expectBounds(fixed.report.bounds)
        #expect(fixed.report.sourceSpace?.upAxisOrigin == .override)
    }

    @Test func unitOverrideBeatsTheFile() async throws {
        let result = try await Fixture.importFile("cubes_cm.usda", options: ImportOptions(unitOverride: .metre))
        expectBounds(result.report.bounds, min: expectedMin * 100, max: expectedMax * 100, tolerance: 1e-2)
        #expect(result.report.sourceSpace?.unitOrigin == .override)
    }

    @Test func additionalScale() async throws {
        let result = try await Fixture.importFile("cubes.obj", options: ImportOptions(additionalScale: 2))
        expectBounds(result.report.bounds, min: expectedMin * 2, max: expectedMax * 2)
    }
}

@Suite("Generic 3D import: hierarchy, materials and re-import")
struct HierarchyTests {
    func names(_ doc: StageDocument) -> [String] { allNodes(doc).map(\.name) }

    @Test func usdHierarchyBecomesGroups() async throws {
        let result = try await Fixture.importFile("cubes_cm.usda")
        let doc = result.fragment
        #expect(doc.sceneRootIDs.count == 1)
        let root = try #require(doc.node(doc.sceneRootIDs[0]))
        #expect(root.name == "cubes_cm")
        #expect(root.kind.tag == NodeKind.Tag.group)
        #expect(names(doc) == ["cubes_cm", "Root", "BoxA", "BoxA_mesh", "BoxB", "BoxB_mesh"])
        let boxA = try #require(allNodes(doc).first { $0.name == "BoxA" })
        #expect(boxA.kind.tag == NodeKind.Tag.group)
        // 50 cm up in USD's Y becomes 0.5 m up in model Z.
        #expect(simd_length(boxA.transform.translation - SIMD3(0, 0, 0.5)) < 1e-9)
        let mesh = try #require(allNodes(doc).first { $0.name == "BoxA_mesh" })
        #expect(mesh.kind.geometryItems.count == 1)
        #expect(doc.meshes.count == 2)
    }

    @Test func usdDisplayColourBecomesTheBaseColour() async throws {
        let doc = try await Fixture.importFile("cubes_cm.usda").fragment
        let colours = doc.materials.sortedByID.map { SIMD3($0.baseColor.red, $0.baseColor.green, $0.baseColor.blue) }
        #expect(colours.contains { simd_length($0 - SIMD3(0.9, 0.1, 0.1)) < 1e-3 })
        #expect(colours.contains { simd_length($0 - SIMD3(0.1, 0.2, 0.9)) < 1e-3 })
    }

    @Test func objMaterialsComeFromTheMTL() async throws {
        let result = try await Fixture.importFile("cubes.obj")
        let doc = result.fragment
        let materials = doc.materials.sortedByID.sorted { $0.name < $1.name }
        #expect(materials.map(\.name) == ["BoxA_mat", "BoxB_mat"])
        #expect(abs(materials[0].baseColor.red - 0.9) < 1e-6)
        #expect(abs(materials[1].baseColor.blue - 0.9) < 1e-6)
        // Model I/O merges the OBJ's objects into one mesh with one part per material.
        let mesh = try #require(doc.meshes.sortedByID.first)
        #expect(mesh.parts.count == 2)
        let ref = try #require(allNodes(doc).compactMap { $0.kind.geometryItems.first }.first)
        guard case .mesh(let r) = ref.source else { Issue.record("not a mesh"); return }
        #expect(Set(r.materials.compactMap { $0 }) == Set(materials.map(\.id)))
    }

    @Test func plyVertexColoursAreAveraged() async throws {
        let result = try await Fixture.importFile("cubes.ply")
        #expect(result.report.tally("vertex colours").approximated == 1)
        #expect(result.fragment.materials.count == 1)
    }

    @Test(.enabled(if: MeshImportLoaders.hasGLTF)) func gltfSharedMeshIsStoredOnce() async throws {
        let result = try await Fixture.importFile("cubes.glb")
        let doc = result.fragment
        #expect(names(doc) == ["cubes", "Cubes", "BoxA", "BoxB"])
        #expect(doc.meshes.count == 1)
        let material = try #require(doc.materials.sortedByID.first)
        #expect(material.name == "red")
        #expect(abs(material.roughness - 0.6) < 1e-6)
        let mesh = try #require(doc.meshes.sortedByID.first)
        #expect(mesh.normals.count == mesh.positions.count)
        #expect(mesh.triangleCount == 12)
    }

    @Test(.enabled(if: MeshImportLoaders.hasAssimp)) func fbxKeepsItsNodes() async throws {
        let doc = try await Fixture.importFile("cubes_cm.fbx").fragment
        #expect(names(doc).contains("BoxA"))
        #expect(names(doc).contains("BoxB"))
        #expect(doc.meshes.count == 2)
    }

    @Test(arguments: ["cubes_cm.usda", "cubes_crate_cm_zup.usdz", "cubes.obj", "cubes_mm_zup.stl", "cubes.ply"]
          + (MeshImportLoaders.hasGLTF ? ["cubes.glb"] : [])
          + (MeshImportLoaders.hasAssimp ? ["cubes_cm.fbx", "cubes_m_zup.fbx", "cubes_cm_zup.dae", "cubes_mm_zup.3ds"] : []))
    func reimportIsIdempotent(_ file: String) async throws {
        let first = try await Fixture.importFile(file)
        let second = try await Fixture.importFile(file)
        #expect(first.fragment == second.fragment)
        var doc = StageDocument()
        _ = try ImportMergeCommand(first).apply(to: &doc)
        let plan = try ImportMergeCommand(second).plan(for: doc)
        #expect(plan.isNoOp)
        #expect(doc.sceneRootIDs.count == 1)
    }
}

@Suite("Generic 3D import: bytes in, meshes out (for MVR)")
struct DataLoaderTests {
    @Test(arguments: ["cubes.ply", "cubes_cm.usdz"] + (MeshImportLoaders.hasGLTF ? ["cubes.glb"] : [])
          + (MeshImportLoaders.hasAssimp ? ["cubes_mm_zup.3ds"] : []))
    func loadsFromMemory(_ file: String) throws {
        let data = try Data(contentsOf: try Fixture.url(file))
        let loaders = MeshImportLoaders.loaderSet
        let scene = try loaders.loadScene(data: data, fileName: "embedded/" + file)
        #expect(scene.meshes.count >= 1)
        #expect(scene.dataIssues.isEmpty)
        // As MVR would: flatten into geometry items with the asset's own space.
        let space = ImportOptions().resolveSourceSpace(fileUnit: scene.fileUnit, fileUpAxis: scene.fileUpAxis, fallback: scene.fallbackSpace)
        var doc = StageDocument()
        let items = MeshSceneBuilder.geometryItems(of: scene, into: &doc, conversion: space.conversion, idKey: ["test", file])
        #expect(!items.isEmpty)
        try doc.add(StageNode(name: "Geometry3D", kind: .geometry(FreeGeometry(items: items))))
        expectBounds(DocumentBounds.sceneBounds(of: doc))
        // Loading the same file again reuses the mesh IDs.
        let again = MeshSceneBuilder.geometryItems(of: scene, into: &doc, conversion: space.conversion, idKey: ["test", file])
        #expect(again == items)
    }

    @Test(.enabled(if: MeshImportLoaders.hasGLTF)) func glbInMVRSpace() throws {
        let data = try Data(contentsOf: try Fixture.url("cubes.glb"))
        let scene = try MeshImportLoaders.loaderSet.loadScene(data: data, fileName: "truss.glb")
        var doc = StageDocument()
        let items = MeshSceneBuilder.geometryItems(of: scene, into: &doc, conversion: CoordinateConversion(from: .gltf), idKey: ["mvr", "truss.glb"])
        #expect(items.count == 2)
        #expect(doc.meshes.count == 1)
    }

    @Test func objFromMemoryReportsTheMissingMTL() throws {
        let data = try Data(contentsOf: try Fixture.url("cubes.obj"))
        let scene = try MeshImportLoaders.loaderSet.loadScene(data: data, fileName: "cubes.obj")
        #expect(scene.report.tally("material file").lost == 1)
    }

    @Test func garbageIsMalformed() throws {
        let loaders = MeshImportLoaders.loaderSet
        #expect(throws: InterchangeError.self) { try loaders.loadScene(data: Data("not a mesh".utf8), fileName: "x.ply") }
        if MeshImportLoaders.hasGLTF {
            #expect(throws: InterchangeError.self) { try loaders.loadScene(data: Data("glTF garbage".utf8), fileName: "x.glb") }
        }
        if MeshImportLoaders.hasAssimp {
            #expect(throws: InterchangeError.self) { try loaders.loadScene(data: Data("Kaydara FBX Binary  \0garbage".utf8), fileName: "x.fbx") }
        }
    }
}
