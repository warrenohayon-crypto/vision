import Foundation
import simd
import VisionStageCore

/// A triangle mesh in double precision with per-vertex normals and UVs, in a solid node's local
/// frame (metres, Z up). Vertices are split where normals or UVs differ (sharp edges, UV seams),
/// like a `StageMesh`; the topology checks weld them back by position.
public struct SolidMesh: Sendable, Equatable {
    public var positions: [SIMD3<Double>]
    public var normals: [SIMD3<Double>]
    public var uvs: [SIMD2<Double>]
    /// Three per triangle, counter-clockwise seen from outside.
    public var indices: [UInt32]

    public init(positions: [SIMD3<Double>] = [], normals: [SIMD3<Double>] = [], uvs: [SIMD2<Double>] = [], indices: [UInt32] = []) {
        self.positions = positions; self.normals = normals; self.uvs = uvs; self.indices = indices
    }

    public var triangleCount: Int { indices.count / 3 }
    public var isEmpty: Bool { indices.isEmpty }

    /// Appends `other`'s triangles.
    public mutating func append(_ other: SolidMesh) {
        let base = UInt32(positions.count)
        positions += other.positions; normals += other.normals; uvs += other.uvs
        indices += other.indices.map { $0 + base }
    }

    /// The mesh in another frame. Normals use the inverse transpose; a mirroring transform
    /// (negative determinant) reverses the winding so the triangles still face outward.
    public func transformed(by transform: StageTransform) -> SolidMesh {
        if transform == .identity { return self }
        let m = transform.matrix
        let linear = simd_double3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                                    SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                                    SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        let normalMatrix = linear.inverse.transpose
        var out = self
        out.positions = positions.map { transform.apply(toPoint: $0) }
        out.normals = normals.map { n in
            let t = normalMatrix * n
            let l = simd_length(t)
            return l > 0 ? t / l : t
        }
        if linear.determinant < 0 {
            for t in stride(from: 0, to: out.indices.count, by: 3) { out.indices.swapAt(t + 1, t + 2) }
        }
        return out
    }

    /// Enclosed volume (divergence theorem; exact for a closed mesh, cubic metres).
    public var volume: Double {
        var sum = 0.0
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = positions[Int(indices[t])], b = positions[Int(indices[t + 1])], c = positions[Int(indices[t + 2])]
            sum += simd_dot(a, simd_cross(b, c))
        }
        return sum / 6
    }

    public var surfaceArea: Double {
        var sum = 0.0
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = positions[Int(indices[t])], b = positions[Int(indices[t + 1])], c = positions[Int(indices[t + 2])]
            sum += simd_length(simd_cross(b - a, c - a)) / 2
        }
        return sum
    }

    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        guard var lo = positions.first else { return nil }
        var hi = lo
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (lo, hi)
    }

    /// Vertex indices with split vertices merged: equal positions get the same index.
    public func weldedIndices() -> (indices: [UInt32], vertexCount: Int) {
        var map: [SIMD3<Double>: UInt32] = [:]
        map.reserveCapacity(positions.count)
        var remap = [UInt32](repeating: 0, count: positions.count)
        for (i, p) in positions.enumerated() {
            if let existing = map[p] { remap[i] = existing } else {
                let n = UInt32(map.count); map[p] = n; remap[i] = n
            }
        }
        return (indices.map { remap[Int($0)] }, map.count)
    }

    /// Topology of the welded mesh: Euler characteristic V − E + F, and whether every edge is
    /// shared by exactly two triangles with opposite directions (closed, consistently oriented,
    /// manifold edges).
    public var topology: Topology {
        let (welded, vertexCount) = weldedIndices()
        var directed: [UInt64: Int] = [:]
        directed.reserveCapacity(welded.count)
        for t in stride(from: 0, to: welded.count, by: 3) {
            for k in 0..<3 {
                let a = UInt64(welded[t + k]), b = UInt64(welded[t + (k + 1) % 3])
                directed[a << 32 | b, default: 0] += 1
            }
        }
        var edges = 0
        var isClosed = true
        for (key, count) in directed {
            let a = key >> 32, b = key & 0xFFFF_FFFF
            let reverse = directed[b << 32 | a] ?? 0
            if count != 1 || reverse != 1 { isClosed = false }
            if a < b || reverse == 0 { edges += 1 }
        }
        let faces = welded.count / 3
        return Topology(vertices: vertexCount, edges: edges, faces: faces, isClosedManifold: isClosed)
    }

    public struct Topology: Sendable, Equatable {
        public var vertices: Int
        public var edges: Int
        public var faces: Int
        public var isClosedManifold: Bool
        public var eulerCharacteristic: Int { vertices - edges + faces }
    }

    /// The single-precision document mesh (one material slot).
    public func stageMesh(id: MeshID, name: String) -> StageMesh {
        StageMesh(id: id, name: name,
                  positions: positions.map { SIMD3<Float>($0) },
                  normals: normals.map { SIMD3<Float>($0) },
                  uvs: uvs.map { SIMD2<Float>($0) },
                  parts: [StageMesh.Part(materialSlot: 0, indices: indices)])
    }

    /// A document mesh as a solid mesh (all parts merged; missing normals become face normals,
    /// missing UVs zero).
    public init(_ mesh: StageMesh) {
        let all = mesh.parts.flatMap(\.indices)
        if mesh.normals.count == mesh.positions.count {
            positions = mesh.positions.map { SIMD3<Double>($0) }
            normals = mesh.normals.map { SIMD3<Double>($0) }
            uvs = mesh.uvs.count == mesh.positions.count ? mesh.uvs.map { SIMD2<Double>($0) } : Array(repeating: .zero, count: mesh.positions.count)
            indices = all
            return
        }
        // No normals: one vertex per triangle corner with the face normal.
        positions = []; normals = []; uvs = []; indices = []
        positions.reserveCapacity(all.count)
        for t in stride(from: 0, to: all.count - 2, by: 3) {
            let ids = [Int(all[t]), Int(all[t + 1]), Int(all[t + 2])]
            let p = ids.map { SIMD3<Double>(mesh.positions[$0]) }
            let c = simd_cross(p[1] - p[0], p[2] - p[0])
            let n = simd_length(c) > 0 ? simd_normalize(c) : SIMD3(0, 0, 1)
            for (k, id) in ids.enumerated() {
                indices.append(UInt32(positions.count))
                positions.append(p[k]); normals.append(n)
                uvs.append(mesh.uvs.count == mesh.positions.count ? SIMD2<Double>(mesh.uvs[id]) : .zero)
            }
        }
    }
}
