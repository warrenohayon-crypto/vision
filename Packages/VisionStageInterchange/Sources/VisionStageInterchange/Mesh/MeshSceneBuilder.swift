import Foundation
import simd
import VisionStageCore

/// Turns an ``ImportedScene`` into document content. I-06.
///
/// - **Space:** decides the source space with ``ImportOptions/resolveSourceSpace(fileUnit:fileUpAxis:fallback:)``
///   (user override, then the file, then the scene's fallback), builds everything in source space
///   and converts once with ``FragmentNormalizer/convert(_:using:)``.
/// - **Hierarchy:** one root group named after the file holds the file's nodes. Nodes become
///   groups; nodes that draw meshes become free-geometry nodes (one geometry item per mesh).
///   A node that both draws meshes and has children becomes a group with an extra
///   `<name> geometry` child, because a group cannot hold geometry.
/// - **IDs:** derived with ``DeterministicID`` from `idKey` and each node's name path (a sibling
///   with a repeated or empty name gets `#n`), so re-importing the same file updates the nodes
///   in place. Meshes and materials are keyed by name and occurrence. Renaming the file, or a
///   node, therefore makes new IDs (see the README's ID-key caveat).
public enum MeshSceneBuilder {
    /// What ``build(_:fileName:format:options:idKey:)`` produced besides the fragment.
    public struct Output: Sendable {
        public var fragment: StageDocument
        public var report: ImportReport
        /// The single root group of the import.
        public var rootID: NodeID
    }

    /// Builds a fragment for a whole-file import.
    ///
    /// - Parameters:
    ///   - fileName: names the root group and the report.
    ///   - idKey: the stable key for this file's IDs; defaults to `["mesh3d", fileName]`.
    public static func build(_ scene: ImportedScene, fileName: String, format: InterchangeFormat,
                             options: ImportOptions, idKey: [String]? = nil) throws -> Output {
        let scene = scene.withUsableNumbers()
        let key = idKey ?? ["mesh3d", fileName]
        var report = ImportReport(formatID: format.id, sourceName: fileName)
        let resolved = options.resolveSourceSpace(fileUnit: scene.fileUnit, fileUpAxis: scene.fileUpAxis, fallback: scene.fallbackSpace)
        report.sourceSpace = resolved
        report.notes += resolved.notes
        report.merge(scene.report)
        for issue in scene.dataIssues {
            throw InterchangeError.malformed(fileName: fileName, reason: issue)
        }

        var fragment = StageDocument()
        var tables = Tables(scene: scene, key: key, fileName: fileName)
        let rootName = (fileName as NSString).deletingPathExtension.isEmpty ? fileName : (fileName as NSString).deletingPathExtension
        let rootID: NodeID = id(key + ["root"])
        try fragment.add(StageNode(id: rootID, name: rootName, kind: .group))
        report.converted("group")

        var usedNames: [String: Int] = [:]
        for node in scene.roots {
            let segment = pathSegment(for: node.name, used: &usedNames)
            try add(node, path: [segment], under: rootID, into: &fragment, tables: &tables, key: key, report: &report)
        }
        for mesh in tables.usedMeshes { fragment.meshes.upsert(mesh) }
        for material in tables.usedMaterials { fragment.materials.upsert(material) }
        report.converted("mesh", count: tables.usedMeshes.count)
        report.converted("material", count: tables.usedMaterials.count)
        let unused = scene.meshes.count - tables.usedMeshes.count
        if unused > 0 { report.note("\(unused) mesh(es) in the file are not placed by any node and were skipped.") }
        report.note("\(scene.triangleCount) triangles in \(scene.meshes.count) mesh(es).")

        try FragmentNormalizer.convert(&fragment, using: resolved.conversion)
        return Output(fragment: fragment, report: report, rootID: rootID)
    }

    /// Adds a scene's meshes and materials to `document` and returns one geometry item per drawn
    /// mesh, with the node hierarchy flattened into the items' transforms, already converted to
    /// model space with `conversion`. For importers that place embedded meshes inside their own
    /// nodes, like MVR `Geometry3D` (pass `SourceSpace.gltf` or `.threeDSInMVR` as the space).
    ///
    /// `idKey` must identify the embedded file (e.g. `["mvr", fileKey, "geometry", "truss.glb"]`);
    /// the same file referenced twice gets the same mesh IDs and is stored once.
    public static func geometryItems(of scene: ImportedScene, into document: inout StageDocument,
                                     conversion: CoordinateConversion, idKey: [String]) -> [GeometryItem] {
        let scene = scene.withUsableNumbers()
        var tables = Tables(scene: scene, key: idKey, fileName: idKey.last ?? "")
        var items: [GeometryItem] = []
        func walk(_ node: ImportedScene.Node, _ parent: simd_double4x4) {
            let world = parent * node.transform
            for m in node.meshes where scene.meshes.indices.contains(m) {
                let ref = tables.reference(for: m)
                items.append(.mesh(ref, transform: conversion.transform(StageTransform(world))))
            }
            node.children.forEach { walk($0, world) }
        }
        scene.roots.forEach { walk($0, matrix_identity_double4x4) }
        for mesh in tables.usedMeshes where !document.meshes.contains(mesh.id) { document.meshes.upsert(conversion.mesh(mesh)) }
        for material in tables.usedMaterials where !document.materials.contains(material.id) { document.materials.upsert(material) }
        return items
    }

    // MARK: - Internals

    private static func id<Tag>(_ components: [String]) -> StageID<Tag> {
        StageID<Tag>(DeterministicID.uuid(name: components.joined(separator: "\u{1F}")))
    }

