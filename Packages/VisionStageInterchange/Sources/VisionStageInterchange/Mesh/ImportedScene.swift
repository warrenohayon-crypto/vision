import Foundation
import simd
import VisionStageCore

/// A format-neutral 3D scene, as a mesh loader read it: a node tree, meshes and materials, all
/// still in the **source space** (the file's units and up-axis). I-06.
///
/// Loaders (Model I/O, GLTFKit2, Assimp in `VisionStageMeshImport`, or anything that parses
/// bytes) fill this in. ``MeshSceneBuilder`` turns it into document content: it converts units
/// and axes once, assigns stable IDs and writes the report. Keeping this step pure Swift means
/// the MVR importer (in this module) can use any injected loader for its embedded meshes.
public struct ImportedScene: Sendable {
    /// A material, reduced to what the document stores.
    public struct Material: Sendable, Equatable {
        public var name: String
        /// Linear RGBA, 0…1.
        public var baseColor: SIMD4<Double>
        public var metallic: Double
        public var roughness: Double
        public var emissiveColor: SIMD3<Double>?
        /// The texture's file name or URI as the file states it (not loaded).
        public var baseColorTexture: String?

        public init(name: String, baseColor: SIMD4<Double> = SIMD4(0.8, 0.8, 0.8, 1), metallic: Double = 0,
                    roughness: Double = 0.5, emissiveColor: SIMD3<Double>? = nil, baseColorTexture: String? = nil) {
            self.name = name; self.baseColor = baseColor; self.metallic = metallic; self.roughness = roughness
            self.emissiveColor = emissiveColor; self.baseColorTexture = baseColorTexture
        }
    }

    /// A triangle mesh with one or more parts, each drawn with one material.
    public struct Mesh: Sendable, Equatable {
        public struct Part: Sendable, Equatable {
            /// Index into ``ImportedScene/materials``; nil = default material.
            public var material: Int?
            /// Triangle list into the mesh's vertex arrays.
            public var indices: [UInt32]

            public init(material: Int?, indices: [UInt32]) {
                self.material = material; self.indices = indices
            }
        }

        public var name: String
        public var positions: [SIMD3<Float>]
        /// Empty, or one per position.
        public var normals: [SIMD3<Float>]
        /// Empty, or one per position.
        public var uvs: [SIMD2<Float>]
        public var parts: [Part]

        public init(name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], parts: [Part]) {
            self.name = name; self.positions = positions; self.normals = normals; self.uvs = uvs; self.parts = parts
        }

        public var triangleCount: Int { parts.reduce(0) { $0 + $1.indices.count / 3 } }
    }

    /// A node of the file's hierarchy.
    public struct Node: Sendable, Equatable {
        public var name: String
        /// Local transform relative to the parent, in source units and axes.
        public var transform: simd_double4x4
        /// Indices into ``ImportedScene/meshes`` drawn at this node (several nodes may share one).
        public var meshes: [Int]
        public var children: [Node]

        public init(name: String, transform: simd_double4x4 = matrix_identity_double4x4, meshes: [Int] = [], children: [Node] = []) {
            self.name = name; self.transform = transform; self.meshes = meshes; self.children = children
        }

        /// The number of nodes in this subtree, including this one.
        public var subtreeCount: Int { 1 + children.reduce(0) { $0 + $1.subtreeCount } }
    }

    public var roots: [Node]
    public var meshes: [Mesh]
    public var materials: [Material]

    /// The length unit the file states (USD `metersPerUnit`, FBX `UnitScaleFactor`) or the format
    /// fixes (glTF: metres). nil = the file does not say, so ``fallbackSpace`` is assumed.
    public var fileUnit: LinearUnit?
    /// The up-axis the file states or the format fixes; nil = not stated.
    public var fileUpAxis: UpAxis?
    /// What to assume for whatever the file does not state.
    public var fallbackSpace: SourceSpace

    /// What the loader itself converted, approximated or dropped, and notes about the file
    /// (generator, unit metadata). Merged into the import report.
    public var report: InterchangeReport

    public init(roots: [Node] = [], meshes: [Mesh] = [], materials: [Material] = [], fileUnit: LinearUnit? = nil,
                fileUpAxis: UpAxis? = nil, fallbackSpace: SourceSpace = SourceSpace(unit: .metre, upAxis: .y),
                report: InterchangeReport) {
        self.roots = roots; self.meshes = meshes; self.materials = materials
        self.fileUnit = fileUnit; self.fileUpAxis = fileUpAxis; self.fallbackSpace = fallbackSpace; self.report = report
    }

    public var nodeCount: Int { roots.reduce(0) { $0 + $1.subtreeCount } }
    public var triangleCount: Int { meshes.reduce(0) { $0 + $1.triangleCount } }

    /// Source-space bounds of every mesh drawn by a node (transforms applied), or nil if nothing is drawn.
    public var sourceBounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        func walk(_ node: Node, _ parent: simd_double4x4) {
            let world = parent * node.transform
            for m in node.meshes where meshes.indices.contains(m) {
                for p in meshes[m].positions {
                    let w = world * SIMD4(SIMD3<Double>(p), 1)
                    lo = simd_min(lo, SIMD3(w.x, w.y, w.z)); hi = simd_max(hi, SIMD3(w.x, w.y, w.z))
                }
            }
            for c in node.children { walk(c, world) }
        }
        for r in roots { walk(r, matrix_identity_double4x4) }
        return lo.x.isFinite ? (lo, hi) : nil
    }

    /// Problems that make the scene unusable as is (indices out of range, attribute counts).
    public var dataIssues: [String] {
        var issues: [String] = []
        for (i, m) in meshes.enumerated() {
            if !m.normals.isEmpty && m.normals.count != m.positions.count { issues.append("mesh \(i): normal count mismatch") }
            if !m.uvs.isEmpty && m.uvs.count != m.positions.count { issues.append("mesh \(i): uv count mismatch") }
            for p in m.parts {
                if p.indices.count % 3 != 0 { issues.append("mesh \(i): index count not a multiple of 3") }
                if let bad = p.indices.first(where: { Int($0) >= m.positions.count }) { issues.append("mesh \(i): index \(bad) out of range") }
                if let mat = p.material, !materials.indices.contains(mat) { issues.append("mesh \(i): material \(mat) out of range") }
            }
        }
        func walk(_ n: Node) {
            for m in n.meshes where !meshes.indices.contains(m) { issues.append("node \(n.name): mesh \(m) out of range") }
            n.children.forEach(walk)
        }
        roots.forEach(walk)
        return issues
    }
}

