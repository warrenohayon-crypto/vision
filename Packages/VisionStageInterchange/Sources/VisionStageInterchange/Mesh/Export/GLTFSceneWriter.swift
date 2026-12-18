import Foundation
import simd
import VisionStageCore

/// Writes an ``ExportScene`` as glTF 2.0: binary (`.glb`) or JSON with the buffer embedded as a
/// base64 data URI (`.gltf`, one self-contained file). Shares ``JSON`` and the byte helpers with
/// the single-mesh ``GLBWriter`` (I-03), which stays unchanged for MVR.
///
/// - The scene must already be in glTF space (metres, Y up): see ``ExportScene/converted(to:)``.
/// - Nodes keep the hierarchy, with TRS properties. A node whose matrix is not a translation,
///   rotation and scale (shear) is baked into its meshes and its children's transforms, because
///   glTF forbids such matrices.
/// - Meshes are shared between nodes. One primitive per material part, all on one vertex array.
/// - Materials: metallic-roughness PBR with base colour, metallic, roughness, emissive; transparent
///   ones use `BLEND` and are double-sided. No extensions, no textures.
/// - Normals are renormalised; a mesh with an unusable normal (zero or not finite) is written
///   without normals (viewers then compute flat ones).
/// - Deterministic: the same scene gives the same bytes.
public enum GLTFSceneWriter {
    public static func glb(_ scene: ExportScene) -> Data {
        let (json, bin) = build(scene, embedBuffer: false)
        var jsonData = Data(json.serialized.utf8)
        while jsonData.count % 4 != 0 { jsonData.append(0x20) }
        var out = Data()
        let total = 12 + 8 + jsonData.count + (bin.isEmpty ? 0 : 8 + bin.count)
        out.appendLE(UInt32(0x4654_6C67)); out.appendLE(UInt32(2)); out.appendLE(UInt32(total))
        out.appendLE(UInt32(jsonData.count)); out.appendLE(UInt32(0x4E4F_534A)); out.append(jsonData)
        if !bin.isEmpty {
            out.appendLE(UInt32(bin.count)); out.appendLE(UInt32(0x004E_4942)); out.append(bin)
        }
        return out
    }

    public static func gltf(_ scene: ExportScene) -> Data {
        Data(build(scene, embedBuffer: true).json.serialized.utf8)
    }

    // MARK: Building

    static func build(_ input: ExportScene, embedBuffer: Bool) -> (json: JSON, bin: Data) {
        let scene = bakingNonTRS(input)
        var bin = Data()
        var views: [JSON] = []
        var accessors: [JSON] = []
        func addView(_ bytes: Data, target: Int) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            views.append(.object(["buffer": .int(0), "byteLength": .int(bytes.count), "byteOffset": .int(bin.count), "target": .int(target)]))
            bin.append(bytes)
            return views.count - 1
        }
        func addAccessor(_ view: Int, count: Int, type: String, componentType: Int, extra: [String: JSON] = [:]) -> Int {
            var a: [String: JSON] = ["bufferView": .int(view), "componentType": .int(componentType), "count": .int(count), "type": .string(type)]
            a.merge(extra) { _, new in new }
            accessors.append(.object(a))
            return accessors.count - 1
        }

