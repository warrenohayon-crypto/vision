import Foundation
import simd
import VisionStageCore

/// A minimal pure-Swift glTF 2.0 reader (`.glb` and `.gltf`) for meshes embedded in other formats:
/// MVR geometry, GDTF models, and anything else that hands over bytes instead of a file.
///
/// It reads what the MVR/GDTF glTF profile allows: triangle meshes with positions, normals, first
/// UV set and indices, the node hierarchy (matrix or TRS) of the default scene, and base-colour
/// PBR factors. Node transforms are **baked** into the vertices in double precision, so the
/// result is one mesh per file in the file's own space (glTF: metres, Y up). Convert it with a
/// ``CoordinateConversion`` (``bakedMesh(conversion:recentreThreshold:)``).
///
/// Not read (reported in ``warnings``): textures, skins, morph targets, animations, cameras,
/// sparse accessors, points and lines. A file with `extensionsRequired` (e.g. Draco) is refused,
/// which the MVR spec also forbids.
///
/// For a full-featured generic glTF import (materials with textures, node hierarchy kept as
/// groups) use the I-06 importer; this one is deliberately small and dependency-free.
///
/// Other embedded-mesh decoders (3DS through Assimp in I-06) can build a ``MeshAsset`` with
/// ``init(primitives:materials:warnings:)`` and plug into the MVR importer.
public struct MeshAsset: Sendable {
    public enum ReadError: Error, Equatable, Sendable, CustomStringConvertible {
        case malformed(String)
        case unsupported(String)

        public var description: String {
            switch self {
            case .malformed(let s): "invalid glTF: \(s)"
            case .unsupported(let s): "unsupported glTF feature: \(s)"
            }
        }
    }

    /// A primitive with its node's world transform baked in (file space).
    public struct Primitive: Sendable {
        public init(positions: [SIMD3<Double>], normals: [SIMD3<Double>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32],
                    material: Int? = nil, vertexSharingKey: String? = nil) {
            self.positions = positions; self.normals = normals; self.uvs = uvs; self.indices = indices; self.material = material
            self.vertexSharingKey = vertexSharingKey
        }

        public var positions: [SIMD3<Double>]
        /// Empty, or one per position.
        public var normals: [SIMD3<Double>]
        /// Empty, or one per position. First UV set, as stored in glTF: origin at the top-left of
        /// the image, v pointing down (not flipped).
        public var uvs: [SIMD2<Float>]
        /// Triangle list.
        public var indices: [UInt32]
        /// Index into ``MeshAsset/materials``, if any.
        public var material: Int?
        /// Primitives with the same key share one vertex array (glTF primitives of one placed mesh
        /// that use the same POSITION, NORMAL and TEXCOORD_0 accessors, as the VisionStage GLB
        /// writer produces for a mesh with several material slots). ``bakedMesh(id:name:conversion:recentreThreshold:source:)``
        /// stores those vertices once. Nil: never shared.
        public var vertexSharingKey: String?
    }

    public struct Material: Sendable, Equatable {
        public init(name: String, baseColor: StageColor = .gray, metallic: Double = 0, roughness: Double = 0.5, hasTextures: Bool = false,
                    emissive: StageColor? = nil) {
            self.name = name; self.baseColor = baseColor; self.metallic = metallic; self.roughness = roughness; self.hasTextures = hasTextures
            self.emissive = emissive
        }

        public var name: String
        public var baseColor: StageColor
        public var metallic: Double
        public var roughness: Double
        public var hasTextures: Bool
        /// `emissiveFactor` when it is not black.
        public var emissive: StageColor?
    }

    public private(set) var primitives: [Primitive] = []
    public private(set) var materials: [Material] = []
    /// Things that were dropped or approximated, for the import report.
    public private(set) var warnings: [String] = []
    /// The document identity a VisionStage export stored in the file (`asset.extras.visionstage`),
    /// so a re-import keeps the mesh and material IDs. Nil for files from other applications.
    public private(set) var visionStage: GLBVisionStageInfo?

