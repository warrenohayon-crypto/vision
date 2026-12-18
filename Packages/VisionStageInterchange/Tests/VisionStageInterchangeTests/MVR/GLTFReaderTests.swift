import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("glTF/GLB mesh reader")
struct GLTFReaderTests {
    @Test func readsATriangleAndConvertsYUpToZUp() throws {
        let asset = try MeshAsset(gltf: Synth.triangle)
        #expect(asset.primitives.count == 1)
        #expect(asset.triangleCount == 1)
        #expect(asset.primitives[0].positions == [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)])
        let baked = asset.bakedMesh(id: MeshID(), name: "t", conversion: CoordinateConversion(from: .gltf))
        // glTF +Y (up) becomes model +Z; the +Z normal becomes −Y.
        #expect(baked.mesh.positions[2] == SIMD3(0, 0, 1))
        #expect(baked.mesh.normals[0] == SIMD3(0, -1, 0))
        #expect(baked.mesh.parts == [StageMesh.Part(materialSlot: 0, indices: [0, 1, 2])])
        #expect(baked.mesh.dataIssues.isEmpty)
    }

    @Test func bakesNodeTransformsThroughTheHierarchy() throws {
        let q = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        let data = Synth.glb([.init(positions: [SIMD3(1, 0, 0), SIMD3(0, 0, 0), SIMD3(0, 0, 1)])],
                             translation: SIMD3(10, 0, 0), rotation: q, scale: SIMD3(2, 2, 2),
                             childOfParentTranslation: SIMD3(0, 5, 0)).glb
        let asset = try MeshAsset(gltf: data)
        // parent(0,5,0) · T(10,0,0) · Rz90 · S2 · (1,0,0) = (10, 7, 0)
        let p = asset.primitives[0].positions[0]
        expectClose(p, SIMD3(10, 7, 0), tolerance: 1e-6)
        // Non-indexed primitive: indices generated.
        #expect(asset.primitives[0].indices == [0, 1, 2])
    }

