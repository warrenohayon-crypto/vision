internal import CManifold
import Foundation
import simd

/// Errors from evaluating a solid.
public enum SolidError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The profile has no closed loop with an area.
    case noClosedProfile
    /// Profile loops cross themselves or each other.
    case selfIntersectingProfile
    case zeroHeight
    case invalidTaper
    /// An operand is open (an extrusion without both caps, or a mesh with holes), so it has no
    /// inside; Manifold's status text is attached.
    case notClosed(String)
    case unknownMesh
    /// The boolean has nothing left (for example two solids that don't overlap, intersected).
    case emptyResult
    case needsTwoOperands
    case kernel(String)

    public var description: String {
        switch self {
        case .noClosedProfile: "The profile has no closed shape."
        case .selfIntersectingProfile: "The profile crosses itself."
        case .zeroHeight: "The height is zero."
        case .invalidTaper: "The taper must be greater than zero."
        case .notClosed(let why): "An object is not a closed solid (\(why))."
        case .unknownMesh: "A mesh of the solid is missing."
        case .emptyResult: "The result is empty."
        case .needsTwoOperands: "A boolean needs two solids."
        case .kernel(let why): "Geometry kernel error: \(why)."
        }
    }
}

/// One Manifold solid (owns its `ManifoldManifold*`). Immutable; every operation returns a new
/// one. Manifold evaluates lazily, so the first query forces the work.
final class KernelSolid: @unchecked Sendable {
    let ptr: OpaquePointer

    private init(_ ptr: OpaquePointer) { self.ptr = ptr }
    deinit { manifold_delete_manifold(ptr) }

    /// Properties per vertex sent to Manifold: position, normal, UV. Manifold interpolates the
    /// extra channels through booleans, and with the "has normals" run flag it keeps the normals
    /// facing outward on subtracted surfaces.
    static let propertyCount = 8

    /// A solid from a mesh whose split vertices are welded by exact position (so it must be closed
    /// and manifold once welded). Throws ``SolidError/notClosed(_:)`` otherwise.
    convenience init(_ mesh: SolidMesh) throws {
        let n = mesh.positions.count
        var props = [Double]()
        props.reserveCapacity(n * Self.propertyCount)
        for i in 0..<n {
            let p = mesh.positions[i], q = mesh.normals[i], t = mesh.uvs[i]
            props += [p.x, p.y, p.z, q.x, q.y, q.z, t.x, t.y]
        }
        // Merge vectors: every split copy of a position points at its first copy.
        var first: [SIMD3<Double>: UInt64] = [:]
        first.reserveCapacity(n)
        var from: [UInt64] = [], to: [UInt64] = []
        for (i, p) in mesh.positions.enumerated() {
            if let f = first[p] { from.append(UInt64(i)); to.append(f) } else { first[p] = UInt64(i) }
        }
        let tris = mesh.indices.map { UInt64($0) }
        let runIndex: [UInt64] = [0, UInt64(tris.count)]
        let runFlags: [UInt8] = [2]   // bit 1: the first three extra channels are normals
        let gl: OpaquePointer = props.withUnsafeBufferPointer { pp in
            tris.withUnsafeBufferPointer { tp in
                from.withUnsafeBufferPointer { fp in
                    to.withUnsafeBufferPointer { top in
                        runIndex.withUnsafeBufferPointer { rp in
                            runFlags.withUnsafeBufferPointer { flp in
                                var options = ManifoldMeshGL64Options()
                                options.struct_size = MemoryLayout<ManifoldMeshGL64Options>.size
                                options.merge_from_vert = fp.baseAddress
                                options.merge_to_vert = top.baseAddress
                                options.merge_verts_length = from.count
                                options.run_indices = rp.baseAddress
                                options.run_indices_length = runIndex.count
                                options.run_flags = flp.baseAddress
                                options.run_flags_length = runFlags.count
                                return manifold_meshgl64_w_options(pp.baseAddress, n, Self.propertyCount,
                                                                   tp.baseAddress, tris.count / 3, &options)
                            }
                        }
                    }
                }
            }
        }
        defer { manifold_delete_meshgl64(gl) }
        self.init(manifold_of_meshgl64(gl))
        let status = manifold_status(ptr)
        if status != MANIFOLD_NO_ERROR { throw SolidError.notClosed(String(cString: manifold_error_string(status))) }
    }

    func union(_ other: KernelSolid) -> KernelSolid { KernelSolid(manifold_union(ptr, other.ptr)) }
    func subtracting(_ other: KernelSolid) -> KernelSolid { KernelSolid(manifold_difference(ptr, other.ptr)) }
    func intersection(_ other: KernelSolid) -> KernelSolid { KernelSolid(manifold_intersection(ptr, other.ptr)) }

