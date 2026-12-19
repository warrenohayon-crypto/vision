import Foundation
import simd

/// The geometry of a parametric object as simple primitives with materials (card D1-02): what an
/// LED wall (``LEDWallLayout``) or a line array (``LineArrayLayout``) is drawn from. The renderer,
/// the exporters (DXF, MVR, glTF/USDZ) and the plan read this one model, so they all show the same
/// object. Local frame: model space, metres, Z up, front (audience side) towards −Y.
///
/// Primitives reuse ``DeckLayout/Shape`` (boxes, tubes, quads).
public struct ParametricModel: Sendable, Equatable {
    public struct Material: Sendable, Hashable {
        public var name: String
        /// Linear colour.
        public var color: StageColor
        public var metallic: Double
        public var roughness: Double
        /// 0–1; below 1 the material is drawn translucent (visual aids).
        public var opacity: Double

        public init(name: String, color: StageColor, metallic: Double = 0, roughness: Double = 0.6, opacity: Double = 1) {
            self.name = name; self.color = color; self.metallic = metallic; self.roughness = roughness; self.opacity = opacity
        }
    }

    public enum Role: String, Sendable, Hashable {
        /// Physical parts: drawn, hit-tested and exported.
        case solid
        /// Visual aids (coverage wedges, aiming lines): drawn in 3D only, never hit-tested,
        /// selected or exported as geometry.
        case overlay
    }

    public struct Primitive: Sendable, Equatable {
        /// Index into ``ParametricModel/materials``.
        public var material: Int
        /// Hit-box group: primitives of one group get one hit box.
        public var group: Int
        public var role: Role
        public var shape: DeckLayout.Shape

        public init(material: Int, group: Int = 0, role: Role = .solid, shape: DeckLayout.Shape) {
            self.material = material; self.group = group; self.role = role; self.shape = shape
        }
    }

    /// A flat rectangle that carries content (an LED wall's face): corners counter-clockwise seen
    /// from the front (bottom left, bottom right, top right, top left) and the horizontal texture
    /// range it shows (v runs 0 at the bottom to 1 at the top).
    public struct ContentFace: Sendable, Equatable {
        public var corners: [SIMD3<Double>]
        public var u: ClosedRange<Double>

        public init(corners: [SIMD3<Double>], u: ClosedRange<Double>) { self.corners = corners; self.u = u }
    }

    /// A line for the plan view (local frame; the plan projects it).
    public struct Segment: Sendable, Equatable {
        public var a: SIMD3<Double>
        public var b: SIMD3<Double>
        public init(_ a: SIMD3<Double>, _ b: SIMD3<Double>) { self.a = a; self.b = b }
    }

    public var materials: [Material] = []
    public var primitives: [Primitive] = []
    public var contentFaces: [ContentFace] = []
    /// Detail lines for the plan view (cabinet joints, box outlines, aiming line).
    public var planSegments: [Segment] = []

    public init() {}

    /// Adds a material (or finds an equal one) and returns its index.
    public mutating func material(_ m: Material) -> Int {
        if let i = materials.firstIndex(of: m) { return i }
        materials.append(m)
        return materials.count - 1
    }

    public mutating func add(_ shape: DeckLayout.Shape, material: Int, group: Int = 0, role: Role = .solid) {
        primitives.append(Primitive(material: material, group: group, role: role, shape: shape))
    }

    /// The materials used by solid primitives, in material order (the slots of ``mesh(id:name:)``).
    public var solidMaterials: [Int] {
        let used = Set(primitives.filter { $0.role == .solid }.map(\.material))
        return materials.indices.filter(used.contains)
    }

    /// The solid parts as one triangle mesh (local frame, Z up): one part per used material, its
    /// `materialSlot` the index into ``solidMaterials``. Overlays are left out.
    public func mesh(id: MeshID = MeshID(), name: String) -> StageMesh {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], parts: [StageMesh.Part] = []
        for (slot, material) in solidMaterials.enumerated() {
            var indices: [UInt32] = []
            for prim in primitives where prim.role == .solid && prim.material == material {
                DeckLayout.triangulate(prim.shape, positions: &positions, normals: &normals, indices: &indices)
            }
            parts.append(StageMesh.Part(materialSlot: slot, indices: indices))
        }
        return StageMesh(id: id, name: name, positions: positions, normals: normals, parts: parts)
    }

    /// The box around the solid primitives' corners (local frame); nil when there are none.
    public var solidBounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        let mesh = mesh(name: "")
        guard let first = mesh.positions.first else { return nil }
        var lo = SIMD3<Double>(first), hi = lo
        for p in mesh.positions { lo = simd_min(lo, SIMD3<Double>(p)); hi = simd_max(hi, SIMD3<Double>(p)) }
        return (lo, hi)
    }
}

extension ParametricModel {
    /// The model of a parametric LED wall or line array, nil for other objects (decks keep their
    /// own ``DeckLayout``). Objects with imported geometry have none.
    public static func model(for p: ParametricObject, catalog: ProductCatalog = .bundled) -> ParametricModel? {
        guard p.importedGeometry.isEmpty else { return nil }
        if let wall = LEDWallParameters(p, catalog: catalog) { return LEDWallLayout(wall).model }
        if let array = LineArrayParameters(p, catalog: catalog) { return LineArrayLayout(array).model }
        return nil
    }

    /// The model of a node (see ``model(for:catalog:)``).
    public static func model(for node: StageNode, catalog: ProductCatalog = .bundled) -> ParametricModel? {
        node.kind.parametric.flatMap { model(for: $0, catalog: catalog) }
    }

    /// True for a parametric LED wall or line array (card D1-02).
    public static func isD1_02Object(_ p: ParametricObject) -> Bool {
        LEDWallParameters.isParametricWall(p) || LineArrayParameters.isParametricArray(p)
    }
}

/// Small helpers shared by the D1-02 parameter types.
enum ParameterReading {
    static func clamp(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
        v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
    }

    static func number(_ v: [String: PropertyValue], _ key: String) -> Double? {
        v[key]?.doubleValue.flatMap { $0.isFinite ? $0 : nil }
    }

    /// The first number in `text` before `unit` ("Pitch 2.84 mm" → 2.84 for "mm").
    static func number(in text: String, before unit: String) -> Double? {
        let pattern = #"(\d+(?:[.,]\d+)?)\s*"# + NSRegularExpression.escapedPattern(for: unit)
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let number = text[range].prefix { $0.isNumber || $0 == "." || $0 == "," }
        return Double(number.replacingOccurrences(of: ",", with: "."))
    }
}
