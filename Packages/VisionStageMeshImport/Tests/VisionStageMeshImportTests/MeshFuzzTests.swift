import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// FIX-B: opt-in mesh fuzzing (see FuzzSupport.swift). Mutates the cube fixtures in every format
/// and imports each case through the registry (loader, scene builder, finisher) with whichever
/// loaders this build has; glTF cases also go through the pure-Swift `MeshAsset(gltf:)`.
///
///     VISIONSTAGE_FUZZ_MESH=120 swift test --filter MeshFuzz
@Suite("Mesh fuzz")
struct MeshFuzzTests {
    static var enabled: Bool { ProcessInfo.processInfo.environment["VISIONSTAGE_FUZZ_MESH"].flatMap(Double.init).map { $0 > 0 } ?? false }

    /// Fixture, and whether it is text.
    static let seeds: [(String, Bool)] = [
        ("cubes.glb", false), ("cubes.gltf", true), ("cubes_cm_zup.dae", true), ("cubes_cm.usda", true),
        ("cubes_m_zup.usda", true), ("cubes.obj", true), ("cubes.ply", false), ("cubes_mm_zup.stl", false),
        ("cubes_cm.fbx", false), ("cubes_mm_zup.3ds", false), ("cubes_cm_zup.usdc", false),
    ]

    @Test(.enabled(if: enabled)) func fuzzMesh() async throws {
        let run = try #require(FuzzRun(variable: "VISIONSTAGE_FUZZ_MESH", name: "mesh"))
        let registry = Fixture.registry
        let files = try Self.seeds.map { ($0.0, $0.1, try Data(contentsOf: try Fixture.url($0.0))) }
        print("FUZZ mesh: GLTFKit2 \(MeshImportLoaders.hasGLTF), Assimp \(MeshImportLoaders.hasAssimp)")
        while run.timeLeft {
            let (name, isText, seed) = files.randomElement(using: &run.rng)!
            let ext = (name as NSString).pathExtension
            let data = ext == "glb" ? FuzzMutator.mutateGLB(seed, using: &run.rng)
                : isText ? FuzzMutator.mutateText(seed, using: &run.rng) : FuzzMutator.mutateBinary(seed, using: &run.rng)
            await run.run(data, ext: ext, label: "\(name) #\(run.cases)") { url in
                if ext == "glb" || ext == "gltf" {
                    _ = try? MeshAsset(gltf: data)
                }
                let result = try await registry.importFile(at: url, options: ImportOptions())
                for mesh in result.fragment.meshes.sortedByID where !mesh.positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) {
                    return "non-finite vertex"
                }
                for (_, t) in result.fragment.worldTransforms() where !(0..<4).allSatisfy({ c in (0..<4).allSatisfy { t.matrix[c][$0].isFinite } }) {
                    return "non-finite transform"
                }
                return nil
            }
        }
        print(run.summary())
        #expect(run.findings.isEmpty, "\(run.summary())")
    }
}
