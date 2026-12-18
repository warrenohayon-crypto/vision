import Foundation
import simd
import VisionStageCore

/// The document identity of a mesh, stored by ``GLBWriter`` in `asset.extras.visionstage` and read
/// back as ``MeshAsset/visionStage``. Other applications ignore it (glTF `extras` are free-form).
public struct GLBVisionStageInfo: Sendable, Equatable {
    public var meshID: MeshID?
    public var name: String?
    public var source: StageMesh.Source?
    /// The document material of each glTF material (by glTF index); nil = no material (the slot
    /// uses its class or default material).
    public var materials: [MaterialID?]

    public init(meshID: MeshID?, name: String?, source: StageMesh.Source?, materials: [MaterialID?]) {
        self.meshID = meshID; self.name = name; self.source = source; self.materials = materials
    }
}

/// A small, deterministic GLB (binary glTF 2.0) writer for one ``StageMesh``: MVR geometry (I-03)
/// and anything else that needs a mesh file. It writes no extensions, no textures and one node
/// without a transform, so the file stays inside the MVR/GDTF glTF profile.
///
/// Layout: one vertex array (POSITION, NORMAL and TEXCOORD_0 if the mesh has them) shared by one
/// primitive per mesh part, whose material is the part's slot. The reader keeps primitives that
/// share accessors on one vertex array (``MeshAsset/Primitive/vertexSharingKey``), so a written
/// mesh reads back with the same vertices, parts and slots. Same input, same bytes: JSON keys are
/// sorted and numbers use their shortest round-trip form.
public enum GLBWriter {
    public enum WriteError: Error, Equatable, Sendable { case emptyMesh(MeshID) }

    /// - Parameters:
    ///   - slotMaterials: the material of each slot (index = ``StageMesh/Part/materialSlot``); nil
    ///     or missing = a neutral default. Materials are written when any is given or the mesh has
    ///     several slots, so the slots survive.
    ///   - conversion: model space → file space (default: glTF metres, Y up).
    ///   - identity: stored in `asset.extras.visionstage` (see ``GLBVisionStageInfo``).
    public static func write(_ mesh: StageMesh, slotMaterials: [StageMaterial?] = [],
                             conversion: CoordinateConversion = CoordinateConversion(from: .gltf).inverse,
                             identity: GLBVisionStageInfo? = nil) throws -> Data {
        let parts = mesh.parts.filter { !$0.indices.isEmpty }
        guard !mesh.positions.isEmpty, !parts.isEmpty else { throw WriteError.emptyMesh(mesh.id) }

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

        // Vertices, converted in double (an axis swap is exact) and stored as float.
        let positions = mesh.positions.map { SIMD3<Float>(conversion.point(SIMD3<Double>($0))) }
        var lo = positions[0], hi = positions[0]
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        var attributes: [String: JSON] = [:]
        attributes["POSITION"] = .int(addAccessor(addView(floats(positions.flatMap { [$0.x, $0.y, $0.z] }), target: 34962),
                                                  count: positions.count, type: "VEC3", componentType: 5126,
                                                  extra: ["min": .array([lo.x, lo.y, lo.z].map(JSON.float)),
                                                          "max": .array([hi.x, hi.y, hi.z].map(JSON.float))]))
        if !mesh.normals.isEmpty && mesh.normals.count == mesh.positions.count {
            let n = mesh.normals.map { SIMD3<Float>(conversion.rotation * SIMD3<Double>($0)) }
            attributes["NORMAL"] = .int(addAccessor(addView(floats(n.flatMap { [$0.x, $0.y, $0.z] }), target: 34962),
                                                    count: n.count, type: "VEC3", componentType: 5126))
        }
        if !mesh.uvs.isEmpty && mesh.uvs.count == mesh.positions.count {
            attributes["TEXCOORD_0"] = .int(addAccessor(addView(floats(mesh.uvs.flatMap { [$0.x, $0.y] }), target: 34962),
                                                        count: mesh.uvs.count, type: "VEC2", componentType: 5126))
        }

        let slotCount = mesh.materialSlotCount
        let writeMaterials = slotCount > 1 || slotMaterials.contains { $0 != nil }
        var primitives: [JSON] = []
        for part in parts {
            var indexBytes = Data(capacity: part.indices.count * 4)
            for i in part.indices { indexBytes.appendLE(i) }
            let accessor = addAccessor(addView(indexBytes, target: 34963), count: part.indices.count, type: "SCALAR", componentType: 5125)
            var p: [String: JSON] = ["attributes": .object(attributes), "indices": .int(accessor), "mode": .int(4)]
            if writeMaterials { p["material"] = .int(part.materialSlot) }
            primitives.append(.object(p))
        }
        while bin.count % 4 != 0 { bin.append(0) }

        var root: [String: JSON] = [
            "accessors": .array(accessors),
            "asset": .object(assetObject(identity)),
            "bufferViews": .array(views),
            "buffers": .array([.object(["byteLength": .int(bin.count)])]),
            "meshes": .array([.object(["name": .string(mesh.name), "primitives": .array(primitives)])]),
            "nodes": .array([.object(["mesh": .int(0), "name": .string(mesh.name)])]),
            "scene": .int(0),
            "scenes": .array([.object(["nodes": .array([.int(0)])])]),
        ]
        if writeMaterials {
            root["materials"] = .array((0..<slotCount).map { slot in
                material(slot < slotMaterials.count ? slotMaterials[slot] : nil)
            })
        }

        var json = Data(JSON.object(root).serialized.utf8)
        while json.count % 4 != 0 { json.append(0x20) }
        var out = Data()
        out.appendLE(UInt32(0x4654_6C67)); out.appendLE(UInt32(2)); out.appendLE(UInt32(12 + 8 + json.count + 8 + bin.count))
        out.appendLE(UInt32(json.count)); out.appendLE(UInt32(0x4E4F_534A)); out.append(json)
        out.appendLE(UInt32(bin.count)); out.appendLE(UInt32(0x004E_4942)); out.append(bin)
        return out
    }

