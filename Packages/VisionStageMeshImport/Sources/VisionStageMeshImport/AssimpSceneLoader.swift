#if VS_HAS_ASSIMP
import CAssimp
import Foundation
import simd
import VisionStageInterchange

/// Loads FBX, 3DS and COLLADA through a trimmed Assimp 6.0.6 build (only those three
/// importers, no exporters; `scripts/build-assimp.sh`). I-06.
///
/// Units and axes are decided here, not by Assimp, so that the user's overrides always mean
/// "the file's unit" (Assimp's own unit and axis corrections are switched off):
/// - **FBX:** `UnitScaleFactor` (centimetres per unit) and `UpAxis`/`UpAxisSign` from the
///   file's global settings, which Assimp reports as metadata.
/// - **COLLADA:** `<unit meter>` and `<up_axis>` from the file's `<asset>` block.
/// - **3DS:** no units; assumed millimetres (as inside MVR), Z up.
///
/// Converted: the node tree, triangle meshes (Assimp splits them per material), normals, the
/// first UV set and base colours. Reported as lost: points and lines, animations, bones,
/// cameras, lights and textures' pixels.
public struct AssimpSceneLoader: MeshSceneLoader {
    public init() {}

    public var formats: [InterchangeFormat] { [.fbx, .threeDS, .dae] }

    /// The Assimp version linked, e.g. `6.0.6`.
    public static var version: String { "\(aiGetVersionMajor()).\(aiGetVersionMinor()).\(aiGetVersionPatch())" }

    public func loadScene(data: Data, fileName: String, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
        try preflight(data, fileName: fileName, format: format)
        let hint = format.preferredExtension ?? ""
        let loader = self
        return try AssimpWatchdog.run(timeLimit: AssimpWatchdog.timeLimit(forByteCount: data.count), fileName: fileName) {
            try loader.withProperties { store in
                let scene = data.withUnsafeBytes { raw in
                    aiImportFileFromMemoryWithProperties(raw.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32(raw.count),
                                                         Self.flags, hint, store)
                }
                return try loader.convert(scene, data: data, fileName: fileName, format: format)
            }
        }
    }

