//  The parametric deck's 3D model (card D1-01), drawn from the core's `DeckLayout` so the view,
//  the exporters and the reports agree on every platform, leg, skirt and rail.

import Foundation
import RealityKit
import simd
import VisionStageCore

enum DeckShapes {
    /// Model space (Z up, front −Y) to the builder's frame (Y up, front +Z): (x, y, z) → (x, z, −y).
    static let toBuilder = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])

    static func material(_ layout: DeckLayout, _ surface: DeckLayout.Surface) -> MaterialKey {
        let m = layout.material(for: surface)
        return .pbr(RenderColor(linear: m.color), roughness: Float(m.roughness), metallic: Float(m.metallic))
    }

    /// Builds the deck's primitives. Hit-box groups: the top (platforms and stair marks), the
    /// legs and skirts, and the rails, so a large deck gets a few hit boxes, not one per leg.
    static func build(_ layout: DeckLayout, _ b: ModelBuilder) {
        let groups: [[DeckLayout.Surface]] = [[.top, .frame, .stairMark], [.leg, .skirt], [.rail]]
        for surfaces in groups {
            let prims = layout.primitives.filter { surfaces.contains($0.surface) }
            guard !prims.isEmpty else { continue }
            b.assembly(at: .zero, rotY: 0) { b in
                for prim in prims { add(prim, material(layout, prim.surface), b) }
            }
        }
    }

    static func point(_ p: SIMD3<Double>) -> SIMD3<Float> { toBuilder.act(SIMD3<Float>(p)) }

    static func add(_ prim: DeckLayout.Primitive, _ m: MaterialKey, _ b: ModelBuilder) {
        add(prim.shape, m, b)
    }

    /// Adds one core shape (model space) to the builder (also used by ``ParametricShapes``).
    static func add(_ shape: DeckLayout.Shape, _ m: MaterialKey, _ b: ModelBuilder, role: PrimitiveRole = .solid) {
        switch shape {
        case let .box(center, size, rotation):
            let q = simd_quatf(ix: Float(rotation.imag.x), iy: Float(rotation.imag.y), iz: Float(rotation.imag.z), r: Float(rotation.real))
            b.box(Float(size.x), Float(size.y), Float(size.z), m, at: point(center), rot: toBuilder * q, role: role)
        case let .tube(from, to, radius):
            b.member(point(from), point(to), r: Float(radius), m)
        case let .quad(q):
            guard q.count == 4 else { return }
            let v = q.map(point)
            let n = simd_normalize(simd_cross(v[1] - v[0], v[2] - v[0]))
            var mesh = MeshData()
            mesh.positions = v + v.reversed()
            mesh.normals = Array(repeating: n, count: 4) + Array(repeating: -n, count: 4)
            mesh.indices = [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
            b.mesh(mesh, m, role: role)
        }
    }
}