    @Test func mirroringFlipsTheWinding() throws {
        let data = Synth.glb([.init(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 2])],
                             scale: SIMD3(-1, 1, 1)).glb
        let asset = try MeshAsset(gltf: data)
        #expect(asset.primitives[0].indices == [0, 2, 1])
    }

    @Test func triangleStripsAndFansAreTriangulated() throws {
        let quad: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)]
        let strip = try MeshAsset(gltf: Synth.glb([.init(positions: quad, mode: 5)]).glb)
        #expect(strip.primitives[0].indices == [0, 1, 2, 2, 1, 3])
        let fan = try MeshAsset(gltf: Synth.glb([.init(positions: quad, mode: 6)]).glb)
        #expect(fan.primitives[0].indices == [0, 1, 2, 0, 2, 3])
        let lines = try MeshAsset(gltf: Synth.glb([.init(positions: quad, mode: 1)]).glb)
        #expect(lines.primitives.isEmpty)
        #expect(lines.warnings.contains { $0.contains("points/lines") })
    }

    @Test func materialsBecomeSlots() throws {
        let tri: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)]
        let data = Synth.glb([.init(positions: tri, material: 1), .init(positions: tri, material: 0), .init(positions: tri, material: 1)],
                             materials: [["name": "Black", "pbrMetallicRoughness": ["baseColorFactor": [0, 0, 0, 1]]],
                                         ["name": "Red", "pbrMetallicRoughness": ["baseColorFactor": [1, 0, 0, 1], "metallicFactor": 0.2,
                                                                                  "baseColorTexture": ["index": 0]]]]).glb
        let asset = try MeshAsset(gltf: data)
        #expect(asset.materials.map(\.name) == ["Black", "Red"])
        #expect(asset.warnings.contains { $0.contains("textures") })
        let built = EmbeddedMeshBuilder.build(asset, key: ["t"], name: "m", fileName: "m.glb", contentHash: nil,
                                              conversion: .identity, recentreThreshold: nil)
        #expect(built.mesh.parts.map(\.materialSlot) == [0, 1])
        #expect(built.mesh.parts[0].indices.count == 6)    // both red primitives share slot 0
        #expect(built.materials.map(\.name) == ["Red", "Black"])
        #expect(built.reference.materials == built.materials.map(\.id))
        // IDs are deterministic.
        let again = EmbeddedMeshBuilder.build(asset, key: ["t"], name: "m", fileName: "m.glb", contentHash: nil,
                                              conversion: .identity, recentreThreshold: nil)
        #expect(again.mesh.id == built.mesh.id && again.materials == built.materials)
    }

    @Test func externalAndDataURIBuffers() throws {
        let tri: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)]
        let external = Synth.glb([.init(positions: tri)], externalBuffer: "geo%201.bin")
        let asset = try MeshAsset(gltf: external.glb) { uri in
            #expect(uri == "geo 1.bin")
            return external.bin
        }
        #expect(asset.vertexCount == 3)
        let inline = try MeshAsset(gltf: Synth.glb([.init(positions: tri)], dataURI: true).glb)
        #expect(inline.vertexCount == 3)
        // A .gltf JSON file (the GLB's JSON chunk) works the same.
        let (json, _) = try MeshAsset.split(Synth.glb([.init(positions: tri)], dataURI: true).glb)
        #expect(try MeshAsset(gltf: json).vertexCount == 3)
    }

    @Test func recentresFarAwayMeshes() throws {
        let far: [SIMD3<Float>] = [SIMD3(5000, 0, 0), SIMD3(5001, 0, 0), SIMD3(5000, 1, 0)]
        let asset = try MeshAsset(gltf: Synth.glb([.init(positions: far)]).glb)
        let baked = asset.bakedMesh(id: MeshID(), name: "far", conversion: .identity, recentreThreshold: 100)
        expectClose(baked.offset, SIMD3(5000.5, 0.5, 0), tolerance: 1e-6)
        #expect(baked.mesh.positions[0] == SIMD3<Float>(-0.5, -0.5, 0))
    }

    @Test func uvsAreKeptAsStored() throws {
        let data = Synth.glb([.init(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                                    uvs: [SIMD2(0, 1), SIMD2(1, 1), SIMD2(0, 0)])]).glb
        let asset = try MeshAsset(gltf: data)
        #expect(asset.primitives[0].uvs == [SIMD2(0, 1), SIMD2(1, 1), SIMD2(0, 0)])
        let baked = asset.bakedMesh(id: MeshID(), name: "uv", conversion: CoordinateConversion(from: .gltf))
        #expect(baked.mesh.uvs == [SIMD2(0, 1), SIMD2(1, 1), SIMD2(0, 0)])
    }

    @Test func hostileOffsetsThrowInsteadOfTrapping() throws {
        // Built directly from JSON with absurd numbers (no binary needed: they must fail the checks).
        let base: [String: Any] = [
            "asset": ["version": "2.0"], "meshes": [["primitives": [["attributes": ["POSITION": 0]]]]],
            "buffers": [["byteLength": 12, "uri": "data:application/octet-stream;base64," + Data(count: 12).base64EncodedString()]],
        ]
        func gltf(accessor: [String: Any], view: [String: Any]) throws -> Data {
            var j = base
            j["accessors"] = [accessor]
            j["bufferViews"] = [view]
            return try JSONSerialization.data(withJSONObject: j)
        }
        let okAccessor: [String: Any] = ["bufferView": 0, "componentType": 5126, "count": 1, "type": "VEC3"]
        let okView: [String: Any] = ["buffer": 0, "byteLength": 12]
        #expect(try MeshAsset(gltf: try gltf(accessor: okAccessor, view: okView)).vertexCount == 1)
        let huge = Int.max - 2
        var cases: [([String: Any], [String: Any])] = []
        cases.append((okAccessor.merging(["count": huge]) { $1 }, okView))
        cases.append((okAccessor.merging(["byteOffset": huge]) { $1 }, okView))
        cases.append((okAccessor, okView.merging(["byteOffset": huge]) { $1 }))
        cases.append((okAccessor, okView.merging(["byteLength": huge]) { $1 }))
        cases.append((okAccessor, okView.merging(["byteStride": huge]) { $1 }))
        cases.append((okAccessor.merging(["count": 2]) { $1 }, okView.merging(["byteStride": 4096]) { $1 }))
        cases.append((okAccessor.merging(["count": -1]) { $1 }, okView))
        cases.append((["componentType": 5126, "count": 900_000_000, "type": "VEC3"], okView))
        for (accessor, view) in cases {
            #expect(throws: MeshAsset.ReadError.self) { try MeshAsset(gltf: try gltf(accessor: accessor, view: view)) }
        }
    }

    @Test func aMillionVertexMeshIsQuick() throws {
        // ~1M vertices / ~2M triangles: a heavy set piece from a Vectorworks glTF export.
        let side = 1000
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(side * side)
        for y in 0..<side { for x in 0..<side { positions.append(SIMD3(Float(x), Float(y), 0)) } }
        let start = Date()
        let asset = try MeshAsset(gltf: Synth.glb([.init(positions: positions)]).glb)
        let baked = asset.bakedMesh(id: MeshID(), name: "big", conversion: CoordinateConversion(from: .gltf))
        let seconds = Date().timeIntervalSince(start)
        #expect(baked.mesh.positions.count == side * side)
        #expect(seconds < 10, "took \(seconds) s")
        print("1M-vertex GLB read and baked in \(String(format: "%.2f", seconds)) s")
    }

    @Test func refusesBrokenFiles() throws {
        #expect(throws: MeshAsset.ReadError.self) { try MeshAsset(gltf: Data("hello".utf8)) }
        #expect(throws: MeshAsset.ReadError.self) { try MeshAsset(gltf: Synth.triangle.prefix(30)) }
        let draco = Synth.glb([.init(positions: [SIMD3(0, 0, 0)])], extensionsRequired: ["KHR_draco_mesh_compression"]).glb
        #expect(throws: MeshAsset.ReadError.unsupported("required extensions KHR_draco_mesh_compression")) { try MeshAsset(gltf: draco) }
        // An accessor that runs past its buffer view.
        var tampered = Synth.triangle
        let range = try #require(tampered.range(of: Data("\"count\":3".utf8)))
        tampered.replaceSubrange(range, with: Data("\"count\":9".utf8))
        #expect(throws: MeshAsset.ReadError.self) { try MeshAsset(gltf: tampered) }
        // An index out of range.
        let badIndex = Synth.glb([.init(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 7])]).glb
        #expect(throws: MeshAsset.ReadError.self) { try MeshAsset(gltf: badIndex) }
    }
}
