import Foundation
import simd
import VisionStageCore

/// A format-neutral scene for the generic 3D exporters (I-07): a node tree, meshes shared between
/// nodes, and materials. ``ExportSceneBuilder`` makes one from a document (in model space: metres,
/// Z up); ``converted(to:)`` moves it into a file's space; each writer (glTF, USD, OBJ, STL) only
/// serialises it.
public struct ExportScene: Sendable {
    /// A PBR material (the subset glTF, UsdPreviewSurface and MTL share). Colours are linear.
    public struct Material: Sendable, Hashable {
        public var name: String
        /// Linear RGB; alpha below 1 makes the material transparent.
        public var baseColor: StageColor
        public var metallic: Double
        public var roughness: Double
        /// Linear RGB, nil = none.
        public var emissive: StageColor?
        public var doubleSided: Bool

        public init(name: String, baseColor: StageColor, metallic: Double = 0, roughness: Double = 0.5,
                    emissive: StageColor? = nil, doubleSided: Bool = false) {
            self.name = name; self.baseColor = baseColor; self.metallic = metallic; self.roughness = roughness
            self.emissive = emissive; self.doubleSided = doubleSided
        }

        public init(_ m: StageMaterial) {
            self.init(name: m.name, baseColor: m.baseColor, metallic: m.metallic, roughness: m.roughness,
                      emissive: m.emissiveColor, doubleSided: m.baseColor.alpha < 1)
        }

        public var isTransparent: Bool { baseColor.alpha < 1 }

        public static let fallback = Material(name: "Default", baseColor: StageColor(red: 0.6, green: 0.6, blue: 0.6))
    }

    /// Triangles with one vertex array shared by all parts; each part has one material.
    public struct Mesh: Sendable {
        public struct Part: Sendable {
            /// Index into ``ExportScene/materials``.
            public var material: Int
            public var indices: [UInt32]
            public init(material: Int, indices: [UInt32]) { self.material = material; self.indices = indices }
        }

        public var name: String
        public var positions: [SIMD3<Float>]
        /// Empty, or one unit normal per position.
        public var normals: [SIMD3<Float>]
        public var parts: [Part]

        public init(name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>], parts: [Part]) {
            self.name = name; self.positions = positions; self.normals = normals; self.parts = parts
        }

        public var triangleCount: Int { parts.reduce(0) { $0 + $1.indices.count / 3 } }

        /// The mesh with every position transformed by `m` (normals by its inverse transpose).
        /// A mirroring `m` (negative determinant) reverses the winding, so faces keep facing out.
        public func transformed(by m: simd_double4x4) -> Mesh {
            var out = self
            out.positions = positions.map { p in
                let q = m * SIMD4<Double>(SIMD3<Double>(p), 1)
                return SIMD3<Float>(Float(q.x), Float(q.y), Float(q.z))
            }
            let linear = simd_double3x3(m.columns.0.xyz3, m.columns.1.xyz3, m.columns.2.xyz3)
            let normalMatrix = linear.inverse.transpose
            out.normals = normals.map { n in
                let v = normalMatrix * SIMD3<Double>(n)
                let l = simd_length(v)
                return l > 0 ? SIMD3<Float>(v / l) : SIMD3<Float>(n)
            }
            if linear.determinant < 0 {
                out.parts = parts.map { part in
                    var flipped = part.indices
                    var i = 0
                    while i + 2 < flipped.count { flipped.swapAt(i + 1, i + 2); i += 3 }
                    return Part(material: part.material, indices: flipped)
                }
            }
            return out
        }
    }

    public struct Node: Sendable {
        public var name: String
        /// Relative to the parent (or to the scene for a root).
        public var transform: simd_double4x4
        /// Index into ``ExportScene/meshes``, drawn in this node's frame.
        public var mesh: Int?
        public var children: [Int]
        /// The document node this came from (nil for an item or symbol-content helper node).
        public var sourceID: NodeID?

        public init(name: String, transform: simd_double4x4 = matrix_identity_double4x4, mesh: Int? = nil,
                    children: [Int] = [], sourceID: NodeID? = nil) {
            self.name = name; self.transform = transform; self.mesh = mesh; self.children = children; self.sourceID = sourceID
        }
    }

    public var nodes: [Node] = []
    public var roots: [Int] = []
    public var meshes: [Mesh] = []
    public var materials: [Material] = []
    /// The space positions and transforms are in.
    public var space: SourceSpace = .model

    public init() {}

    // MARK: Spaces

    /// The scene in another space: every transform conjugated (`C·T·C⁻¹`) and every mesh
    /// converted with `C`, so world positions become `C·(T₁·T₂·…·p)` (see ``CoordinateConversion``).
    public func converted(to target: SourceSpace) -> ExportScene {
        guard target != space else { return self }
        let c = CoordinateConversion(from: target).inverse.after(CoordinateConversion(from: space))
        var out = self
        out.space = target
        if c.isIdentity { return out }
        let cm = c.matrix, ci = c.inverse.matrix
        for i in out.nodes.indices { out.nodes[i].transform = cm * out.nodes[i].transform * ci }
        for i in out.meshes.indices {
            out.meshes[i].positions = meshes[i].positions.map { SIMD3<Float>(c.point(SIMD3<Double>($0))) }
            out.meshes[i].normals = meshes[i].normals.map { SIMD3<Float>(c.direction(SIMD3<Double>($0))) }
        }
        return out
    }

    // MARK: Walking

    /// Calls `body` for every node that draws a mesh, with the node's world matrix, in depth-first order.
    public func forEachPlacedMesh(_ body: (_ node: Int, _ mesh: Int, _ world: simd_double4x4) throws -> Void) rethrows {
        func visit(_ i: Int, _ parent: simd_double4x4, depth: Int) throws {
            guard depth < 1024 else { return }
            let world = parent * nodes[i].transform
            if let m = nodes[i].mesh { try body(i, m, world) }
            for c in nodes[i].children { try visit(c, world, depth: depth + 1) }
        }
        for r in roots { try visit(r, matrix_identity_double4x4, depth: 0) }
    }

    /// World-space bounds of all placed meshes, nil if there are none.
    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        forEachPlacedMesh { _, m, world in
            for p in meshes[m].positions {
                let q = world * SIMD4<Double>(SIMD3<Double>(p), 1)
                lo = simd_min(lo, q.xyz3); hi = simd_max(hi, q.xyz3)
            }
        }
        return lo.x.isFinite ? (lo, hi) : nil
    }

    public var placedTriangleCount: Int {
        var n = 0
        forEachPlacedMesh { _, m, _ in n += meshes[m].triangleCount }
        return n
    }

    /// The node path from a root to node `index` (names), for unique naming in flat formats.
    func depthFirstOrder() -> [Int] {
        var out: [Int] = []
        func visit(_ i: Int, depth: Int) {
            guard depth < 1024 else { return }
            out.append(i)
            for c in nodes[i].children { visit(c, depth: depth + 1) }
        }
        for r in roots { visit(r, depth: 0) }
        return out
    }
}