    static func assetObject(_ identity: GLBVisionStageInfo?) -> [String: JSON] {
        var asset: [String: JSON] = ["generator": .string("VisionStage"), "version": .string("2.0")]
        if let identity {
            var vs: [String: JSON] = ["materials": .array(identity.materials.map { $0.map { .string($0.uuidString) } ?? .null })]
            if let id = identity.meshID { vs["mesh"] = .string(id.uuidString) }
            if let name = identity.name { vs["name"] = .string(name) }
            if let source = identity.source {
                var s: [String: JSON] = ["fileName": .string(source.fileName)]
                if let hash = source.contentHash { s["contentHash"] = .string(hash) }
                vs["source"] = .object(s)
            }
            asset["extras"] = .object(["visionstage": .object(vs)])
        }
        return asset
    }

    static func material(_ m: StageMaterial?) -> JSON {
        guard let m else {
            return .object(["name": .string("Default"), "pbrMetallicRoughness": .object([
                "baseColorFactor": .array([0.5, 0.5, 0.5, 1].map(JSON.number)), "metallicFactor": .number(0), "roughnessFactor": .number(0.5),
            ])])
        }
        let c = m.baseColor
        var o: [String: JSON] = ["name": .string(m.name), "pbrMetallicRoughness": .object([
            "baseColorFactor": .array([c.red, c.green, c.blue, c.alpha].map(JSON.number)),
            "metallicFactor": .number(m.metallic), "roughnessFactor": .number(m.roughness),
        ])]
        if let e = m.emissiveColor { o["emissiveFactor"] = .array([e.red, e.green, e.blue].map(JSON.number)) }
        if c.alpha < 1 { o["alphaMode"] = .string("BLEND") }
        return .object(o)
    }

    static func floats(_ values: [Float]) -> Data {
        var d = Data(capacity: values.count * 4)
        for v in values { d.appendLE(v.bitPattern) }
        return d
    }
}

/// A JSON value with deterministic output: object keys sorted, numbers in their shortest
/// round-trip form (non-finite numbers become 0, which JSON cannot hold otherwise).
enum JSON: Sendable, Equatable {
    case object([String: JSON])
    case array([JSON])
    case string(String)
    case number(Double)
    case int(Int)
    case bool(Bool)
    case null

    static func float(_ f: Float) -> JSON { .number(Double(f)) }

    var serialized: String {
        var out = ""
        write(to: &out)
        return out
    }

    func write(to out: inout String) {
        switch self {
        case .object(let o):
            out += "{"
            for (i, key) in o.keys.sorted().enumerated() {
                if i > 0 { out += "," }
                JSON.string(key).write(to: &out)
                out += ":"
                o[key]!.write(to: &out)
            }
            out += "}"
        case .array(let a):
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                v.write(to: &out)
            }
            out += "]"
        case .string(let s):
            out += "\""
            for scalar in s.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                default:
                    if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
                }
            }
            out += "\""
        case .number(let d):
            if !d.isFinite || d == 0 { out += "0" } else if d == d.rounded(), abs(d) < 1e15 { out += String(Int64(d)) } else { out += d.description }
        case .int(let i):
            out += String(i)
        case .bool(let b):
            out += b ? "true" : "false"
        case .null:
            out += "null"
        }
    }
}