    public func loadScene(at url: URL, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            try AssimpGuard.checkSize(size, fileName: url.lastPathComponent)
        }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        try preflight(data, fileName: url.lastPathComponent, format: format)
        // From the path, so COLLADA and FBX can find external files next to them.
        let loader = self
        let path = url.path, fileName = url.lastPathComponent
        return try AssimpWatchdog.run(timeLimit: AssimpWatchdog.timeLimit(forByteCount: data.count), fileName: fileName) {
            try loader.withProperties { store in
                let scene = aiImportFileExWithProperties(path, Self.flags, nil, store)
                return try loader.convert(scene, data: data, fileName: fileName, format: format)
            }
        }
    }

    /// The size cap, and for COLLADA the checks that keep Assimp's known loops out (``AssimpGuard``).
    private func preflight(_ data: Data, fileName: String, format: InterchangeFormat) throws {
        try AssimpGuard.checkSize(data.count, fileName: fileName)
        // Also COLLADA content under another name, in case Assimp picks its reader by content.
        let looksLikeCOLLADA = data.prefix(4096).range(of: Data("<COLLADA".utf8)) != nil
        guard format.id == InterchangeFormat.dae.id || looksLikeCOLLADA else { return }
        do { try COLLADAPreflight.check(data) } catch let failure as COLLADAPreflight.Failure {
            throw InterchangeError.malformed(fileName: fileName, reason: failure.reason)
        }
    }

    // MARK: - Assimp calls (synchronous; nothing here is shared between threads)

    private static let flags: UInt32 = aiProcess_Triangulate.rawValue | aiProcess_JoinIdenticalVertices.rawValue
        | aiProcess_SortByPType.rawValue | aiProcess_ValidateDataStructure.rawValue

    private func withProperties<T>(_ body: (UnsafeMutablePointer<aiPropertyStore>) throws -> T) rethrows -> T {
        let store = aiCreatePropertyStore()!
        defer { aiReleasePropertyStore(store) }
        // We apply units and axes ourselves (see the type's documentation).
        aiSetImportPropertyInteger(store, "AI_CONFIG_IMPORT_FBX_IGNORE_UP_DIRECTION", 1)
        aiSetImportPropertyInteger(store, "IMPORT_COLLADA_IGNORE_UP_DIRECTION", 1)
        aiSetImportPropertyInteger(store, "IMPORT_COLLADA_IGNORE_UNIT_SIZE", 1)
        return try body(store)
    }

    private func convert(_ imported: UnsafePointer<aiScene>?, data: Data, fileName: String, format: InterchangeFormat) throws -> ImportedScene {
        guard let imported else {
            throw InterchangeError.malformed(fileName: fileName, reason: String(cString: aiGetErrorString()))
        }
        defer { aiReleaseImport(imported) }
        let s = imported.pointee
        var scene = ImportedScene(report: ImportReport(formatID: format.id, sourceName: fileName))
        scene.report.note("Read with Assimp \(Self.version).")
        if s.mFlags & UInt32(AI_SCENE_FLAGS_INCOMPLETE) != 0 {
            scene.report.note("The file has no meshes Assimp could read.", severity: .warning)
        }
        if s.mNumAnimations > 0 { scene.report.lost("animation", count: Int(s.mNumAnimations)) }
        if s.mNumCameras > 0 { scene.report.lost("camera", count: Int(s.mNumCameras)) }
        if s.mNumLights > 0 { scene.report.lost("light", count: Int(s.mNumLights)) }

        for i in 0..<Int(s.mNumMaterials) {
            guard let m = s.mMaterials[i] else { continue }
            scene.materials.append(Self.material(m, report: &scene.report))
        }
        var meshMap: [Int: Int] = [:]
        for i in 0..<Int(s.mNumMeshes) {
            guard let m = s.mMeshes[i]?.pointee else { continue }
            if let converted = Self.mesh(m, materialCount: scene.materials.count, report: &scene.report) {
                meshMap[i] = scene.meshes.count
                scene.meshes.append(converted)
            }
        }
        guard !scene.meshes.isEmpty else {
            throw InterchangeError.malformed(fileName: fileName, reason: "no triangle meshes found")
        }
        if let root = s.mRootNode {
            var rootNode = Self.node(root, meshMap: meshMap, depth: 0)
            if format.id == InterchangeFormat.threeDS.id {
                // Assimp's 3DS importer turns Z-up into Y-up at the root ((x, y, z) → (x, z, −y));
                // undo it so the file's own axes reach the unit and axis handling.
                rootNode.transform = Self.undo3DSRotation * rootNode.transform
            }
            // Assimp's synthetic root ("RootNode", "Scene") adds nothing: import its children.
            if rootNode.meshes.isEmpty, simd_equal(rootNode.transform, matrix_identity_double4x4) {
                scene.roots = rootNode.children
            } else {
                if rootNode.name.isEmpty { rootNode.name = "Root" }
                scene.roots = [rootNode]
            }
        }
        applySpace(to: &scene, metadata: s.mMetaData, data: data, format: format)
        return scene
    }

    private func applySpace(to scene: inout ImportedScene, metadata: UnsafeMutablePointer<aiMetadata>?, data: Data, format: InterchangeFormat) {
        switch format.id {
        case InterchangeFormat.fbx.id:
            scene.fallbackSpace = SourceSpace(unit: .centimetre, upAxis: .y)
            let meta = Self.metadata(metadata)
            if let factor = meta["UnitScaleFactor"], let unit = FBXGlobalSettings.unit(unitScaleFactor: factor) {
                scene.fileUnit = unit
            }
            if let axis = meta["UpAxis"] {
                let sign = meta["UpAxisSign"] ?? 1
                if let up = FBXGlobalSettings.upAxis(axis: Int(axis), sign: Int(sign)) {
                    scene.fileUpAxis = up
                } else {
                    scene.report.note("The FBX file's up axis (axis \(Int(axis)), sign \(Int(sign))) is not Y or Z; check the orientation.", severity: .warning)
                }
            }
            if let coord = meta["CoordAxis"], coord != 0 || (meta["CoordAxisSign"] ?? 1) < 0 {
                scene.report.note("The FBX file uses an unusual right axis; the model may be mirrored or turned.", severity: .warning)
            }
            if let generator = meta.strings["SourceAsset_Generator"], !generator.isEmpty { scene.report.note("Written by \(generator).") }
        case InterchangeFormat.dae.id:
            scene.fallbackSpace = SourceSpace(unit: .metre, upAxis: .y)   // the COLLADA defaults
            let asset = COLLADAAsset.read(data)
            if let metres = asset.metresPerUnit { scene.fileUnit = LinearUnit.fromMetresPerUnit(metres) } else { scene.fileUnit = .metre }
            switch asset.upAxis {
            case "Z_UP": scene.fileUpAxis = .z
            case "X_UP":
                scene.fileUpAxis = .y
                scene.report.note("The COLLADA file is X-up, which is not supported; check the orientation.", severity: .warning)
            default: scene.fileUpAxis = .y
            }
        default:   // 3DS
            scene.fallbackSpace = .threeDSInMVR
        }
    }

    // MARK: Conversion helpers

    /// The inverse of the rotation Assimp's 3DS importer puts on the root node: (x, y, z) → (x, −z, y).
    static let undo3DSRotation = simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, 0, 1)))

    private static func node(_ pointer: UnsafeMutablePointer<aiNode>, meshMap: [Int: Int], depth: Int) -> ImportedScene.Node {
        let n = pointer.pointee
        let t = n.mTransformation   // row-major a1…d4
        var node = ImportedScene.Node(
            name: string(n.mName),
            transform: simd_double4x4(columns: (SIMD4(Double(t.a1), Double(t.b1), Double(t.c1), Double(t.d1)),
                                                SIMD4(Double(t.a2), Double(t.b2), Double(t.c2), Double(t.d2)),
                                                SIMD4(Double(t.a3), Double(t.b3), Double(t.c3), Double(t.d3)),
                                                SIMD4(Double(t.a4), Double(t.b4), Double(t.c4), Double(t.d4)))))
        for i in 0..<Int(n.mNumMeshes) {
            if let m = meshMap[Int(n.mMeshes[i])] { node.meshes.append(m) }
        }
        if depth < 256 {
            for i in 0..<Int(n.mNumChildren) {
                if let c = n.mChildren[i] { node.children.append(Self.node(c, meshMap: meshMap, depth: depth + 1)) }
            }
        }
        return node
    }

    private static func mesh(_ m: aiMesh, materialCount: Int, report: inout ImportReport) -> ImportedScene.Mesh? {
        let name = string(m.mName)
        guard m.mPrimitiveTypes & aiPrimitiveType_TRIANGLE.rawValue != 0 else {
            report.lost("primitive", message: "\(name.isEmpty ? "mesh" : name): points and lines are not supported")
            return nil
        }
        if m.mNumBones > 0 { report.lost("bone", count: Int(m.mNumBones), message: "\(name): skinning ignored (bind pose imported)") }
        let n = Int(m.mNumVertices)
        guard n > 0, let vertices = m.mVertices else { return nil }
        var out = ImportedScene.Mesh(name: name, positions: (0..<n).map { SIMD3(vertices[$0].x, vertices[$0].y, vertices[$0].z) }, parts: [])
        if let normals = m.mNormals { out.normals = (0..<n).map { SIMD3(normals[$0].x, normals[$0].y, normals[$0].z) } }
        if let uv = m.mTextureCoords.0 { out.uvs = (0..<n).map { SIMD2(uv[$0].x, uv[$0].y) } }
        var indices: [UInt32] = []
        indices.reserveCapacity(Int(m.mNumFaces) * 3)
        for f in 0..<Int(m.mNumFaces) {
            let face = m.mFaces[f]
            if face.mNumIndices == 3 { indices += [face.mIndices[0], face.mIndices[1], face.mIndices[2]] }
        }
        let material = Int(m.mMaterialIndex) < materialCount ? Int(m.mMaterialIndex) : nil
        out.parts = [ImportedScene.Mesh.Part(material: material, indices: indices)]
        return out
    }

    private static func material(_ m: UnsafeMutablePointer<aiMaterial>, report: inout ImportReport) -> ImportedScene.Material {
        var name = aiString()
        aiGetMaterialString(m, "?mat.name", 0, 0, &name)
        var out = ImportedScene.Material(name: string(name))
        var c = aiColor4D(r: 0.8, g: 0.8, b: 0.8, a: 1)
        if aiGetMaterialColor(m, "$clr.base", 0, 0, &c) == aiReturn_SUCCESS || aiGetMaterialColor(m, "$clr.diffuse", 0, 0, &c) == aiReturn_SUCCESS {
            out.baseColor = SIMD4(Double(c.r), Double(c.g), Double(c.b), 1)
        }
        var opacity: ai_real = 1
        var count: UInt32 = 1
        if aiGetMaterialFloatArray(m, "$mat.opacity", 0, 0, &opacity, &count) == aiReturn_SUCCESS { out.baseColor.w = Double(opacity) }
        var e = aiColor4D()
        if aiGetMaterialColor(m, "$clr.emissive", 0, 0, &e) == aiReturn_SUCCESS, max(e.r, e.g, e.b) > 0 {
            out.emissiveColor = SIMD3(Double(e.r), Double(e.g), Double(e.b))
        }
        var path = aiString()
        if aiGetMaterialTexture(m, aiTextureType_DIFFUSE, 0, &path, nil, nil, nil, nil, nil, nil) == aiReturn_SUCCESS {
            let file = (string(path) as NSString).lastPathComponent
            out.baseColorTexture = file
            report.approximated("texture", message: "Texture \(file) is referenced but not imported", source: out.name)
        }
        return out
    }

    private struct Metadata {
        var numbers: [String: Double] = [:]
        var strings: [String: String] = [:]
        subscript(key: String) -> Double? { numbers[key] }
    }

    private static func metadata(_ pointer: UnsafeMutablePointer<aiMetadata>?) -> Metadata {
        var out = Metadata()
        guard let md = pointer?.pointee, let keys = md.mKeys, let values = md.mValues else { return out }
        for i in 0..<Int(md.mNumProperties) {
            let key = string(keys[i])
            let entry = values[i]
            guard let data = entry.mData else { continue }
            switch entry.mType {
            case AI_BOOL: out.numbers[key] = data.load(as: Bool.self) ? 1 : 0
            case AI_INT32: out.numbers[key] = Double(data.load(as: Int32.self))
            case AI_UINT64: out.numbers[key] = Double(data.load(as: UInt64.self))
            case AI_FLOAT: out.numbers[key] = Double(data.load(as: Float.self))
            case AI_DOUBLE: out.numbers[key] = data.load(as: Double.self)
            case AI_INT64: out.numbers[key] = Double(data.load(as: Int64.self))
            case AI_UINT32: out.numbers[key] = Double(data.load(as: UInt32.self))
            case AI_AISTRING: out.strings[key] = string(data.load(as: aiString.self))
            default: break
            }
        }
        return out
    }

    private static func string(_ s: aiString) -> String {
        let length = Int(s.length)
        return withUnsafeBytes(of: s.data) { String(decoding: $0.prefix(length), as: UTF8.self) }
    }
}

/// The `<asset>` block of a COLLADA file: `<unit meter="…"/>` and `<up_axis>`.
enum COLLADAAsset {
    static func read(_ data: Data) -> (metresPerUnit: Double?, upAxis: String?) {
        let head = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        guard let start = head.range(of: "<asset"), let end = head.range(of: "</asset>", range: start.upperBound..<head.endIndex) else {
            return (nil, nil)
        }
        let asset = head[start.lowerBound..<end.upperBound]
        var metres: Double?
        if let unit = asset.firstMatch(of: /<unit\b[^>]*\bmeter\s*=\s*"([^"]+)"/), let v = Double(unit.1.trimmingCharacters(in: .whitespaces)), v > 0 {
            metres = v
        }
        let up = asset.firstMatch(of: /<up_axis>\s*([A-Z_]+)\s*<\/up_axis>/).map { String($0.1) }
        return (metres, up)
    }
}
#endif