// MARK: - Unusable numbers (FIX-B)

extension ImportedScene {
    /// Largest coordinate or matrix entry kept, in source units. Beyond this, unit conversion and
    /// transform composition overflow `Float` (fuzzing found `nan`, `1e999` and `1e38` coordinates
    /// passing straight through STL, OBJ, USDA and 3DS loaders).
    static let maximumMagnitude: Float = 1e12

    /// The scene with non-finite or absurd numbers removed, and a report of what went:
    /// - a vertex with an unusable position is moved to the origin and every triangle using it is
    ///   dropped (reported as lost "triangle");
    /// - an unusable normal becomes zero, an unusable UV becomes (0, 0);
    /// - a node transform with an unusable entry becomes the identity (reported as lost "transform").
    func withUsableNumbers() -> ImportedScene {
        var scene = self
        let limit = Self.maximumMagnitude
        func usable(_ v: SIMD3<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite && simd_reduce_max(simd_abs(v)) <= limit }
        var droppedTriangles = 0, fixedAttributes = 0, fixedTransforms = 0
        for m in scene.meshes.indices {
            let bad = scene.meshes[m].positions.indices.filter { !usable(scene.meshes[m].positions[$0]) }
            if !bad.isEmpty {
                let badSet = Set(bad.map(UInt32.init))
                for i in bad { scene.meshes[m].positions[i] = .zero }
                for p in scene.meshes[m].parts.indices {
                    let old = scene.meshes[m].parts[p].indices
                    var kept: [UInt32] = []
                    kept.reserveCapacity(old.count)
                    var t = 0
                    while t + 2 < old.count {
                        if badSet.contains(old[t]) || badSet.contains(old[t + 1]) || badSet.contains(old[t + 2]) {
                            droppedTriangles += 1
                        } else {
                            kept += old[t...(t + 2)]
                        }
                        t += 3
                    }
                    scene.meshes[m].parts[p].indices = kept
                }
            }
            for i in scene.meshes[m].normals.indices where !usable(scene.meshes[m].normals[i]) {
                scene.meshes[m].normals[i] = .zero; fixedAttributes += 1
            }
            for i in scene.meshes[m].uvs.indices {
                let uv = scene.meshes[m].uvs[i]
                if !(uv.x.isFinite && uv.y.isFinite && abs(uv.x) <= limit && abs(uv.y) <= limit) { scene.meshes[m].uvs[i] = .zero; fixedAttributes += 1 }
            }
        }
        func fix(_ node: inout Node) {
            let m = node.transform
            let ok = (0..<4).allSatisfy { c in (0..<4).allSatisfy { m[c][$0].isFinite && abs(m[c][$0]) <= Double(limit) } }
            if !ok { node.transform = matrix_identity_double4x4; fixedTransforms += 1 }
            for c in node.children.indices { fix(&node.children[c]) }
        }
        for r in scene.roots.indices { fix(&scene.roots[r]) }
        if droppedTriangles > 0 {
            scene.report.lost("triangle", count: droppedTriangles, message: "Triangles with a vertex at an unusable position (not a number, or beyond \(Int(limit)) units) were dropped.")
        }
        if fixedAttributes > 0 {
            scene.report.note("\(fixedAttributes) normal(s) or texture coordinate(s) that were not numbers were reset.", severity: .warning)
        }
        if fixedTransforms > 0 {
            scene.report.lost("transform", count: fixedTransforms, message: "Node transforms with unusable numbers were replaced by no transform.")
        }
        return scene
    }
}
