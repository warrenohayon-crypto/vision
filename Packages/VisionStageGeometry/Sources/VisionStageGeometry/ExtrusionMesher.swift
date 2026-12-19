import Foundation
import simd
import VisionStageCore

/// Tessellates an ``Extrusion``: side walls between the bottom loops (z = 0) and the top loops
/// (z = height, scaled by `topScale` about each piece's centroid), plus the two caps.
///
/// - Normals: caps are flat. A wall vertex is shared (smooth normal) where the profile turns by
///   less than ``creaseAngleDegrees`` (flattened arcs and Béziers look round) and split otherwise
///   (sharp corners stay sharp).
/// - UVs in metres: walls use (distance along the loop, height), caps use (x, y).
/// - Watertight: welded by position, the mesh of a capped extrusion is closed and manifold.
public enum ExtrusionMesher {
    public static let creaseAngleDegrees = 30.0

    public static func mesh(_ extrusion: Extrusion) throws -> SolidMesh {
        guard extrusion.height.isFinite, abs(extrusion.height) > 1e-9 else { throw SolidError.zeroHeight }
        guard extrusion.topScale.isFinite, extrusion.topScale > 1e-6 else { throw SolidError.invalidTaper }
        let regions = try ProfileRegions.regions(of: extrusion.profile, tolerance: extrusion.tolerance ?? Extrusion.defaultTolerance)
        var out = SolidMesh()
        for region in regions { out.append(mesh(region, extrusion)) }
        if extrusion.height < 0 {
            // Built upside down: the walls and caps face inward. Turn them around.
            for t in stride(from: 0, to: out.indices.count, by: 3) { out.indices.swapAt(t + 1, t + 2) }
            out.normals = out.normals.map { -$0 }
        }
        return out
    }

    static func mesh(_ region: ProfileRegion, _ e: Extrusion) -> SolidMesh {
        let h = e.height, s = e.topScale
        let c = region.centroid
        func top(_ p: SIMD2<Double>) -> SIMD2<Double> { c + s * (p - c) }
        var m = SolidMesh()
        let cosCrease = cos(creaseAngleDegrees * .pi / 180)

        for loop in region.loops {
            let n = loop.count
            // Wall face normals per edge i (from loop[i] to loop[i+1]), from the actual quad.
            var faceNormals: [SIMD3<Double>] = []
            faceNormals.reserveCapacity(n)
            var lengths = [0.0]
            for i in 0..<n {
                let a = loop[i], b = loop[(i + 1) % n]
                let a3 = SIMD3(a.x, a.y, 0), b3 = SIMD3(b.x, b.y, 0), at = top(a)
                let cr = simd_cross(b3 - a3, SIMD3(at.x, at.y, h) - a3)
                faceNormals.append(simd_length(cr) > 0 ? simd_normalize(cr) : SIMD3(0, 0, 0))
                lengths.append(lengths[i] + simd_distance(a, b))
            }
            // Smooth or sharp at each vertex (turning angle of the profile).
            var smooth = [Bool](repeating: false, count: n)
            for i in 0..<n {
                let d0 = loop[i] - loop[(i + n - 1) % n], d1 = loop[(i + 1) % n] - loop[i]
                let l0 = simd_length(d0), l1 = simd_length(d1)
                smooth[i] = l0 > 0 && l1 > 0 && simd_dot(d0, d1) / (l0 * l1) >= cosCrease
            }
            // A wall vertex pair (bottom, top) for the corner `i` seen from edge `edge`, at arc length `u`.
            func addPair(_ i: Int, normal: SIMD3<Double>, u: Double) -> (UInt32, UInt32) {
                let p = loop[i], q = top(p)
                let base = UInt32(m.positions.count)
                m.positions += [SIMD3(p.x, p.y, 0), SIMD3(q.x, q.y, h)]
                m.normals += [normal, normal]
                m.uvs += [SIMD2(u, 0), SIMD2(u, h)]
                return (base, base + 1)
            }
            func vertexNormal(_ i: Int, edge: Int) -> SIMD3<Double> {
                guard smooth[i] else { return faceNormals[edge] }
                let sum = faceNormals[(i + n - 1) % n] + faceNormals[i]
                return simd_length(sum) > 0 ? simd_normalize(sum) : faceNormals[edge]
            }
            // Shared pairs for smooth vertices (the seam vertex 0 gets a second copy at u = perimeter).
            var shared = [(UInt32, UInt32)?](repeating: nil, count: n)
            for i in 0..<n where smooth[i] { shared[i] = addPair(i, normal: vertexNormal(i, edge: i), u: lengths[i]) }
            var seam: (UInt32, UInt32)?
            for i in 0..<n {
                let j = (i + 1) % n
                let left = shared[i] ?? addPair(i, normal: faceNormals[i], u: lengths[i])
                let right: (UInt32, UInt32)
                if j == 0 {
                    if smooth[0] {
                        seam = seam ?? addPair(0, normal: vertexNormal(0, edge: 0), u: lengths[n])
                        right = seam!
                    } else {
                        right = addPair(0, normal: faceNormals[i], u: lengths[n])
                    }
                } else {
                    right = shared[j] ?? addPair(j, normal: faceNormals[i], u: lengths[j])
                }
                // Outward, counter-clockwise seen from outside (see the type's notes).
                m.indices += [left.0, right.0, right.1, left.0, right.1, left.1]
            }
        }

        // Caps from one triangulation of the region (outer CCW, holes CW).
        let loops = region.loops
        let flat = loops.flatMap { $0 }
        let tris = KernelSolid.triangulate(loops)
        if e.capStart {
            let base = UInt32(m.positions.count)
            for p in flat { m.positions.append(SIMD3(p.x, p.y, 0)); m.normals.append(SIMD3(0, 0, -1)); m.uvs.append(p) }
            for t in stride(from: 0, to: tris.count, by: 3) {
                m.indices += [base + UInt32(tris[t]), base + UInt32(tris[t + 2]), base + UInt32(tris[t + 1])]
            }
        }
        if e.capEnd {
            let base = UInt32(m.positions.count)
            for p in flat { let q = top(p); m.positions.append(SIMD3(q.x, q.y, h)); m.normals.append(SIMD3(0, 0, 1)); m.uvs.append(q) }
            for t in stride(from: 0, to: tris.count, by: 3) {
                m.indices += [base + UInt32(tris[t]), base + UInt32(tris[t + 1]), base + UInt32(tris[t + 2])]
            }
        }
        return m
    }
}
