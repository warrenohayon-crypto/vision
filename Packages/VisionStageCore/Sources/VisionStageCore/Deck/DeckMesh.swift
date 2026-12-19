import Foundation
import simd

extension DeckLayout {
    /// The material of each surface (linear colours), for exporters that write their own materials.
    public func material(for surface: Surface) -> (color: StageColor, metallic: Double, roughness: Double) {
        switch surface {
        case .top: (parameters.topMaterial.color, 0, parameters.topMaterial.roughness)
        case .frame: (StageColor(red: 0.55, green: 0.55, blue: 0.56), 1, 0.35)
        case .leg: (StageColor(red: 0.4, green: 0.4, blue: 0.42), 1, 0.4)
        case .skirt: (parameters.skirtColor, 0, 1)
        case .rail: (StageColor(red: 0.6, green: 0.6, blue: 0.62), 1, 0.3)
        case .stairMark: (StageColor(red: 0.85, green: 0.6, blue: 0.02), 0, 0.6)
        }
    }

    /// The surfaces this deck has, in ``Surface`` order (each is one material slot of ``mesh(id:name:)``).
    public var surfaces: [Surface] {
        let used = Set(primitives.map(\.surface))
        return Surface.allCases.filter(used.contains)
    }

    /// The whole deck as one triangle mesh (local frame, Z up): one part per surface, its
    /// `materialSlot` the surface's index in ``surfaces``. Quads (skirts) are written from both sides.
    public func mesh(id: MeshID = MeshID(), name: String = "Deck") -> StageMesh {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], parts: [StageMesh.Part] = []
        for (slot, surface) in surfaces.enumerated() {
            var indices: [UInt32] = []
            for prim in primitives where prim.surface == surface {
                Self.triangulate(prim.shape, positions: &positions, normals: &normals, indices: &indices)
            }
            parts.append(StageMesh.Part(materialSlot: slot, indices: indices))
        }
        return StageMesh(id: id, name: name, positions: positions, normals: normals, parts: parts)
    }

    /// Appends a primitive's triangles (flat-shaded, outward normals).
    static func triangulate(_ shape: Shape, positions: inout [SIMD3<Float>], normals: inout [SIMD3<Float>], indices: inout [UInt32]) {
        func quad(_ q: [SIMD3<Double>], _ n: SIMD3<Double>) {
            let base = UInt32(positions.count)
            for v in q { positions.append(SIMD3<Float>(v)); normals.append(SIMD3<Float>(n)) }
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        switch shape {
        case let .box(center, size, rotation):
            let h = size / 2
            func v(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { center + rotation.act(SIMD3(x * h.x, y * h.y, z * h.z)) }
            func n(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { rotation.act(SIMD3(x, y, z)) }
            quad([v(-1, -1, -1), v(-1, 1, -1), v(1, 1, -1), v(1, -1, -1)], n(0, 0, -1))
            quad([v(-1, -1, 1), v(1, -1, 1), v(1, 1, 1), v(-1, 1, 1)], n(0, 0, 1))
            quad([v(-1, -1, -1), v(1, -1, -1), v(1, -1, 1), v(-1, -1, 1)], n(0, -1, 0))
            quad([v(1, 1, -1), v(-1, 1, -1), v(-1, 1, 1), v(1, 1, 1)], n(0, 1, 0))
            quad([v(-1, 1, -1), v(-1, -1, -1), v(-1, -1, 1), v(-1, 1, 1)], n(-1, 0, 0))
            quad([v(1, -1, -1), v(1, 1, -1), v(1, 1, 1), v(1, -1, 1)], n(1, 0, 0))
        case let .tube(from, to, radius):
            let axis = to - from
            let length = simd_length(axis)
            guard length > 1e-6 else { return }
            let a = axis / length
            let ref: SIMD3<Double> = abs(a.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
            let u = simd_normalize(simd_cross(a, ref)), w = simd_cross(a, u)
            let segments = 8
            for k in 0..<segments {
                let t0 = Double(k) / Double(segments) * 2 * .pi, t1 = Double(k + 1) / Double(segments) * 2 * .pi
                let r0 = (u * cos(t0) + w * sin(t0)) * radius, r1 = (u * cos(t1) + w * sin(t1)) * radius
                let mid = (t0 + t1) / 2
                quad([from + r0, from + r1, to + r1, to + r0], u * cos(mid) + w * sin(mid))
            }
        case let .quad(q):
            guard q.count == 4 else { return }
            let n = simd_normalize(simd_cross(q[1] - q[0], q[2] - q[0]))
            quad(q, n)
            quad(q.reversed(), -n)
        }
    }
}