        // Meshes placed by a node (skipping empty ones; `meshMap` maps scene mesh → glTF mesh), and
        // the materials they use (`materialMap`), so nothing is written unreferenced.
        let placed = Set(scene.nodes.compactMap(\.mesh))
        var meshes: [JSON] = []
        var meshMap: [Int: Int] = [:]
        var materialMap: [Int: Int] = [:]
        var materials: [JSON] = []
        for (index, mesh) in scene.meshes.enumerated() where placed.contains(index) {
            let vertexCount = mesh.positions.count
            let parts = mesh.parts.compactMap { part -> ExportScene.Mesh.Part? in
                let usable = part.indices.count - part.indices.count % 3
                guard usable >= 3, part.indices.prefix(usable).allSatisfy({ Int($0) < vertexCount }) else { return nil }
                return .init(material: part.material, indices: Array(part.indices.prefix(usable)))
            }
            guard vertexCount > 0, !parts.isEmpty else { continue }
            let positions = mesh.positions.map { p in SIMD3<Float>(p.x.isFinite ? p.x : 0, p.y.isFinite ? p.y : 0, p.z.isFinite ? p.z : 0) }
            var lo = positions[0], hi = positions[0]
            for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            var attributes: [String: JSON] = [:]
            attributes["POSITION"] = .int(addAccessor(addView(GLBWriter.floats(positions.flatMap { [$0.x, $0.y, $0.z] }), target: 34962),
                                                      count: vertexCount, type: "VEC3", componentType: 5126,
                                                      extra: ["min": .array([lo.x, lo.y, lo.z].map(JSON.float)),
                                                              "max": .array([hi.x, hi.y, hi.z].map(JSON.float))]))
            if let normals = unitNormals(mesh.normals, count: vertexCount) {
                attributes["NORMAL"] = .int(addAccessor(addView(GLBWriter.floats(normals.flatMap { [$0.x, $0.y, $0.z] }), target: 34962),
                                                        count: vertexCount, type: "VEC3", componentType: 5126))
            }
            var primitives: [JSON] = []
            for part in parts {
                var bytes = Data(capacity: part.indices.count * 4)
                for i in part.indices { bytes.appendLE(i) }
                let accessor = addAccessor(addView(bytes, target: 34963), count: part.indices.count, type: "SCALAR", componentType: 5125)
                if materialMap[part.material] == nil {
                    materials.append(material(scene.materials[part.material]))
                    materialMap[part.material] = materials.count - 1
                }
                primitives.append(.object(["attributes": .object(attributes), "indices": .int(accessor),
                                           "material": .int(materialMap[part.material]!), "mode": .int(4)]))
            }
            meshes.append(.object(["name": .string(mesh.name), "primitives": .array(primitives)]))
            meshMap[index] = meshes.count - 1
        }
        while bin.count % 4 != 0 { bin.append(0) }

        // Nodes.
        var nodes: [JSON] = []
        for node in scene.nodes {
            var o: [String: JSON] = ["name": .string(node.name)]
            if let m = node.mesh, let gm = meshMap[m] { o["mesh"] = .int(gm) }
            if !node.children.isEmpty { o["children"] = .array(node.children.map(JSON.int)) }
            if let trs = decompose(node.transform) {
                if trs.translation != .zero { o["translation"] = .array([trs.translation.x, trs.translation.y, trs.translation.z].map(JSON.number)) }
                let q = trs.rotation.vector
                if !(q.x == 0 && q.y == 0 && q.z == 0) { o["rotation"] = .array([q.x, q.y, q.z, q.w].map(JSON.number)) }
                if trs.scale != SIMD3(repeating: 1) { o["scale"] = .array([trs.scale.x, trs.scale.y, trs.scale.z].map(JSON.number)) }
            }
            nodes.append(.object(o))
        }

