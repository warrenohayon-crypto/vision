import CoreGraphics
import Foundation
import ModelIO
import simd
import VisionStageInterchange

/// Loads USD (`.usd`, `.usda`, `.usdc`, `.usdz`), OBJ, STL and PLY with Apple's Model I/O. I-06.
///
/// Units and axes (R-03 §4), because Model I/O applies neither:
/// - **USD:** `metersPerUnit` and `upAxis` are read from the root layer by
///   ``USDLayerMetadata`` (text or binary crate, also inside USDZ). Unauthored `metersPerUnit`
///   falls back to USD's own default, centimetres, and the report warns.
/// - **OBJ, PLY:** no units in the format; assumed metres, Y up.
/// - **STL:** no units; assumed millimetres, Z up (the CAD and 3D-printing convention).
///
/// Model I/O merges an OBJ's objects into one mesh with one part per material, and loads STL
/// unwelded (three vertices per triangle). Vertex colours (PLY, USD `displayColor`) are averaged
/// into the base colour when the material has none.
public struct ModelIOSceneLoader: MeshSceneLoader {
    public init() {}

    public var formats: [InterchangeFormat] { [.usdz, .usd, .obj, .stl, .ply] }

    public func loadScene(data: Data, fileName: String, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
        // Model I/O reads from URLs only, and needs the right extension.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VSModelIO-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var name = (fileName as NSString).lastPathComponent
        if !format.matchesExtension(of: name) { name += "." + (format.preferredExtension ?? "bin") }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        var scene = try load(url: url, data: data, format: format)
        if format.id == InterchangeFormat.obj.id, String(decoding: data.prefix(64 * 1024), as: UTF8.self).contains("mtllib") {
            scene.report.lost("material file", message: "Loaded from memory, so the OBJ's .mtl file was not available.")
        }
        return scene
    }

    public func loadScene(at url: URL, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return try load(url: url, data: data, format: format)
    }

    // MARK: - Loading

