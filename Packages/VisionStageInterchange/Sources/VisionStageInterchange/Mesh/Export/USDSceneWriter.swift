import Foundation
import simd
import VisionStageCore

/// Writes an ``ExportScene`` as a USDA text layer, and packs it as USDZ.
///
/// Why text USD written by hand (R-03): Model I/O cannot write USDZ, and its USD export authors no
/// `metersPerUnit`, so every reader takes the file for centimetres (R-03 §3.2). RealityKit's
/// entity export would need RealityKit entities, which only the renderer builds. A USDA layer is
/// plain text we control completely, deterministic and testable on any platform; USDZ allows a
/// `.usda` root layer, and `usdchecker --arkit` accepts it (I-07 report).
///
/// - Stage metadata: `defaultPrim`, `metersPerUnit` and `upAxis` are always authored, from the
///   scene's space (USD treats an unauthored `metersPerUnit` as centimetres).
/// - Hierarchy: one `Xform` per node with a `matrix4d xformOp:transform`; meshes are `Mesh` prims
///   under their node, one per material part (each with only the vertices it uses), bound to a
///   `UsdPreviewSurface` material (`MaterialBindingAPI` applied).
/// - Prim names are made valid identifiers and unique among siblings.
/// - Sheared node matrices are baked into the meshes below them (``ExportScene/bakingNonTRS()``):
///   RealityKit places a sheared `xformOp:transform` wrongly.
public enum USDSceneWriter {
    public static func usda(_ input: ExportScene, rootName: String = "Root", comment: String? = nil) -> String {
        let scene = input.bakingNonTRS()
        var out = "#usda 1.0\n(\n"
        if let comment { out += "    doc = \(quoted(comment))\n" }
        out += "    defaultPrim = \"\(identifier(rootName))\"\n"
        out += "    metersPerUnit = \(num(scene.space.unit.metresPerUnit))\n"
        out += "    upAxis = \"\(scene.space.upAxis == .y ? "Y" : "Z")\"\n)\n\n"
        let root = "/" + identifier(rootName)
        out += "def Xform \"\(identifier(rootName))\" (\n    kind = \"component\"\n)\n{\n"

        // Materials.
        let materialNames = uniqueIdentifiers(scene.materials.map(\.name))
        if !scene.materials.isEmpty {
            out += "    def Scope \"Materials\"\n    {\n"
            for (i, m) in scene.materials.enumerated() {
                out += material(m, name: materialNames[i], path: "\(root)/Materials/\(materialNames[i])", indent: 2)
            }
            out += "    }\n"
        }

        // Nodes.
        var used: Set<String> = ["Materials"]
        for r in scene.roots {
            let name = unique(identifier(scene.nodes[r].name), in: &used)
            writeNode(r, name: name, scene: scene, materialPaths: materialNames.map { "\(root)/Materials/\($0)" }, indent: 1, out: &out)
        }
        out += "}\n"
        return out
    }

    /// A USDZ package holding `fileName` (the USDA layer) as its root layer, stored and 64-byte
    /// aligned as the USDZ specification requires.
    public static func usdz(_ scene: ExportScene, layerName: String = "scene.usda", rootName: String = "Root", comment: String? = nil) throws -> Data {
        var zip = ZipWriter()
        try zip.add(layerName, Data(usda(scene, rootName: rootName, comment: comment).utf8), method: .store, alignment: 64)
        return try zip.finish()
    }

    // MARK: Prims