    /// A path segment for a node: its name, or `#n` for the n-th repeat (and for empty names).
    private static func pathSegment(for name: String, used: inout [String: Int]) -> String {
        let n = used[name, default: 0]
        used[name] = n + 1
        if name.isEmpty { return "#\(n)" }
        return n == 0 ? name : "\(name)#\(n)"
    }

    private static func add(_ node: ImportedScene.Node, path: [String], under parent: NodeID, into fragment: inout StageDocument,
                            tables: inout Tables, key: [String], report: inout ImportReport) throws {
        let nodeID: NodeID = id(key + ["node"] + path)
        let name = node.name.isEmpty ? "Node" : node.name
        let items = node.meshes.map { GeometryItem.mesh(tables.reference(for: $0)) }
        let transform = StageTransform(node.transform)
        if node.children.isEmpty && !items.isEmpty {
            try fragment.add(StageNode(id: nodeID, name: name, kind: .geometry(FreeGeometry(items: items)), transform: transform), under: parent)
            report.converted("geometry node")
            return
        }
        try fragment.add(StageNode(id: nodeID, name: name, kind: .group, transform: transform), under: parent)
        report.converted("group")
        if !items.isEmpty {
            let geometryID: NodeID = id(key + ["node"] + path + ["#geometry"])
            try fragment.add(StageNode(id: geometryID, name: "\(name) geometry", kind: .geometry(FreeGeometry(items: items))), under: nodeID)
            report.converted("geometry node")
        }
        var used: [String: Int] = [:]
        for child in node.children {
            let segment = pathSegment(for: child.name, used: &used)
            try add(child, path: path + [segment], under: nodeID, into: &fragment, tables: &tables, key: key, report: &report)
        }
    }

    /// Mesh and material IDs, created on first use.
    private struct Tables {
        let scene: ImportedScene
        let meshKeys: [String]
        let materialKeys: [String]
        let key: [String]
        let fileName: String
        var meshes: [Int: StageMesh] = [:]
        var meshOrder: [Int] = []
        var materials: [Int: StageMaterial] = [:]
        var materialOrder: [Int] = []

        init(scene: ImportedScene, key: [String], fileName: String) {
            self.scene = scene; self.key = key; self.fileName = fileName
            var used: [String: Int] = [:]
            meshKeys = scene.meshes.map { MeshSceneBuilder.pathSegment(for: $0.name, used: &used) }
            used = [:]
            materialKeys = scene.materials.map { MeshSceneBuilder.pathSegment(for: $0.name, used: &used) }
        }

        var usedMeshes: [StageMesh] { meshOrder.compactMap { meshes[$0] } }
        var usedMaterials: [StageMaterial] { materialOrder.compactMap { materials[$0] } }

        mutating func reference(for meshIndex: Int) -> MeshReference {
            let source = scene.meshes[meshIndex]
            // Slots: one per distinct material (or default) in part order.
            var slots: [Int?] = []
            var parts: [StageMesh.Part] = []
            for part in source.parts {
                let slot: Int
                if let i = slots.firstIndex(where: { $0 == part.material }) { slot = i } else { slot = slots.count; slots.append(part.material) }
                if let j = parts.firstIndex(where: { $0.materialSlot == slot }) {
                    parts[j].indices += part.indices
                } else {
                    parts.append(StageMesh.Part(materialSlot: slot, indices: part.indices))
                }
            }
            let meshID: MeshID = MeshSceneBuilder.id(key + ["mesh", meshKeys[meshIndex]])
            if meshes[meshIndex] == nil {
                meshes[meshIndex] = StageMesh(id: meshID, name: source.name.isEmpty ? "Mesh" : source.name, positions: source.positions,
                                              normals: source.normals, uvs: source.uvs, parts: parts,
                                              source: StageMesh.Source(fileName: fileName))
                meshOrder.append(meshIndex)
            }
            return MeshReference(meshID: meshID, materials: slots.map { $0.map { material(for: $0) } })
        }

        mutating func material(for index: Int) -> MaterialID {
            let id: MaterialID = MeshSceneBuilder.id(key + ["material", materialKeys[index]])
            if materials[index] == nil {
                let m = scene.materials[index]
                materials[index] = StageMaterial(
                    id: id, name: m.name.isEmpty ? "Material" : m.name,
                    baseColor: StageColor(red: m.baseColor.x, green: m.baseColor.y, blue: m.baseColor.z, alpha: m.baseColor.w),
                    metallic: m.metallic, roughness: m.roughness,
                    emissiveColor: m.emissiveColor.map { StageColor(red: $0.x, green: $0.y, blue: $0.z) },
                    baseColorTexture: m.baseColorTexture)
                materialOrder.append(index)
            }
            return id
        }
    }
}

/// Imports whole files through a ``MeshSceneLoader`` and ``MeshSceneBuilder``. I-06.
///
/// `registry.register(MeshSceneImporter(loader: ModelIOSceneLoader()))` makes USD, OBJ, STL and
/// PLY importable; the same for the glTF and Assimp loaders.
public struct MeshSceneImporter: Importer {
    public let loader: any MeshSceneLoader

    public init(loader: any MeshSceneLoader) { self.loader = loader }

    public var formats: [InterchangeFormat] { loader.formats }

    public func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                           progress: ProgressReporter) async throws -> ImportResult {
        try progress.report(0, phase: "Reading \(url.lastPathComponent)")
        let scene = try loader.loadScene(at: url, format: format, options: options)
        try progress.report(0.7, phase: "Converting")
        let output = try MeshSceneBuilder.build(scene, fileName: url.lastPathComponent, format: format, options: options)
        try progress.report(1, phase: "Done")
        return ImportResult(fragment: output.fragment, report: output.report)
    }
}
