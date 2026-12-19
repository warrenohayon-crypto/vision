import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// FIX-B: opt-in MVR fuzzing (see FuzzSupport.swift). Mutates the scene XML, the GDTF inside, the
/// embedded GLB, or the raw archive of a few seed files, then imports, exports and re-imports
/// each case. Also mutates GLBs for the pure-Swift glTF reader (`MeshAsset(gltf:)`).
///
///     VISIONSTAGE_FUZZ_MVR=120 swift test --filter MVRFuzz
@Suite("MVR fuzz")
struct MVRFuzzTests {
    static var enabled: Bool { ProcessInfo.processInfo.environment["VISIONSTAGE_FUZZ_MVR"].flatMap(Double.init).map { $0 > 0 } ?? false }

    static func seeds() throws -> [(String, Data)] {
        var out: [(String, Data)] = [
            ("rig", Synth.rig()),
            ("awkward", try MVRExporterTests.export(try MVRExporterTests.awkwardDocument()).data),
        ]
        for name in ["m-address-0", "x-glb-size-0"] {
            out.append((name, try Data(contentsOf: MVRHardeningTests.repros.appendingPathComponent("\(name).mvr"))))
        }
        return out
    }

    /// Rebuilds the archive with one part mutated.
    static func mutate(_ mvr: Data, using rng: inout FuzzRandom) throws -> (Data, String) {
        var parts = try MVRExporterTests.entries(mvr)
        let roll = Int.random(in: 0..<20, using: &rng)
        var what: String
        if roll < 13, let xml = parts["GeneralSceneDescription.xml"] {
            parts["GeneralSceneDescription.xml"] = FuzzMutator.mutateText(xml, using: &rng)
            what = "scene"
        } else if roll < 16, let key = parts.keys.filter({ $0.hasSuffix(".gdtf") }).sorted().randomElement(using: &rng) {
            var inner = try MVRExporterTests.entries(parts[key]!)
            if let d = inner["description.xml"] { inner["description.xml"] = FuzzMutator.mutateText(d, using: &rng) }
            var z = ZipWriter()
            for (n, d) in inner.sorted(by: { $0.key < $1.key }) { try z.add(n, d) }
            parts[key] = try z.finish()
            what = "gdtf"
        } else if roll < 19, let key = parts.keys.filter({ $0.hasSuffix(".glb") }).sorted().randomElement(using: &rng) {
            parts[key] = FuzzMutator.mutateGLB(parts[key]!, using: &rng)
            what = "glb"
        } else {
            return (FuzzMutator.mutateBinary(mvr, using: &rng), "archive")
        }
        var z = ZipWriter()
        for (n, d) in parts.sorted(by: { $0.key < $1.key }) { try z.add(n, d) }
        return (try z.finish(), what)
    }

    static func nonFinite(_ fragment: StageDocument) -> String? {
        for mesh in fragment.meshes.sortedByID where !mesh.positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) {
            return "non-finite vertex in \(mesh.name)"
        }
        for (_, t) in fragment.worldTransforms() where !(0..<4).allSatisfy({ c in (0..<4).allSatisfy { t.matrix[c][$0].isFinite } }) {
            return "non-finite transform"
        }
        return nil
    }

    @Test(.enabled(if: enabled)) func fuzzMVR() async throws {
        let run = try #require(FuzzRun(variable: "VISIONSTAGE_FUZZ_MVR", name: "mvr"))
        let seeds = try Self.seeds()
        let glbs = [Synth.triangle] + seeds.compactMap { try? MVRExporterTests.entries($0.1).first { $0.key.hasSuffix(".glb") }?.value }
        while run.timeLeft {
            if Int.random(in: 0..<5, using: &run.rng) == 0 {
                // The pure-Swift glTF reader on its own.
                let glb = FuzzMutator.mutateGLB(glbs.randomElement(using: &run.rng)!, using: &run.rng)
                await run.run(glb, ext: "glb", label: "MeshAsset #\(run.cases)") { _ in
                    // Only crashes and hangs count: the reader returns the floats the buffer holds
                    // (NaN included), and its users refuse such meshes
                    // (EmbeddedMeshBuilder.implausibility), which the MVR cases check.
                    _ = try MeshAsset(gltf: glb)
                    return nil
                }
                continue
            }
            let (seedName, seed) = seeds.randomElement(using: &run.rng)!
            let (data, what) = try Self.mutate(seed, using: &run.rng)
            await run.run(data, ext: "mvr", label: "\(seedName)/\(what) #\(run.cases)") { _ in
                let (doc, gdtf) = try MVRExporterTests.imported(data, fileName: "fuzz.mvr")
                if let bad = Self.nonFinite(doc) { return bad }
                let exported = try MVRExporterTests.export(doc, gdtf: gdtf)
                let again = try MVRExporterTests.reimport(exported.data)
                if let bad = Self.nonFinite(again.fragment) { return "after export: \(bad)" }
                return nil
            }
        }
        print(run.summary())
        #expect(run.findings.isEmpty, "\(run.summary())")
    }
}
