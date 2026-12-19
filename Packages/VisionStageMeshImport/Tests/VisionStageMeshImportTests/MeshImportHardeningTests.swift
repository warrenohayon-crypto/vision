import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import VisionStageMeshImport

/// FIX-B: the review's hostile mesh files (`Fixtures/Repros`, from build/review-01/fuzz/mesh-repro).
/// Each crashed GLTFKit2, hung Assimp, or trapped a precondition. The checks run in every build;
/// the full imports exercise whichever loaders this build has.
@Suite("Mesh import hardening", .serialized)
struct MeshImportHardeningTests {
    static func repro(_ name: String) throws -> URL {
        try Fixture.url("Repros/\(name)")
    }

    static func data(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    static func resolver(next url: URL) -> (String) -> Data? {
        { uri in try? Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(uri)) }
    }

    /// File → part of the reason GLTFPreflight gives.
    static let gltfRepros: [(String, String)] = [
        ("cubes_glb-flip-37.glb", "JSON"),
        ("cubes_gltf-num-31.gltf", "accessor 2"),
        ("cubes_gltf-num-35.gltf", "buffer 0 has no length"),
        ("glb-acc0-count2147483647.glb", "accessor 0"),
        ("glb-acc0-off1000000000.glb", "accessor 0 reads past the end"),
        ("glb-acc0-sparse-huge.glb", "sparse"),
        ("glb-acc0-sparse-oob.glb", "sparse index"),
        ("glb-acc2-count2147483648.glb", "accessor 2"),
        ("glb-buf-len0.glb", "buffer 0 has no length"),
        ("glb-ext-meshopt.glb", "meshopt"),
        ("glb-ext-meshopt2.glb", "meshopt"),
        // A good header and a corrupt payload: GLTFKit2 dereferenced null decoding it.
        ("glb-ext-meshopt-goodheader.glb", "meshopt"),
        ("gltf-buf-len0.gltf", "buffer 0 has no length"),
    ]

    @Test(arguments: gltfRepros.map(\.0))
    func gltfPreflightRefusesRepro(_ name: String) throws {
        let url = try Self.repro(name)
        let expected = try #require(Self.gltfRepros.first { $0.0 == name }?.1)
        do {
            try GLTFPreflight.check(try Self.data(url), resolve: Self.resolver(next: url))
            Issue.record("\(name) passed the preflight")
        } catch let failure as GLTFPreflight.Failure {
            #expect(failure.reason.contains(expected), "\(name): \(failure.reason)")
            #expect(failure.unsupported == name.contains("meshopt"), "\(name)")
        }
    }

    @Test(arguments: ["cubes.glb", "cubes.gltf"])
    func gltfPreflightAcceptsGoodFiles(_ name: String) throws {
        let url = try Fixture.url(name)
        try GLTFPreflight.check(try Self.data(url), resolve: Self.resolver(next: url))
    }

    @Test func gltfPreflightSyntheticCases() throws {
        func gltf(_ body: String) -> Data { Data("{\"asset\":{\"version\":\"2.0\"},\(body)}".utf8) }
        let fourBytes = "data:application/octet-stream;base64,AAAAAA=="
        func refuses(_ body: String, _ part: String, sourceLocation: SourceLocation = #_sourceLocation) {
            do {
                try GLTFPreflight.check(gltf(body))
                Issue.record("accepted: \(body)", sourceLocation: sourceLocation)
            } catch let f as GLTFPreflight.Failure {
                #expect(f.reason.contains(part), "\(f.reason)", sourceLocation: sourceLocation)
            } catch { Issue.record("\(error)", sourceLocation: sourceLocation) }
        }
        // A view past its buffer, a bad stride, an accessor past its view, an unknown type.
        refuses("\"buffers\":[{\"byteLength\":4,\"uri\":\"\(fourBytes)\"}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":2,\"byteLength\":4}]", "buffer view 0")
        refuses("\"buffers\":[{\"byteLength\":4,\"uri\":\"\(fourBytes)\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":4,\"byteStride\":3}]", "buffer view 0")
        refuses("""
            "buffers":[{"byteLength":4,"uri":"\(fourBytes)"}],"bufferViews":[{"buffer":0,"byteLength":4}],\
            "accessors":[{"bufferView":0,"componentType":5126,"count":2,"type":"SCALAR"}]
            """, "accessor 0")
        refuses("""
            "buffers":[{"byteLength":4,"uri":"\(fourBytes)"}],"bufferViews":[{"buffer":0,"byteLength":4}],\
            "accessors":[{"bufferView":0,"componentType":5126,"count":1,"type":"VEC7"}]
            """, "accessor 0")
        // A buffer that claims bytes it does not have.
        refuses("\"buffers\":[{\"byteLength\":400,\"uri\":\"\(fourBytes)\"}]", "buffer 0")
        // Fine: one float in four bytes.
        try GLTFPreflight.check(gltf("""
            "buffers":[{"byteLength":4,"uri":"\(fourBytes)"}],"bufferViews":[{"buffer":0,"byteLength":4}],\
            "accessors":[{"bufferView":0,"componentType":5126,"count":1,"type":"SCALAR"}]
            """))
    }