    private func load(url: URL, data: Data, format: InterchangeFormat) throws -> ImportedScene {
        let fileName = url.lastPathComponent
        guard MDLAsset.canImportFileExtension(url.pathExtension.lowercased()) else {
            throw InterchangeError.unsupported("Model I/O on this device cannot read .\(url.pathExtension) files.")
        }
        var loadError: NSError?
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil, preserveTopology: false, error: &loadError)
        if let loadError {
            throw InterchangeError.malformed(fileName: fileName, reason: loadError.localizedDescription)
        }
        var builder = Builder(fileName: fileName, formatID: format.id)
        for i in 0..<asset.count {
            if let node = builder.node(asset.object(at: i)) { builder.scene.roots.append(node) }
        }
        if builder.scene.meshes.isEmpty {
            throw InterchangeError.malformed(fileName: fileName, reason: "no triangle meshes found (point clouds and empty files are not supported)")
        }
        applySpace(to: &builder.scene, data: data, format: format, asset: asset)
        return builder.scene
    }

    private func applySpace(to scene: inout ImportedScene, data: Data, format: InterchangeFormat, asset: MDLAsset) {
        switch format.id {
        case InterchangeFormat.usd.id, InterchangeFormat.usdz.id:
            let meta = USDLayerMetadata.read(data: data)
            scene.fallbackSpace = SourceSpace(unit: .centimetre, upAxis: .y)
            if let mpu = meta.metersPerUnit {
                scene.fileUnit = LinearUnit.fromMetresPerUnit(mpu)
                if scene.fileUnit == nil {
                    scene.report.note("The USD file's metersPerUnit (\(mpu)) is not a usable unit; it was ignored.", severity: .warning)
                }
            } else if meta.readable {
                scene.report.note("The USD file does not set metersPerUnit; USD then means centimetres.", severity: .warning)
            } else {
                scene.report.note("The USD layer's metadata could not be read; units are unknown.", severity: .warning)
            }
            if let axis = meta.upAxis {
                scene.fileUpAxis = axis
            } else if !meta.readable {
                // Model I/O does report the stage's up-axis (it does not rotate anything).
                let up = asset.upAxis
                scene.fileUpAxis = abs(up.z) > abs(up.y) ? .z : .y
            }
        case InterchangeFormat.stl.id:
            scene.fallbackSpace = SourceSpace(unit: .millimetre, upAxis: .z)
        default:
            scene.fallbackSpace = SourceSpace(unit: .metre, upAxis: .y)
        }
    }

    /// Walks Model I/O objects (not `Sendable`, so kept inside one synchronous call).
    private struct Builder {
        var scene: ImportedScene
        var materialIndex: [ObjectIdentifier: Int] = [:]

        init(fileName: String, formatID: String) {
            scene = ImportedScene(report: ImportReport(formatID: formatID, sourceName: fileName))
        }

        mutating func node(_ object: MDLObject) -> ImportedScene.Node? {
            if object is MDLCamera { scene.report.lost("camera", source: object.path); return nil }
            if object is MDLLight { scene.report.lost("light", source: object.path); return nil }
            var node = ImportedScene.Node(name: object.name)
            if let m = object.transform?.matrix { node.transform = MatrixConversion.double(m) }
            if let mesh = object as? MDLMesh, let index = self.mesh(mesh) { node.meshes.append(index) }
            for child in object.children.objects {
                if let c = self.node(child) { node.children.append(c) }
            }
            return node   // empty transforms are kept: they may be placeholders the user wants
        }

        mutating func mesh(_ mesh: MDLMesh) -> Int? {
            let count = mesh.vertexCount
            guard count > 0 else { return nil }
            let positions = attribute(mesh, MDLVertexAttributePosition, count: count, as: SIMD3<Float>.self, format: .float3)
            guard let positions else {
                scene.report.lost("mesh", message: "\(mesh.name): no vertex positions", source: mesh.path)
                return nil
            }
            let normals = attribute(mesh, MDLVertexAttributeNormal, count: count, as: SIMD3<Float>.self, format: .float3) ?? []
            let uvs = attribute(mesh, MDLVertexAttributeTextureCoordinate, count: count, as: SIMD2<Float>.self, format: .float2) ?? []
            let colors = attribute(mesh, MDLVertexAttributeColor, count: count, as: SIMD4<Float>.self, format: .float4)

            var parts: [ImportedScene.Mesh.Part] = []
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                guard submesh.geometryType == .triangles else {
                    scene.report.lost("primitive", message: "\(mesh.name): \(Self.describe(submesh.geometryType)) are not supported", source: mesh.path)
                    continue
                }
                let buffer = submesh.indexBuffer(asIndexType: .uInt32)
                let map = buffer.map()
                let n = submesh.indexCount
                let indices = Array(UnsafeBufferPointer(start: map.bytes.assumingMemoryBound(to: UInt32.self), count: n))
                parts.append(ImportedScene.Mesh.Part(material: material(submesh.material, mesh: mesh, vertexColors: colors), indices: indices))
            }
            guard !parts.isEmpty else { return nil }
            scene.meshes.append(ImportedScene.Mesh(name: mesh.name, positions: positions,
                                                   normals: normals.count == count ? normals : [],
                                                   uvs: uvs.count == count ? uvs : [], parts: parts))
            return scene.meshes.count - 1
        }

        private func attribute<T>(_ mesh: MDLMesh, _ name: String, count: Int, as: T.Type, format: MDLVertexFormat) -> [T]? {
            guard let data = mesh.vertexAttributeData(forAttributeNamed: name, as: format) else { return nil }
            let stride = data.stride
            var out: [T] = []
            out.reserveCapacity(count)
            let base = UnsafeRawPointer(data.dataStart)
            for i in 0..<count {
                out.append(base.advanced(by: i * stride).loadUnaligned(as: T.self))
            }
            return out
        }

        private mutating func material(_ source: MDLMaterial?, mesh: MDLMesh, vertexColors: [SIMD4<Float>]?) -> Int? {
            var color: SIMD4<Double>? = nil
            var texture: String? = nil
            if let p = source?.property(with: .baseColor) {
                switch p.type {
                case .color: color = p.color.flatMap(Self.rgba)
                case .float3: color = SIMD4(SIMD3<Double>(p.float3Value), 1)
                case .float4: color = SIMD4<Double>(p.float4Value)
                case .string: texture = p.stringValue
                case .URL: texture = p.urlValue?.lastPathComponent
                case .texture: texture = p.stringValue ?? p.urlValue?.lastPathComponent ?? "embedded texture"
                default: break
                }
            }
            // A white or missing colour with vertex colours: the vertex colours are the look (PLY, USD displayColor).
            if let vertexColors, !vertexColors.isEmpty, texture == nil, color == nil || color == SIMD4(1, 1, 1, 1) {
                let sum = vertexColors.reduce(SIMD4<Float>.zero, +) / Float(vertexColors.count)
                scene.report.approximated("vertex colours", message: "\(mesh.name): vertex colours averaged into one base colour", source: mesh.path)
                scene.materials.append(ImportedScene.Material(name: "\(mesh.name) colour", baseColor: SIMD4(Double(sum.x), Double(sum.y), Double(sum.z), 1)))
                return scene.materials.count - 1
            }
            guard let source else { return nil }
            let key = ObjectIdentifier(source)
            if let i = materialIndex[key] { return i }
            var m = ImportedScene.Material(name: source.name)
            if let color { m.baseColor = color }
            if let texture {
                m.baseColorTexture = texture
                scene.report.approximated("texture", message: "Texture \(texture) is referenced but not imported", source: mesh.path)
            }
            if let p = source.property(with: .metallic), p.type == .float { m.metallic = Double(p.floatValue) }
            if let p = source.property(with: .roughness), p.type == .float { m.roughness = Double(p.floatValue) }
            scene.materials.append(m)
            materialIndex[key] = scene.materials.count - 1
            return scene.materials.count - 1
        }

        static func rgba(_ color: CGColor) -> SIMD4<Double>? {
            // Components as stored (Model I/O hands out device RGB); grey colours have two.
            guard let c = color.components else { return nil }
            if c.count == 2 { return SIMD4(Double(c[0]), Double(c[0]), Double(c[0]), Double(c[1])) }
            guard c.count >= 3 else { return nil }
            return SIMD4(Double(c[0]), Double(c[1]), Double(c[2]), c.count > 3 ? Double(c[3]) : 1)
        }

        static func describe(_ type: MDLGeometryType) -> String {
            switch type {
            case .points: "points"
            case .lines: "lines"
            case .triangleStrips: "triangle strips"
            case .quads: "quads"
            case .variableTopology: "polygons"
            default: "primitives"
            }
        }
    }
}
