import Foundation
import simd
import VisionStageCore

/// Decodes a mesh file found inside an archive (MVR geometry, GDTF models) into a ``MeshAsset`` in
/// the file's own space. The MVR and GDTF importers read glTF/GLB themselves; others (3DS through
/// Assimp, I-06) are plugged in by extension.
public typealias EmbeddedMeshDecoder = @Sendable (_ data: Data, _ fileName: String) throws -> MeshAsset

/// Turns a ``MeshAsset`` into document tables: one ``StageMesh`` plus a ``StageMaterial`` per
/// material slot, with deterministic IDs so a re-import updates instead of duplicating.
struct EmbeddedMeshBuilder {
    struct Built {
        var mesh: StageMesh
        var materials: [StageMaterial]
        var reference: MeshReference
        /// Add to the transform that places the mesh (`T * StageTransform(translation: offset)`).
        var offset: SIMD3<Double>
    }

    /// - Parameters:
    ///   - key: ID components identifying the mesh (format, file name, content hash …).
    static func build(_ asset: MeshAsset, key: [String], name: String, fileName: String, contentHash: String?,
                      conversion: CoordinateConversion, recentreThreshold: Double?) -> Built {
        let meshID = DeterministicID.make(MeshID.self, parts: key + ["mesh"])
        let baked = asset.bakedMesh(id: meshID, name: name, conversion: conversion, recentreThreshold: recentreThreshold,
                                    source: StageMesh.Source(fileName: fileName, contentHash: contentHash))
        var materials: [StageMaterial] = []
        var slots: [MaterialID?] = []
        for gltfIndex in baked.slotMaterials {
            guard let gltfIndex, asset.materials.indices.contains(gltfIndex) else { slots.append(nil); continue }
            let m = asset.materials[gltfIndex]
            let id = DeterministicID.make(MaterialID.self, parts: key + ["material", String(gltfIndex)])
            materials.append(StageMaterial(id: id, name: m.name, baseColor: m.baseColor, metallic: m.metallic, roughness: m.roughness))
            slots.append(id)
        }
        let reference = MeshReference(meshID: meshID, materials: slots.contains { $0 != nil } ? slots : [])
        return Built(mesh: baked.mesh, materials: materials, reference: reference, offset: baked.offset)
    }
}

extension DeterministicID {
    /// The typed ID of a list of components, joined like ``make(_:_:namespace:)``.
    static func make<Tag>(_ type: StageID<Tag>.Type, parts: [String]) -> StageID<Tag> {
        StageID<Tag>(uuid(name: parts.joined(separator: "\u{1F}")))
    }
}

extension EmbeddedMeshBuilder {
    /// A ZIP entry's CRC-32 in hex, used as the content hash in mesh IDs and sources.
    static func contentHash(_ entry: ZipArchive.Entry) -> String { String(format: "%08x", entry.crc32) }
}