    /// File → part of the reason COLLADAPreflight gives. These three hung Assimp 6.0.6.
    static let daeRepros: [(String, String)] = [
        ("cubes_cm_zup_dae-flip-115.dae", "not well-formed"),
        ("cubes_cm_zup_dae-num-10.dae", "1e-999"),
        ("cubes_cm_zup_dae-num-2.dae", "nan"),
    ]

    @Test(arguments: daeRepros.map(\.0))
    func colladaPreflightRefusesRepro(_ name: String) throws {
        let expected = try #require(Self.daeRepros.first { $0.0 == name }?.1)
        do {
            try COLLADAPreflight.check(try Self.data(try Self.repro(name)))
            Issue.record("\(name) passed the preflight")
        } catch let failure as COLLADAPreflight.Failure {
            #expect(failure.reason.contains(expected), "\(name): \(failure.reason)")
        }
    }

    @Test func colladaPreflightAcceptsGoodFiles() throws {
        try COLLADAPreflight.check(try Self.data(try Fixture.url("cubes_cm_zup.dae")))
        try COLLADAPreflight.check(try Self.data(try Self.repro("daes-10.dae")))
        try COLLADAPreflight.check(Data("<COLLADA><mesh><p>0 -1 2\n3</p><vcount>3 3</vcount></mesh></COLLADA>".utf8))
    }

    @Test func colladaPreflightSyntheticCases() {
        func refuses(_ xml: String, _ part: String, sourceLocation: SourceLocation = #_sourceLocation) {
            do {
                try COLLADAPreflight.check(Data(xml.utf8))
                Issue.record("accepted: \(xml.prefix(80))", sourceLocation: sourceLocation)
            } catch let f as COLLADAPreflight.Failure {
                #expect(f.reason.contains(part), "\(f.reason)", sourceLocation: sourceLocation)
            } catch { Issue.record("\(error)", sourceLocation: sourceLocation) }
        }
        refuses("<COLLADA><float_array count=\"99999999999\"/></COLLADA>", "count")
        refuses("<COLLADA><float_array count=\"-1\"/></COLLADA>", "count")
        refuses("<COLLADA><p>1 2 x</p></COLLADA>", "x")
        refuses("<COLLADA><p>1 99999999999</p></COLLADA>", "too large")
        refuses("<COLLADA><vcount>134217728 1</vcount></COLLADA>", "vcount")
        refuses("<COLLADA><vcount>-3</vcount></COLLADA>", "-3")
        refuses(String(repeating: "<node>", count: 300) + String(repeating: "</node>", count: 300), "nests")
    }

    @Test func assimpSizeCap() {
        #expect(throws: InterchangeError.self) { try AssimpGuard.checkSize(AssimpGuard.maximumFileSize + 1, fileName: "big.dae") }
        #expect(throws: Never.self) { try AssimpGuard.checkSize(AssimpGuard.maximumFileSize, fileName: "ok.dae") }
    }

    @Test func watchdogReturnsResultsAndErrors() throws {
        #expect(try AssimpWatchdog.run(timeLimit: 10, fileName: "a") { 42 } == 42)
        struct Boom: Error {}
        #expect(throws: Boom.self) { try AssimpWatchdog.run(timeLimit: 10, fileName: "a") { () throws -> Int in throw Boom() } }
        // The worker gets the large stack Assimp's recursive readers need.
        let size = try AssimpWatchdog.run(timeLimit: 10, fileName: "a") { Thread.current.stackSize }
        #expect(size >= AssimpWatchdog.stackSize)
    }

