//  The 3D models of parametric LED walls and line arrays (card D1-02), drawn from the core's
//  `ParametricModel` so the view, the exporters and the plan agree on every cabinet and box.

import Foundation
import RealityKit
import simd
import VisionStageCore

/// A parametric object the renderer draws from its core model (card D1-02). The parameters are
/// the cache key: equal walls or arrays share one mesh.
public enum ParametricSpec: Sendable, Hashable {
    case ledWall(LEDWallParameters)
    case lineArray(LineArrayParameters)

    /// The core model.
    public var model: ParametricModel {
        switch self {
        case .ledWall(let p): LEDWallLayout(p).model
        case .lineArray(let p): LineArrayLayout(p).model
        }
    }

    /// The same spec without what does not change the mesh (an LED wall's content is drawn by a
    /// separate face entity), so a content change reuses the cached mesh.
    var meshKey: ParametricSpec {
        switch self {
        case .ledWall(var p): p.content = nil; return .ledWall(p)
        case .lineArray: return self
        }
    }
}

enum ParametricShapes {
    static func material(_ m: ParametricModel.Material, overlay: Bool) -> MaterialKey {
        let color = RenderColor(linear: m.color)
        if overlay { return .effect(color, opacity: Float(m.opacity)) }
        if m.opacity < 1 { return .translucent(color, roughness: Float(m.roughness), opacity: Float(m.opacity)) }
        return .pbr(color, roughness: Float(m.roughness), metallic: Float(m.metallic))
    }

    /// Builds the model's primitives: one hit-box group per model group (cabinets, rigging; boxes,
    /// frame). Overlays are effects: drawn, never hit, outside the selection box.
    static func build(_ model: ParametricModel, _ b: ModelBuilder) {
        let groups = Array(Set(model.primitives.map(\.group))).sorted()
        for group in groups {
            let prims = model.primitives.filter { $0.group == group }
            let solid = prims.filter { $0.role == .solid }
            if !solid.isEmpty {
                b.assembly(at: .zero, rotY: 0) { b in
                    for prim in solid { DeckShapes.add(prim.shape, material(model.materials[prim.material], overlay: false), b) }
                }
            }
            for prim in prims where prim.role == .overlay {
                DeckShapes.add(prim.shape, material(model.materials[prim.material], overlay: true), b, role: .effect)
            }
        }
    }

    /// A mesh for the content faces (model space, Z up) with texture coordinates: u along the face,
    /// v up. Built separately from the product mesh so it can carry an image or video material.
    @MainActor static func contentMesh(_ faces: [ParametricModel.ContentFace]) -> MeshResource? {
        guard !faces.isEmpty else { return nil }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for face in faces where face.corners.count == 4 {
            let c = face.corners.map { SIMD3<Float>($0) }
            // A hair in front of the face panel so the two don't fight.
            let n = simd_normalize(simd_cross(c[1] - c[0], c[2] - c[0]))
            let base = UInt32(positions.count)
            positions += c.map { $0 + n * 0.002 }
            normals += Array(repeating: n, count: 4)
            let u0 = Float(face.u.lowerBound), u1 = Float(face.u.upperBound)
            uvs += [SIMD2(u0, 0), SIMD2(u1, 0), SIMD2(u1, 1), SIMD2(u0, 1)]
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        var d = MeshDescriptor(name: "LED content")
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(normals)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }
}