    static func writeNode(_ i: Int, name: String, scene: ExportScene, materialPaths: [String], indent: Int, out: inout String) {
        guard indent < 1000 else { return }
        let pad = String(repeating: "    ", count: indent)
        let node = scene.nodes[i]
        out += "\(pad)def Xform \"\(name)\"\n\(pad){\n"
        if node.transform != matrix_identity_double4x4 {
            let m = node.transform
            // USD matrices are row-major with row vectors: each simd column is a USD row.
            let rows = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].map { "(\(num($0.x)), \(num($0.y)), \(num($0.z)), \(num($0.w)))" }
            out += "\(pad)    matrix4d xformOp:transform = ( \(rows.joined(separator: ", ")) )\n"
            out += "\(pad)    uniform token[] xformOpOrder = [\"xformOp:transform\"]\n"
        }
        var used = Set<String>()
        if let m = node.mesh {
            let mesh = scene.meshes[m]
            for part in mesh.parts {
                let base = unique(identifier(mesh.name.isEmpty ? "Mesh" : mesh.name), in: &used)
                writeMesh(mesh, part: part, name: base, materialPath: materialPaths[part.material],
                          doubleSided: scene.materials[part.material].doubleSided || scene.materials[part.material].isTransparent,
                          indent: indent + 1, out: &out)
            }
        }
        for c in node.children {
            writeNode(c, name: unique(identifier(scene.nodes[c].name), in: &used), scene: scene, materialPaths: materialPaths,
                      indent: indent + 1, out: &out)
        }
        out += "\(pad)}\n"
    }

    static func writeMesh(_ mesh: ExportScene.Mesh, part: ExportScene.Mesh.Part, name: String, materialPath: String,
                          doubleSided: Bool, indent: Int, out: inout String) {
        let usable = part.indices.count - part.indices.count % 3
        guard usable >= 3 else { return }
        // Only the vertices this part uses, in first-use order.
        var remap: [UInt32: Int32] = [:]
        var order: [Int] = []
        var indices: [Int32] = []
        indices.reserveCapacity(usable)
        for i in part.indices.prefix(usable) {
            guard Int(i) < mesh.positions.count else { return }
            if let j = remap[i] { indices.append(j); continue }
            let j = Int32(order.count)
            remap[i] = j; order.append(Int(i)); indices.append(j)
        }
        let points = order.map { mesh.positions[$0] }
        var lo = points[0], hi = points[0]
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let pad = String(repeating: "    ", count: indent)
        out += "\(pad)def Mesh \"\(name)\" (\n\(pad)    prepend apiSchemas = [\"MaterialBindingAPI\"]\n\(pad))\n\(pad){\n"
        if doubleSided { out += "\(pad)    uniform bool doubleSided = 1\n" }
        out += "\(pad)    float3[] extent = [\(vec(lo)), \(vec(hi))]\n"
        out += "\(pad)    int[] faceVertexCounts = [\(Array(repeating: "3", count: usable / 3).joined(separator: ", "))]\n"
        out += "\(pad)    int[] faceVertexIndices = [\(indices.map { String($0) }.joined(separator: ", "))]\n"
        out += "\(pad)    rel material:binding = <\(materialPath)>\n"
        if mesh.normals.count == mesh.positions.count, let normals = GLTFSceneWriter.unitNormals(order.map { mesh.normals[$0] }, count: order.count) {
            out += "\(pad)    normal3f[] normals = [\(normals.map(vec).joined(separator: ", "))] (\n\(pad)        interpolation = \"vertex\"\n\(pad)    )\n"
        }
        out += "\(pad)    point3f[] points = [\(points.map(vec).joined(separator: ", "))]\n"
        out += "\(pad)    uniform token subdivisionScheme = \"none\"\n"
        out += "\(pad)}\n"
    }

    static func material(_ m: ExportScene.Material, name: String, path: String, indent: Int) -> String {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        func color(_ c: StageColor) -> String { "(\(num(clamp(c.red))), \(num(clamp(c.green))), \(num(clamp(c.blue))))" }
        let pad = String(repeating: "    ", count: indent)
        var s = "\(pad)def Material \"\(name)\"\n\(pad){\n"
        s += "\(pad)    token outputs:surface.connect = <\(path)/PreviewSurface.outputs:surface>\n\n"
        s += "\(pad)    def Shader \"PreviewSurface\"\n\(pad)    {\n"
        s += "\(pad)        uniform token info:id = \"UsdPreviewSurface\"\n"
        s += "\(pad)        color3f inputs:diffuseColor = \(color(m.baseColor))\n"
        if let e = m.emissive { s += "\(pad)        color3f inputs:emissiveColor = \(color(e))\n" }
        s += "\(pad)        float inputs:metallic = \(num(clamp(m.metallic)))\n"
        if m.isTransparent { s += "\(pad)        float inputs:opacity = \(num(clamp(m.baseColor.alpha)))\n" }
        s += "\(pad)        float inputs:roughness = \(num(clamp(m.roughness)))\n"
        s += "\(pad)        token outputs:surface\n"
        s += "\(pad)    }\n\(pad)}\n"
        return s
    }

    // MARK: Names and numbers

    static func vec(_ v: SIMD3<Float>) -> String { "(\(num(v.x)), \(num(v.y)), \(num(v.z)))" }

    /// A valid USD prim name: letters, digits and underscores, not starting with a digit.
    static func identifier(_ name: String) -> String {
        var s = ""
        for scalar in name.unicodeScalars {
            if scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_") { s.unicodeScalars.append(scalar) } else { s += "_" }
        }
        if s.isEmpty || s.allSatisfy({ $0 == "_" }) { s = "Object" }
        if let first = s.unicodeScalars.first, CharacterSet.decimalDigits.contains(first) { s = "_" + s }
        return s
    }

    static func unique(_ base: String, in used: inout Set<String>) -> String {
        var name = base, n = 1
        while !used.insert(name).inserted { name = "\(base)_\(n)"; n += 1 }
        return name
    }

    static func uniqueIdentifiers(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { unique(identifier($0), in: &used) }
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ") + "\""
    }
}