        var root: [String: JSON] = [
            "asset": .object(["generator": .string("VisionStage"), "version": .string("2.0")]),
            "scene": .int(0),
            "scenes": .array([.object(["name": .string("Scene"), "nodes": .array(scene.roots.map(JSON.int))])]),
        ]
        if !nodes.isEmpty { root["nodes"] = .array(nodes) }
        if !meshes.isEmpty {
            root["meshes"] = .array(meshes)
            root["materials"] = .array(materials)
            root["accessors"] = .array(accessors)
            root["bufferViews"] = .array(views)
            var buffer: [String: JSON] = ["byteLength": .int(bin.count)]
            if embedBuffer { buffer["uri"] = .string("data:application/octet-stream;base64," + bin.base64EncodedString()) }
            root["buffers"] = .array([.object(buffer)])
        }
        return (.object(root), embedBuffer ? Data() : bin)
    }

    static func material(_ m: ExportScene.Material) -> JSON {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        let c = m.baseColor
        var o: [String: JSON] = ["name": .string(m.name), "pbrMetallicRoughness": .object([
            "baseColorFactor": .array([c.red, c.green, c.blue, c.alpha].map { JSON.number(clamp($0)) }),
            "metallicFactor": .number(clamp(m.metallic)), "roughnessFactor": .number(clamp(m.roughness)),
        ])]
        if let e = m.emissive, max(e.red, e.green, e.blue) > 0 {
            o["emissiveFactor"] = .array([e.red, e.green, e.blue].map { JSON.number(clamp($0)) })
        }
        if m.isTransparent { o["alphaMode"] = .string("BLEND") }
        if m.doubleSided || m.isTransparent { o["doubleSided"] = .bool(true) }
        return .object(o)
    }

    /// Normalised normals, or nil when there are none or one is unusable.
    static func unitNormals(_ normals: [SIMD3<Float>], count: Int) -> [SIMD3<Float>]? {
        guard normals.count == count, count > 0 else { return nil }
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(count)
        for n in normals {
            let d = SIMD3<Double>(n)
            let l = simd_length(d)
            guard l.isFinite, l > 1e-6 else { return nil }
            out.append(SIMD3<Float>(d / l))
        }
        return out
    }

    // MARK: Transforms

    struct TRS { var translation: SIMD3<Double>; var rotation: simd_quatd; var scale: SIMD3<Double> }

    /// Splits a matrix into translation, rotation and scale; nil if it has shear, a projective row,
    /// a zero scale or non-finite values.
    static func decompose(_ m: simd_double4x4) -> TRS? {
        let c0 = m.columns.0.xyz3, c1 = m.columns.1.xyz3, c2 = m.columns.2.xyz3
        guard m.columns.0.w == 0, m.columns.1.w == 0, m.columns.2.w == 0, m.columns.3.w == 1,
              [c0, c1, c2, m.columns.3.xyz3].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        var scale = SIMD3(simd_length(c0), simd_length(c1), simd_length(c2))
        guard scale.min() > 1e-12 else { return nil }
        let linear = simd_double3x3(c0, c1, c2)
        if linear.determinant < 0 { scale.x = -scale.x }
        let r = simd_double3x3(c0 / scale.x, c1 / scale.y, c2 / scale.z)
        let rtr = r.transpose * r
        let identity = matrix_identity_double3x3
        for i in 0..<3 { for j in 0..<3 where abs(rtr[i][j] - identity[i][j]) > 1e-6 { return nil } }
        return TRS(translation: m.columns.3.xyz3, rotation: simd_normalize(simd_quatd(r)), scale: scale)
    }

    /// The scene with every non-TRS node matrix pushed down: such a node gets the identity, its
    /// meshes are baked with the matrix, and its children inherit it.
    static func bakingNonTRS(_ scene: ExportScene) -> ExportScene {
        guard scene.nodes.contains(where: { decompose($0.transform) == nil }) else { return scene }
        var out = scene
        func visit(_ i: Int, pending: simd_double4x4, depth: Int) {
            guard depth < 1024 else { return }
            let effective = pending * out.nodes[i].transform
            var childPending = matrix_identity_double4x4
            if decompose(effective) != nil {
                out.nodes[i].transform = effective
            } else {
                out.nodes[i].transform = matrix_identity_double4x4
                childPending = effective
                if let m = out.nodes[i].mesh {
                    out.meshes.append(scene.meshes[m].transformed(by: effective))
                    out.nodes[i].mesh = out.meshes.count - 1
                }
            }
            for c in out.nodes[i].children { visit(c, pending: childPending, depth: depth + 1) }
        }
        for r in out.roots { visit(r, pending: matrix_identity_double4x4, depth: 0) }
        return out
    }
}