    public init(primitives: [Primitive], materials: [Material] = [], warnings: [String] = []) {
        self.primitives = primitives; self.materials = materials; self.warnings = warnings
    }

    public var triangleCount: Int { primitives.reduce(0) { $0 + $1.indices.count / 3 } }
    public var vertexCount: Int { primitives.reduce(0) { $0 + $1.positions.count } }

    /// Reads a `.glb` (binary) or `.gltf` (JSON) file. `resolve` returns the bytes of a relative URI
    /// (external `.bin` buffers); it is not called for `data:` URIs or the GLB binary chunk.
    public init(gltf data: Data, resolve: (String) throws -> Data = { throw ReadError.malformed("external file \($0) not available") }) throws {
        let (json, bin) = try Self.split(data)
        let doc: JSONDocument
        do {
            doc = try JSONDecoder().decode(JSONDocument.self, from: json)
        } catch {
            throw ReadError.malformed("the JSON part cannot be read (\(error))")
        }
        guard let version = doc.asset?.version, version.hasPrefix("2") else {
            throw ReadError.unsupported("glTF version \(doc.asset?.version ?? "unknown") (only 2.x)")
        }
        if let required = doc.extensionsRequired, !required.isEmpty {
            throw ReadError.unsupported("required extensions \(required.joined(separator: ", "))")
        }
        // The reader must not outlive this call (it holds the non-escaping `resolve`).
        let loaded = try withoutActuallyEscaping(resolve) { resolve -> (primitives: [Primitive], warnings: [String]) in
            var reader = Reader(doc: doc, bin: bin, resolve: resolve)
            try reader.load()
            return (reader.primitives, reader.warnings)
        }
        primitives = loaded.primitives
        warnings = loaded.warnings
        visionStage = doc.asset?.visionStage?.info
        materials = (doc.materials ?? []).enumerated().map { i, m in
            let f = m.pbrMetallicRoughness?.baseColorFactor ?? [1, 1, 1, 1]
            let c = f.count == 4 ? f : [1, 1, 1, 1]
            let textured = m.pbrMetallicRoughness?.baseColorTexture != nil || m.normalTexture != nil
            let e = m.emissiveFactor.flatMap { $0.count == 3 && $0 != [0, 0, 0] ? StageColor(red: $0[0], green: $0[1], blue: $0[2]) : nil }
            return Material(name: m.name ?? "Material \(i)", baseColor: StageColor(red: c[0], green: c[1], blue: c[2], alpha: c[3]),
                            metallic: m.pbrMetallicRoughness?.metallicFactor ?? 1,
                            roughness: m.pbrMetallicRoughness?.roughnessFactor ?? 1, hasTextures: textured, emissive: e)
        }
        if materials.contains(where: \.hasTextures) { warnings.append("textures are not imported; base colours are kept") }
    }

