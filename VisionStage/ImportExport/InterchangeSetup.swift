//
//  InterchangeSetup.swift
//  VisionStage
//
//  The importers and exporters the app offers (card I-08). The Import and Export commands list
//  whatever this registry holds, so a new format appears in the UI by being registered here.
//  UI-free; checked on the Mac by AppLogicTests.
//

import Foundation
import simd
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport

nonisolated enum AppInterchange {
    /// The app's registry, built once.
    static let registry: FormatRegistry = makeRegistry()

    /// MVR and GDTF (I-02), DXF (I-04), MVR export (I-03), plus every mesh loader this build has (I-06: Model I/O always; glTF,
    /// FBX, 3DS and DAE when their XCFrameworks were in `Vendor/` at build time).
    ///
    /// DXF import (I-04) and MVR export (I-03) are registered too. To add a format, register it
    /// here (I-05 DXF export and I-07 USDZ/glTF/OBJ/STL export are next).
    static func makeRegistry(meshLoaders: MeshLoaderSet = MeshImportLoaders.loaderSet,
                             catalog: ProductCatalog = .bundled) -> FormatRegistry {
        var registry = FormatRegistry()
        let decoders = embeddedMeshDecoders(meshLoaders)
        registry.register(MVRImporter(catalog: catalog, meshDecoders: decoders))
        registry.register(GDTFImporter(catalog: catalog, meshDecoders: decoders))
        for loader in meshLoaders.loaders { registry.register(MeshSceneImporter(loader: loader)) }
        registry.register(DXFImporter())
        registry.register(MVRExporter(catalog: catalog))
        registry.register(DXFExporter(catalog: catalog))
        // GLB, glTF, USDZ, OBJ (+MTL) and STL (I-07).
        MeshExporters.register(in: &registry, catalog: catalog)
        registry.registerReportExporters(catalog: catalog) // Equipment list and fixture schedule CSV (P1-01).
        // PDF Sheets (D3-01): the document's sheets, product outlines as the 3D view draws them,
        // labels in the app's language.
        registry.register(PDFSheetExporter(products: RenderedProductGeometry(catalog: catalog),
                                           strings: SheetStrings.forLanguage(Bundle.main.preferredLocalizations.first),
                                           catalog: catalog))
        registry.registerPixelMapExporter(catalog: catalog) // LED wall pixel map PNG (D1-02).
        return registry
    }

    /// Decoders for the mesh files inside MVR and GDTF archives that the interchange package does
    /// not read itself. Today that is 3DS (the format of most GDTF models), through Assimp when
    /// it is compiled in; without it, those meshes are reported as lost.
    static func embeddedMeshDecoders(_ loaders: MeshLoaderSet) -> [String: EmbeddedMeshDecoder] {
        var decoders: [String: EmbeddedMeshDecoder] = [:]
        if loaders.loader(for: .threeDS) != nil {
            decoders["3ds"] = { data, fileName in
                let scene = try loaders.loadScene(data: data, fileName: fileName, format: .threeDS)
                return MeshAsset(bakingScene: scene)
            }
        }
        return decoders
    }
}

extension MeshAsset {
    /// The scene's meshes with each node's world transform baked in, still in the file's space
    /// (what ``EmbeddedMeshDecoder`` must return). One primitive per mesh part and placement.
    nonisolated init(bakingScene scene: ImportedScene) {
        var primitives: [Primitive] = []
        func visit(_ node: ImportedScene.Node, _ parent: simd_double4x4) {
            let world = parent * node.transform
            let normalMatrix = Self.normalMatrix(world)
            for index in node.meshes where scene.meshes.indices.contains(index) {
                let mesh = scene.meshes[index]
                let positions = mesh.positions.map { p -> SIMD3<Double> in
                    let v = world * SIMD4<Double>(Double(p.x), Double(p.y), Double(p.z), 1)
                    return SIMD3(v.x, v.y, v.z)
                }
                let normals = mesh.normals.count == mesh.positions.count
                    ? mesh.normals.map { n -> SIMD3<Double> in
                        let v = normalMatrix * SIMD3<Double>(Double(n.x), Double(n.y), Double(n.z))
                        let length = simd_length(v)
                        return length > 0 ? v / length : v
                    }
                    : []
                let uvs = mesh.uvs.count == mesh.positions.count ? mesh.uvs : []
                let material: (Int?) -> Int? = { $0.flatMap { scene.materials.indices.contains($0) ? $0 : nil } }
                if mesh.parts.count == 1, let part = mesh.parts.first, !part.indices.isEmpty {
                    primitives.append(Primitive(positions: positions, normals: normals, uvs: uvs, indices: part.indices,
                                                material: material(part.material)))
                    continue
                }
                // Several parts: each primitive keeps only the vertices its triangles use, so a
                // many-material model is not stored once per material.
                for part in mesh.parts where !part.indices.isEmpty {
                    var remap: [UInt32: UInt32] = [:]
                    var used: [Int] = []
                    var indices: [UInt32] = []
                    indices.reserveCapacity(part.indices.count)
                    for i in part.indices where Int(i) < positions.count {
                        if let j = remap[i] { indices.append(j); continue }
                        let j = UInt32(used.count)
                        remap[i] = j
                        used.append(Int(i))
                        indices.append(j)
                    }
                    guard !indices.isEmpty else { continue }
                    primitives.append(Primitive(positions: used.map { positions[$0] },
                                                normals: normals.isEmpty ? [] : used.map { normals[$0] },
                                                uvs: uvs.isEmpty ? [] : used.map { uvs[$0] },
                                                indices: indices, material: material(part.material)))
                }
            }
            for child in node.children { visit(child, world) }
        }
        for root in scene.roots { visit(root, matrix_identity_double4x4) }
        let materials = scene.materials.map { m in
            Material(name: m.name,
                     baseColor: StageColor(red: m.baseColor.x, green: m.baseColor.y, blue: m.baseColor.z, alpha: m.baseColor.w),
                     metallic: m.metallic, roughness: m.roughness, hasTextures: m.baseColorTexture != nil)
        }
        let warnings = scene.report.messages.filter { $0.outcome != .converted }.map(\.text)
        self.init(primitives: primitives, materials: materials, warnings: warnings)
    }

    /// The inverse transpose of the upper 3×3, for transforming normals.
    private nonisolated static func normalMatrix(_ m: simd_double4x4) -> simd_double3x3 {
        let upper = simd_double3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                   SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                   SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        return simd_determinant(upper) == 0 ? upper : upper.inverse.transpose
    }
}