    @Test func watchdogGivesUpOnAStuckLoad() {
        let before = AssimpWatchdog.abandonedCount
        let start = Date()
        do {
            _ = try AssimpWatchdog.run(timeLimit: 0.2, fileName: "stuck.dae") { () -> Int in Thread.sleep(forTimeInterval: 3); return 1 }
            Issue.record("did not time out")
        } catch let InterchangeError.malformed(fileName, reason) {
            #expect(fileName == "stuck.dae")
            #expect(reason.contains("did not finish loading"))
        } catch { Issue.record("\(error)") }
        #expect(Date().timeIntervalSince(start) < 2.5)
        #expect(AssimpWatchdog.abandonedCount == before + 1)
        AssimpWatchdog.resetForTesting()
    }

    @Test func absurdMetresPerUnitIsIgnored() {
        #expect(LinearUnit.fromMetresPerUnit(1e-320) == nil)
        #expect(LinearUnit.fromMetresPerUnit(.nan) == nil)
        #expect(LinearUnit.fromMetresPerUnit(.infinity) == nil)
        #expect(LinearUnit.fromMetresPerUnit(-1) == nil)
        #expect(LinearUnit.fromMetresPerUnit(1e9) == nil)
        #expect(LinearUnit.fromMetresPerUnit(0.01) == .centimetre)
    }

    static var allRepros: [String] {
        gltfRepros.map(\.0) + daeRepros.map(\.0) + ["daes-10.dae", "usdas-mpu-1e-320.usda"]
    }

    /// The whole import, with whichever loaders this build has: a clean error, or a scene with
    /// only finite numbers. Before FIX-B these crashed, hung, or trapped. When the loader that
    /// reads a repro is built in, the refusal must be the preflight's (not the watchdog's, which
    /// would leave a thread spinning), so removing a preflight call fails this test.
    @Test(.timeLimit(.minutes(1)), arguments: allRepros)
    func reproImportsCleanlyOrFails(_ name: String) async throws {
        let url = try Self.repro(name)
        let ext = url.pathExtension
        let expected: String? =
            MeshImportLoaders.hasGLTF && (ext == "glb" || ext == "gltf") ? Self.gltfRepros.first { $0.0 == name }?.1
            : MeshImportLoaders.hasAssimp ? Self.daeRepros.first { $0.0 == name }?.1 : nil
        let abandoned = AssimpWatchdog.abandonedCount
        let result: ImportResult
        do {
            result = try await Fixture.registry.importFile(at: url, options: ImportOptions())
        } catch let error as InterchangeError {
            if let expected {
                let reason: String
                switch error {
                case .malformed(_, let r): reason = r
                case .unsupported(let r): reason = r
                default: Issue.record("\(name): \(error)"); return
                }
                #expect(reason.contains(expected), "\(name): \(reason)")
                #expect(AssimpWatchdog.abandonedCount == abandoned, "\(name) timed out")
            }
            return // otherwise: a clean refusal, or no loader for this format in this build
        }
        #expect(expected == nil, "\(name) imported")
        for mesh in result.fragment.meshes.sortedByID {
            #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "\(name): non-finite vertex")
        }
        for (_, t) in result.fragment.worldTransforms() {
            #expect((0..<4).allSatisfy { c in (0..<4).allSatisfy { t.matrix[c][$0].isFinite } }, "\(name): non-finite transform")
        }
    }

    /// Fuzzing found non-finite coordinates passing through Model I/O and Assimp into the document.
    @Test(arguments: [
        ("bad.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nv nan 0 0\nv 1e999 0 0\nf 1 2 3\nf 1 2 4\nf 5 2 3\n"),
        ("bad.stl", "solid s\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\n"
            + "facet normal 0 0 1\nouter loop\nvertex nan 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid s\n"),
    ])
    func nonFiniteCoordinatesNeverReachTheDocument(_ file: (String, String)) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fixb-\(UUID().uuidString)-\(file.0)")
        try Data(file.1.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let result: ImportResult
        do { result = try await Fixture.registry.importFile(at: url, options: ImportOptions()) } catch is InterchangeError { return }
        for mesh in result.fragment.meshes.sortedByID {
            #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "\(file.0)")
        }
        if let bounds = result.report.bounds {
            #expect(bounds.min.x.isFinite && bounds.max.x.isFinite)
        }
    }
}