    /// One mesh of every primitive (one part per primitive), converted with `conversion` and
    /// packed around its centre when that is farther than `recentreThreshold` metres from the
    /// origin. Returns the mesh, the offset to add to whatever places it, and for each material slot
    /// the glTF material index.
    ///
    /// Normals and UVs are kept only if every primitive has them (a mesh has all or none).
    public func bakedMesh(id: MeshID, name: String, conversion: CoordinateConversion,
                          recentreThreshold: Double? = nil, source: StageMesh.Source? = nil)
        -> (mesh: StageMesh, offset: SIMD3<Double>, slotMaterials: [Int?]) {
        var positions: [SIMD3<Double>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var parts: [StageMesh.Part] = []
        var slotMaterials: [Int?] = []
        let keepNormals = !primitives.isEmpty && primitives.allSatisfy { !$0.normals.isEmpty }
        let keepUVs = !primitives.isEmpty && primitives.allSatisfy { !$0.uvs.isEmpty }
        var sharedBases: [String: (base: UInt32, count: Int)] = [:]
        for p in primitives {
            let base: UInt32
            if let key = p.vertexSharingKey, let shared = sharedBases[key], shared.count == p.positions.count {
                base = shared.base
            } else {
                base = UInt32(positions.count)
                if let key = p.vertexSharingKey { sharedBases[key] = (base, p.positions.count) }
                positions += p.positions.map(conversion.point)
                if keepNormals { normals += p.normals.map { SIMD3<Float>(Self.unitLength(conversion.rotation * $0)) } }
                if keepUVs { uvs += p.uvs }
            }
            let slot: Int
            if let i = slotMaterials.firstIndex(where: { $0 == p.material }) { slot = i } else { slot = slotMaterials.count; slotMaterials.append(p.material) }
            let indices = p.indices.map { $0 + base }
            if let i = parts.firstIndex(where: { $0.materialSlot == slot }) { parts[i].indices += indices } else {
                parts.append(StageMesh.Part(materialSlot: slot, indices: indices))
            }
        }
        let packed = MeshRecentring.pack(positions, threshold: recentreThreshold ?? .infinity)
        let mesh = StageMesh(id: id, name: name, positions: packed.positions, normals: normals, uvs: uvs, parts: parts, source: source)
        return (mesh, packed.offset, slotMaterials)
    }

    /// `v` scaled to unit length, unless it already is within 1e-6 (or is zero): normals that are
    /// already unit length are kept bit for bit, so a mesh written by VisionStage reads back equal.
    static func unitLength(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let l = simd_length(v)
        return l == 0 || abs(l - 1) <= 1e-6 ? v : v / l
    }

    // MARK: Container

    /// Splits a GLB into its JSON and BIN chunks, or returns a `.gltf` JSON as is.
    static func split(_ data: Data) throws -> (json: Data, bin: Data?) {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count >= 4, bytes[0] == 0x67, bytes[1] == 0x6C, bytes[2] == 0x54, bytes[3] == 0x46 else {
            // Not "glTF": treat as JSON if it starts like JSON.
            let first = data.first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) }
            guard first == UInt8(ascii: "{") else { throw ReadError.malformed("neither a GLB nor a glTF JSON file") }
            return (data, nil)
        }
        guard data.count >= 20 else { throw ReadError.malformed("GLB header truncated") }
        let version = data.u32LE(at: 4)
        guard version == 2 else { throw ReadError.unsupported("GLB container version \(version)") }
        let total = min(Int(data.u32LE(at: 8)), data.count)
        var offset = 12
        var json: Data?
        var bin: Data?
        while offset + 8 <= total {
            let length = Int(data.u32LE(at: offset))
            let type = data.u32LE(at: offset + 4)
            let start = offset + 8
            guard length >= 0, start + length <= total else { throw ReadError.malformed("GLB chunk runs past the end of the file") }
            let chunk = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + length))
            if type == 0x4E4F_534A, json == nil { json = chunk }
            if type == 0x004E_4942, bin == nil { bin = chunk }
            offset = start + ((length + 3) & ~3)
        }
        guard let json else { throw ReadError.malformed("GLB has no JSON chunk") }
        return (json, bin)
    }

    // MARK: JSON model (lenient: everything optional)

    struct JSONDocument: Decodable {
        struct Asset: Decodable {
            var version: String?
            var visionStage: VisionStageExtras?

            private enum CodingKeys: String, CodingKey { case version, extras }
            private struct Extras: Decodable { var visionstage: VisionStageExtras? }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                version = try? c.decodeIfPresent(String.self, forKey: .version)
                // Other applications' extras can be anything: never fail the file over them.
                visionStage = (try? c.decodeIfPresent(Extras.self, forKey: .extras))??.visionstage
            }
        }
        /// `asset.extras.visionstage`, written by ``GLBWriter``.
        struct VisionStageExtras: Decodable {
            struct Source: Decodable { var fileName: String; var contentHash: String? }
            var mesh: String?
            var name: String?
            var source: Source?
            var materials: [String?]?

            var info: GLBVisionStageInfo {
                GLBVisionStageInfo(meshID: mesh.flatMap(MeshID.init(uuidString:)), name: name,
                                   source: source.map { StageMesh.Source(fileName: $0.fileName, contentHash: $0.contentHash) },
                                   materials: (materials ?? []).map { $0.flatMap(MaterialID.init(uuidString:)) })
            }
        }
        struct Scene: Decodable { var nodes: [Int]? }
        struct Node: Decodable {
            var children: [Int]?
            var mesh: Int?
            var matrix: [Double]?
            var translation: [Double]?
            var rotation: [Double]?
            var scale: [Double]?
        }
        struct Mesh: Decodable { var primitives: [Primitive]? }
        struct Primitive: Decodable {
            var attributes: [String: Int]?
            var indices: Int?
            var material: Int?
            var mode: Int?
            var targets: [[String: Int]]?
        }
        struct Accessor: Decodable {
            var bufferView: Int?
            var byteOffset: Int?
            var componentType: Int
            var normalized: Bool?
            var count: Int
            var type: String
            var sparse: Sparse?
            struct Sparse: Decodable { var count: Int? }
        }
        struct BufferView: Decodable {
            var buffer: Int
            var byteOffset: Int?
            var byteLength: Int
            var byteStride: Int?
        }
        struct Buffer: Decodable {
            var uri: String?
            var byteLength: Int?
        }
        struct Material: Decodable {
            struct PBR: Decodable {
                var baseColorFactor: [Double]?
                var metallicFactor: Double?
                var roughnessFactor: Double?
                var baseColorTexture: TextureRef?
            }
            struct TextureRef: Decodable { var index: Int? }
            var name: String?
            var pbrMetallicRoughness: PBR?
            var normalTexture: TextureRef?
            var emissiveFactor: [Double]?
        }

        var asset: Asset?
        var scene: Int?
        var scenes: [Scene]?
        var nodes: [Node]?
        var meshes: [Mesh]?
        var accessors: [Accessor]?
        var bufferViews: [BufferView]?
        var buffers: [Buffer]?
        var materials: [Material]?
        var extensionsRequired: [String]?
        var skins: [AnyDecodable]?
        var animations: [AnyDecodable]?
    }

    struct AnyDecodable: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    // MARK: Reading

    private struct Reader {
        let doc: JSONDocument
        let bin: Data?
        let resolve: (String) throws -> Data
        var buffers: [Int: Data] = [:]
        var primitives: [Primitive] = []
        var warnings: [String] = []
        /// Mesh index → primitives in mesh space, so a mesh used by several nodes is decoded once.
        var meshCache: [Int: [Primitive]] = [:]
        /// Counts placed meshes, so vertex sharing never spans two placements of one mesh.
        var placements = 0

        init(doc: JSONDocument, bin: Data?, resolve: @escaping (String) throws -> Data) {
            self.doc = doc; self.bin = bin; self.resolve = resolve
        }

        mutating func load() throws {
            let nodes = doc.nodes ?? []
            var roots: [Int]
            if let scenes = doc.scenes, !scenes.isEmpty {
                let index = doc.scene ?? 0
                guard scenes.indices.contains(index) else { throw ReadError.malformed("scene \(index) does not exist") }
                roots = scenes[index].nodes ?? []
            } else {
                // No scene: every node that is nobody's child.
                let children = Set(nodes.flatMap { $0.children ?? [] })
                roots = nodes.indices.filter { !children.contains($0) }
            }
            if nodes.isEmpty, let meshes = doc.meshes, !meshes.isEmpty {
                // Meshes without nodes: place each at the origin.
                for m in meshes.indices { try place(mesh: m, transform: matrix_identity_double4x4) }
                roots = []
            }
            var visited = Set<Int>()
            for root in roots { try visit(root, parent: matrix_identity_double4x4, nodes: nodes, visited: &visited, depth: 0) }
            if (doc.skins?.isEmpty == false) { warnings.append("skins are ignored (the bind pose is used)") }
            if (doc.animations?.isEmpty == false) { warnings.append("animations are ignored") }
        }

        mutating func visit(_ index: Int, parent: simd_double4x4, nodes: [JSONDocument.Node], visited: inout Set<Int>, depth: Int) throws {
            guard nodes.indices.contains(index) else { throw ReadError.malformed("node \(index) does not exist") }
            guard depth < 256, visited.insert(index).inserted else { throw ReadError.malformed("node \(index) is part of a cycle") }
            let node = nodes[index]
            let world = parent * Self.localMatrix(node)
            if let mesh = node.mesh { try place(mesh: mesh, transform: world) }
            for child in node.children ?? [] { try visit(child, parent: world, nodes: nodes, visited: &visited, depth: depth + 1) }
        }

        static func localMatrix(_ node: JSONDocument.Node) -> simd_double4x4 {
            if let m = node.matrix, m.count == 16 {
                return simd_double4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                                SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
            }
            let t = node.translation.flatMap { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } ?? .zero
            let r = node.rotation.flatMap { $0.count == 4 ? simd_quatd(ix: $0[0], iy: $0[1], iz: $0[2], r: $0[3]) : nil }
                ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
            let s = node.scale.flatMap { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } ?? SIMD3(repeating: 1)
            return StageTransform(translation: t, rotation: r.length > 0 ? r.normalized : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), scale: s).matrix
        }

        mutating func place(mesh index: Int, transform: simd_double4x4) throws {
            let local: [Primitive]
            if let cached = meshCache[index] { local = cached } else {
                local = try decode(mesh: index)
                meshCache[index] = local
            }
            let linear = simd_double3x3(transform.columns.0.xyz, transform.columns.1.xyz, transform.columns.2.xyz)
            let normalMatrix = linear.determinant != 0 ? linear.inverse.transpose : linear
            let flip = linear.determinant < 0
            placements += 1
            for var p in local {
                p.positions = p.positions.map { (transform * SIMD4($0, 1)).xyz }
                p.normals = p.normals.map { MeshAsset.unitLength(normalMatrix * $0) }
                p.vertexSharingKey = p.vertexSharingKey.map { "\(placements):\($0)" }
                if flip {
                    for t in stride(from: 0, to: p.indices.count - 2, by: 3) { p.indices.swapAt(t + 1, t + 2) }
                }
                primitives.append(p)
            }
        }

        mutating func decode(mesh index: Int) throws -> [Primitive] {
            guard let meshes = doc.meshes, meshes.indices.contains(index) else { throw ReadError.malformed("mesh \(index) does not exist") }
            var out: [Primitive] = []
            for (pi, prim) in (meshes[index].primitives ?? []).enumerated() {
                let mode = prim.mode ?? 4
                guard (4...6).contains(mode) else {
                    warnings.append("mesh \(index) primitive \(pi): points/lines (mode \(mode)) are not imported")
                    continue
                }
                if prim.targets?.isEmpty == false { warnings.append("morph targets are ignored") }
                guard let posAccessor = prim.attributes?["POSITION"] else {
                    warnings.append("mesh \(index) primitive \(pi) has no positions")
                    continue
                }
                let p = try readVectors(posAccessor, width: 3)
                let positions = (0..<p.count).map { SIMD3(p.values[$0 * 3], p.values[$0 * 3 + 1], p.values[$0 * 3 + 2]) }
                var normals: [SIMD3<Double>] = []
                if let n = prim.attributes?["NORMAL"] {
                    let v = try readVectors(n, width: 3)
                    if v.count == positions.count {
                        normals = (0..<v.count).map { SIMD3(v.values[$0 * 3], v.values[$0 * 3 + 1], v.values[$0 * 3 + 2]) }
                    } else { warnings.append("normal count mismatch; normals dropped") }
                }
                var uvs: [SIMD2<Float>] = []
                if let t = prim.attributes?["TEXCOORD_0"] {
                    let v = try readVectors(t, width: 2)
                    if v.count == positions.count { uvs = (0..<v.count).map { SIMD2<Float>(Float(v.values[$0 * 2]), Float(v.values[$0 * 2 + 1])) } }
                }
                var indices: [UInt32]
                if let ia = prim.indices {
                    let v = try readVectors(ia, width: 1)
                    let limit = Double(positions.count)
                    guard v.values.allSatisfy({ $0 >= 0 && $0 < limit }) else { throw ReadError.malformed("mesh \(index) has an index out of range") }
                    indices = v.values.map { UInt32($0) }
                } else {
                    indices = (0..<UInt32(positions.count)).map { $0 }
                }
                indices = Self.triangulate(indices, mode: mode)
                // Same accessors → same vertices (only when nothing was dropped above).
                let sharable = (prim.attributes?["NORMAL"] == nil || !normals.isEmpty) && (prim.attributes?["TEXCOORD_0"] == nil || !uvs.isEmpty)
                let key = sharable ? "\(index)/\(posAccessor)/\(prim.attributes?["NORMAL"] ?? -1)/\(prim.attributes?["TEXCOORD_0"] ?? -1)" : nil
                out.append(Primitive(positions: positions, normals: normals, uvs: uvs, indices: indices, material: prim.material,
                                     vertexSharingKey: key))
            }
            return out
        }

        static func triangulate(_ i: [UInt32], mode: Int) -> [UInt32] {
            switch mode {
            case 5: // strip
                guard i.count >= 3 else { return [] }
                var out: [UInt32] = []
                for k in 0..<(i.count - 2) {
                    if k % 2 == 0 { out += [i[k], i[k + 1], i[k + 2]] } else { out += [i[k + 1], i[k], i[k + 2]] }
                }
                return out
            case 6: // fan
                guard i.count >= 3 else { return [] }
                var out: [UInt32] = []
                for k in 1..<(i.count - 1) { out += [i[0], i[k], i[k + 1]] }
                return out
            default:
                return Array(i.prefix(i.count - i.count % 3))
            }
        }

        mutating func buffer(_ index: Int) throws -> Data {
            if let b = buffers[index] { return b }
            guard let list = doc.buffers, list.indices.contains(index) else { throw ReadError.malformed("buffer \(index) does not exist") }
            let data: Data
            if let uri = list[index].uri {
                if uri.hasPrefix("data:") {
                    guard let comma = uri.firstIndex(of: ","), uri[..<comma].hasSuffix(";base64"),
                          let d = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else {
                        throw ReadError.malformed("buffer \(index) has an unreadable data URI")
                    }
                    data = d
                } else {
                    let path = uri.removingPercentEncoding ?? uri
                    guard !path.contains(".."), !path.hasPrefix("/") else { throw ReadError.unsupported("buffer URI outside the archive: \(uri)") }
                    data = try resolve(path)
                }
            } else {
                guard index == 0, let bin else { throw ReadError.malformed("buffer \(index) has no data") }
                data = bin
            }
            if let declared = list[index].byteLength, declared > data.count { throw ReadError.malformed("buffer \(index) is shorter than declared") }
            buffers[index] = data
            return data
        }

        /// Reads an accessor as `count` vectors of `width` doubles, flattened (`count × width` values;
        /// normalized integers mapped to 0…1 / −1…1). Every offset is checked without overflow.
        mutating func readVectors(_ index: Int, width: Int) throws -> (values: [Double], count: Int) {
            guard let accessors = doc.accessors, accessors.indices.contains(index) else { throw ReadError.malformed("accessor \(index) does not exist") }
            let a = accessors[index]
            let components: Int
            switch a.type {
            case "SCALAR": components = 1
            case "VEC2": components = 2
            case "VEC3": components = 3
            case "VEC4": components = 4
            default: throw ReadError.unsupported("accessor type \(a.type)")
            }
            guard components >= width else { throw ReadError.malformed("accessor \(index) has \(components) components, needs \(width)") }
            if a.sparse != nil { throw ReadError.unsupported("sparse accessors") }
            let size: Int
            switch a.componentType {
            case 5120, 5121: size = 1
            case 5122, 5123: size = 2
            case 5125, 5126: size = 4
            default: throw ReadError.malformed("accessor \(index) component type \(a.componentType)")
            }
            guard a.count >= 0 else { throw ReadError.malformed("accessor \(index) count \(a.count)") }
            guard let viewIndex = a.bufferView else {
                // All zeros by definition; only plausible for small accessors.
                guard a.count <= 1_000_000 else { throw ReadError.malformed("accessor \(index) has no data but \(a.count) elements") }
                return (Array(repeating: 0, count: a.count * width), a.count)
            }
            guard let views = doc.bufferViews, views.indices.contains(viewIndex) else { throw ReadError.malformed("buffer view \(viewIndex) does not exist") }
            let view = views[viewIndex]
            let data = try buffer(view.buffer)
            let elementSize = size * components
            let stride = view.byteStride ?? 0 > 0 ? view.byteStride! : elementSize
            let viewStart = view.byteOffset ?? 0
            let accessorOffset = a.byteOffset ?? 0
            // Bounds, each compared before any addition can overflow.
            guard viewStart >= 0, view.byteLength >= 0, viewStart <= data.count, view.byteLength <= data.count - viewStart else {
                throw ReadError.malformed("buffer view \(viewIndex) lies outside its buffer")
            }
            guard stride >= elementSize, stride <= 252 || stride == elementSize else {
                throw ReadError.malformed("buffer view \(viewIndex) has an invalid byte stride \(stride)")
            }
            guard accessorOffset >= 0, accessorOffset <= view.byteLength else {
                throw ReadError.malformed("accessor \(index) starts outside its buffer view")
            }
            if a.count > 0 {
                let available = view.byteLength - accessorOffset
                guard available >= elementSize, (a.count - 1) <= (available - elementSize) / stride else {
                    throw ReadError.malformed("accessor \(index) lies outside its buffer view")
                }
            }
            let start = viewStart + accessorOffset
            let normalized = a.normalized ?? false
            let type = a.componentType
            var out = [Double](repeating: 0, count: a.count * width)
            out.withUnsafeMutableBufferPointer { dst in
                data.withUnsafeBytes { raw in
                    let base = raw.baseAddress!
                    for e in 0..<a.count {
                        let element = base + start + e * stride
                        for c in 0..<width {
                            dst[e * width + c] = Self.component(element + c * size, type: type, normalized: normalized)
                        }
                    }
                }
            }
            return (out, a.count)
        }

        static func component(_ p: UnsafeRawPointer, type: Int, normalized: Bool) -> Double {
            switch type {
            case 5120:
                let v = Double(p.loadUnaligned(as: Int8.self))
                return normalized ? max(v / 127, -1) : v
            case 5121:
                let v = Double(p.loadUnaligned(as: UInt8.self))
                return normalized ? v / 255 : v
            case 5122:
                let v = Double(Int16(littleEndian: p.loadUnaligned(as: Int16.self)))
                return normalized ? max(v / 32767, -1) : v
            case 5123:
                let v = Double(UInt16(littleEndian: p.loadUnaligned(as: UInt16.self)))
                return normalized ? v / 65535 : v
            case 5125:
                return Double(UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)))
            default:
                return Double(Float(bitPattern: UInt32(littleEndian: p.loadUnaligned(as: UInt32.self))))
            }
        }
    }
}

extension Data {
    fileprivate func u32LE(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
}

extension SIMD4 where Scalar == Double {
    fileprivate var xyz: SIMD3<Double> { SIMD3(x, y, z) }
}