// MARK: - Transforms

extension ExportScene {
    struct TRS { var translation: SIMD3<Double>; var rotation: simd_quatd; var scale: SIMD3<Double> }

    /// Splits a matrix into translation, rotation and scale; nil if it has shear, a projective row,
    /// a zero scale or non-finite values.
    static func decompose(_ m: simd_double4x4) -> TRS? {
        let c0 = m.columns.0.xyz3, c1 = m.columns.1.xyz3, c2 = m.columns.2.xyz3
        guard m.columns.0.w == 0, m.columns.1.w == 0, m.columns.2.w == 0, m.columns.3.w == 1,
              [c0, c1, c2, m.columns.3.xyz3].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        var scale = SIMD3(simd_length(c0), simd_length(c1), simd_length(c2))
        guard scale.min() > 1e-12 else { return nil }
        let linear = simd_double3x3(c0, c1, c2)
        if linear.determinant < 0 { scale.x = -scale.x }
        let r = simd_double3x3(c0 / scale.x, c1 / scale.y, c2 / scale.z)
        let rtr = r.transpose * r
        let identity = matrix_identity_double3x3
        for i in 0..<3 { for j in 0..<3 where abs(rtr[i][j] - identity[i][j]) > 1e-6 { return nil } }
        return TRS(translation: m.columns.3.xyz3, rotation: simd_normalize(simd_quatd(r)), scale: scale)
    }

    /// The scene with every non-TRS node matrix pushed down: such a node gets the identity, its
    /// meshes are baked with the matrix, and its children inherit it. glTF forbids such matrices,
    /// and RealityKit mis-places a sheared USD `xformOp:transform`, so both writers call this.
    public func bakingNonTRS() -> ExportScene {
        let scene = self
        guard scene.nodes.contains(where: { Self.decompose($0.transform) == nil }) else { return scene }
        var out = scene
        func visit(_ i: Int, pending: simd_double4x4, depth: Int) {
            guard depth < 1024 else { return }
            let effective = pending * out.nodes[i].transform
            var childPending = matrix_identity_double4x4
            if Self.decompose(effective) != nil {
                out.nodes[i].transform = effective
            } else {
                out.nodes[i].transform = matrix_identity_double4x4
                childPending = effective
                if let m = out.nodes[i].mesh {
                    out.meshes.append(scene.meshes[m].transformed(by: effective))
                    out.nodes[i].mesh = out.meshes.count - 1
                }
            }
            for c in out.nodes[i].children { visit(c, pending: childPending, depth: depth + 1) }
        }
        for r in out.roots { visit(r, pending: matrix_identity_double4x4, depth: 0) }
        return out
    }
}

extension SIMD4 where Scalar == Double {
    var xyz3: SIMD3<Double> { SIMD3(x, y, z) }
}