    static func batch(_ solids: [KernelSolid], _ op: ManifoldOpType) -> KernelSolid {
        let vec = manifold_manifold_vec(solids.count)!
        defer { manifold_delete_manifold_vec(vec) }
        for (i, s) in solids.enumerated() { manifold_manifold_vec_set(vec, i, s.ptr) }
        return KernelSolid(manifold_batch_boolean(vec, op))
    }
    static func union(_ solids: [KernelSolid]) -> KernelSolid { batch(solids, MANIFOLD_ADD) }

    var isEmpty: Bool { manifold_is_empty(ptr) != 0 }
    var volume: Double { manifold_volume(ptr) }
    var genus: Int { Int(manifold_genus(ptr)) }
    var triangleCount: Int { manifold_num_tri(ptr) }

    func check() throws {
        let status = manifold_status(ptr)
        if status != MANIFOLD_NO_ERROR { throw SolidError.kernel(String(cString: manifold_error_string(status))) }
    }

    /// The result as a split-vertex mesh with the interpolated normals and UVs. A normal that came
    /// out degenerate (an input without normals) is replaced by the face normal.
    func mesh() -> SolidMesh {
        let gl = manifold_get_meshgl64(ptr)!
        defer { manifold_delete_meshgl64(gl) }
        let nv = manifold_meshgl64_num_vert(gl), np = manifold_meshgl64_num_prop(gl), nt = manifold_meshgl64_num_tri(gl)
        guard nv > 0, nt > 0, let vp = manifold_meshgl64_vert_properties(gl), let tv = manifold_meshgl64_tri_verts(gl) else {
            return SolidMesh()
        }
        var out = SolidMesh()
        out.positions.reserveCapacity(nv); out.normals.reserveCapacity(nv); out.uvs.reserveCapacity(nv)
        for i in 0..<nv {
            let b = i * np
            out.positions.append(SIMD3(vp[b], vp[b + 1], vp[b + 2]))
            out.normals.append(np >= 6 ? SIMD3(vp[b + 3], vp[b + 4], vp[b + 5]) : .zero)
            out.uvs.append(np >= 8 ? SIMD2(vp[b + 6], vp[b + 7]) : .zero)
        }
        out.indices = (0..<(nt * 3)).map { UInt32(truncatingIfNeeded: tv[$0]) }
        // Interpolated normals are not unit length; normalize, and fix degenerate ones.
        var faceFix: [Int] = []
        for i in 0..<nv {
            let l = simd_length(out.normals[i])
            if l > 0.5 { out.normals[i] /= l } else { faceFix.append(i) }
        }
        if !faceFix.isEmpty { out.splitDegenerateNormals() }
        return out
    }

    /// Triangles covering polygons with holes (outer loops and holes in any order, any winding
    /// per Manifold's even-odd rules); indices into the loops' points concatenated.
    static func triangulate(_ loops: [[SIMD2<Double>]]) -> [Int] {
        var simples: [OpaquePointer?] = []
        for loop in loops {
            let pts = loop.map { ManifoldVec2(x: $0.x, y: $0.y) }
            simples.append(manifold_simple_polygon(pts, pts.count))
        }
        defer { simples.forEach { manifold_delete_simple_polygon($0) } }
        let polys = simples.withUnsafeBufferPointer { manifold_polygons($0.baseAddress, $0.count) }!
        defer { manifold_delete_polygons(polys) }
        let tri = manifold_triangulate(polys, -1)!
        defer { manifold_delete_triangulation(tri) }
        let n = manifold_triangulation_num_tri(tri)
        guard n > 0, let p = manifold_triangulation_tri_verts(tri) else { return [] }
        return (0..<(n * 3)).map { Int(p[$0]) }
    }

    static var versionString: String { "4.0.0" }
}

extension SolidMesh {
    /// Gives every vertex whose normal is (near) zero its own copy per triangle, with that
    /// triangle's face normal.
    mutating func splitDegenerateNormals() {
        let bad = Set(normals.indices.filter { simd_length(normals[$0]) < 0.5 })
        guard !bad.isEmpty else { return }
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = positions[Int(indices[t])], b = positions[Int(indices[t + 1])], c = positions[Int(indices[t + 2])]
            let cr = simd_cross(b - a, c - a)
            let n = simd_length(cr) > 0 ? simd_normalize(cr) : SIMD3(0, 0, 1)
            for k in 0..<3 where bad.contains(Int(indices[t + k])) {
                let v = Int(indices[t + k])
                indices[t + k] = UInt32(positions.count)
                positions.append(positions[v]); normals.append(n); uvs.append(uvs[v])
            }
        }
        // The original degenerate vertices may now be unused; that is harmless.
    }
}
