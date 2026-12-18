import Foundation
import simd
import VisionStageCore

/// Wavefront OBJ with an MTL material library. Every placed mesh becomes one `o` object with its
/// world transform baked in (OBJ has no hierarchy or instancing); its name is the node path.
/// Mirrored placements get their winding reversed. Materials use MTL's `Kd`, `d`, `Ke` and the
/// common PBR extension (`Pr`, `Pm`); colours are written as the linear values.
public enum OBJWriter {
    /// - Parameter mtlFileName: the material library's file name, referenced by `mtllib`; nil writes
    ///   no materials.
    public static func write(_ scene: ExportScene, mtlFileName: String?, header: String) -> (obj: Data, mtl: Data?) {
        var obj = "# \(header)\n"
        if let mtlFileName { obj += "mtllib \(mtlFileName)\n" }
        let materialNames = uniqueNames(scene.materials.map(\.name), fallback: "Material")
        let paths = nodePaths(scene)
        // `v` and `vn` are numbered separately (a mesh without normals writes no `vn`).
        var vertexBase = 1, normalBase = 1
        var usedNames = Set<String>()
        scene.forEachPlacedMesh { node, m, world in
            let mesh = scene.meshes[m].transformed(by: world)
            guard !mesh.positions.isEmpty, mesh.triangleCount > 0 else { return }
            var name = sanitize(paths[node] ?? scene.nodes[node].name, fallback: "Object")
            if !usedNames.insert(name).inserted {
                var n = 2
                while !usedNames.insert("\(name)_\(n)").inserted { n += 1 }
                name = "\(name)_\(n)"
            }
            obj += "o \(name)\n"
            for p in mesh.positions { obj += "v \(num(p.x)) \(num(p.y)) \(num(p.z))\n" }
            let hasNormals = mesh.normals.count == mesh.positions.count
            if hasNormals { for n in mesh.normals { obj += "vn \(num(n.x)) \(num(n.y)) \(num(n.z))\n" } }
            for part in mesh.parts {
                if mtlFileName != nil { obj += "usemtl \(materialNames[part.material])\n" }
                var i = 0
                while i + 2 < part.indices.count {
                    let (ia, ib, ic) = (Int(part.indices[i]), Int(part.indices[i + 1]), Int(part.indices[i + 2]))
                    let (a, b, c) = (ia + vertexBase, ib + vertexBase, ic + vertexBase)
                    if hasNormals {
                        let (na, nb, nc) = (ia + normalBase, ib + normalBase, ic + normalBase)
                        obj += "f \(a)//\(na) \(b)//\(nb) \(c)//\(nc)\n"
                    } else {
                        obj += "f \(a) \(b) \(c)\n"
                    }
                    i += 3
                }
            }
            vertexBase += mesh.positions.count
            if hasNormals { normalBase += mesh.normals.count }
        }
        guard mtlFileName != nil else { return (Data(obj.utf8), nil) }
        var mtl = "# \(header)\n"
        for (i, m) in scene.materials.enumerated() {
            func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
            let c = m.baseColor
            mtl += "\nnewmtl \(materialNames[i])\n"
            mtl += "Kd \(num(clamp(c.red))) \(num(clamp(c.green))) \(num(clamp(c.blue)))\n"
            mtl += "Ka 0 0 0\nKs 0 0 0\n"
            if let e = m.emissive { mtl += "Ke \(num(clamp(e.red))) \(num(clamp(e.green))) \(num(clamp(e.blue)))\n" }
            mtl += "d \(num(clamp(c.alpha)))\n"
            mtl += "Pr \(num(clamp(m.roughness)))\nPm \(num(clamp(m.metallic)))\n"
            mtl += "illum 2\n"
        }
        return (Data(obj.utf8), Data(mtl.utf8))
    }

    /// "Parent/Child" names for every node.
    static func nodePaths(_ scene: ExportScene) -> [Int: String] {
        var out: [Int: String] = [:]
        func visit(_ i: Int, prefix: String?, depth: Int) {
            guard depth < 1024 else { return }
            let path = prefix.map { "\($0)/\(scene.nodes[i].name)" } ?? scene.nodes[i].name
            out[i] = path
            for c in scene.nodes[i].children { visit(c, prefix: path, depth: depth + 1) }
        }
        for r in scene.roots { visit(r, prefix: nil, depth: 0) }
        return out
    }

    /// OBJ and MTL names end at whitespace: replace it (and control characters) with underscores.
    static func sanitize(_ name: String, fallback: String) -> String {
        let s = String(name.unicodeScalars.map { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) ? "_" : Character($0) })
        return s.isEmpty ? fallback : s
    }

    static func uniqueNames(_ names: [String], fallback: String) -> [String] {
        var used = Set<String>()
        return names.map { raw in
            let base = sanitize(raw, fallback: fallback)
            var name = base, n = 2
            while !used.insert(name).inserted { name = "\(base)_\(n)"; n += 1 }
            return name
        }
    }
}

/// Binary STL: every placed mesh's triangles in world space, one facet normal each. STL has no
/// units, materials or hierarchy. The 80-byte header names VisionStage, the unit and the up
/// axis, and never starts with `solid` (readers would take the file for ASCII STL).
public enum STLWriter {
    public static func write(_ scene: ExportScene, header: String) -> Data {
        var triangles = Data()
        var count: UInt32 = 0
        scene.forEachPlacedMesh { _, m, world in
            let mesh = scene.meshes[m].transformed(by: world)
            for part in mesh.parts {
                var i = 0
                while i + 2 < part.indices.count {
                    let ia = Int(part.indices[i]), ib = Int(part.indices[i + 1]), ic = Int(part.indices[i + 2])
                    i += 3
                    guard ia < mesh.positions.count, ib < mesh.positions.count, ic < mesh.positions.count else { continue }
                    let a = mesh.positions[ia], b = mesh.positions[ib], c = mesh.positions[ic]
                    let cross = simd_cross(SIMD3<Double>(b - a), SIMD3<Double>(c - a))
                    let l = simd_length(cross)
                    let n = l > 0 && l.isFinite ? SIMD3<Float>(cross / l) : .zero
                    for v in [n, a, b, c] { for f in [v.x, v.y, v.z] { triangles.appendLE((f.isFinite ? f : 0).bitPattern) } }
                    triangles.appendLE(UInt16(0))
                    count += 1
                }
            }
        }
        var head = Array(("VisionStage STL " + header).utf8.prefix(80))
        head += Array(repeating: UInt8(0x20), count: 80 - head.count)
        var out = Data(head)
        out.appendLE(count)
        out.append(triangles)
        return out
    }
}

/// Shortest round-trip text for a number ("0" for zero and non-finite values).
func num(_ v: Float) -> String { num(Double(v), float: true) }

func num(_ v: Double, float: Bool = false) -> String {
    guard v.isFinite, v != 0 else { return "0" }
    if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
    return float ? Float(v).description : v.description
}
