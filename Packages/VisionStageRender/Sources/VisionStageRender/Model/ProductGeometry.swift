import Foundation
import simd
import VisionStageCore

/// The renderer's procedural product models as plain triangle data, for exporters (I-07).
///
/// It resolves a node exactly as ``DocumentRenderer`` does (``ProductModels/spec(for:accent:catalog:)``,
/// class colour, fixture colour) and builds the same primitives, but creates no entities, meshes
/// or materials: no RealityKit object is made, it is not tied to the main actor, and it runs
/// headless. Beams and effect primitives (plumes, light slabs) are left out; colours are
/// converted to linear light, as document materials store them.
public struct ProductGeometry: Sendable {
    /// One material's triangles, in the node's frame (model space: metres, Z up).
    public struct Part: Sendable {
        /// Linear colours. A base-colour alpha below 1 is a translucent canopy.
        public var material: StageMaterial
        /// Canopies and other see-through surfaces are drawn from both sides.
        public var doubleSided: Bool
        public var positions: [SIMD3<Float>]
        public var normals: [SIMD3<Float>]
        public var indices: [UInt32]
    }

    public var catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    // The renderer's defaults (``DocumentRenderer/defaultAccent`` and ``DocumentRenderer/defaultFixtureColor``,
    // repeated here because those are main-actor isolated).
    static let defaultAccent = RenderColor(red: 0.25, green: 0.55, blue: 1.0)
    static let defaultFixtureColor = RenderColor(red: 1, green: 0.95, blue: 0.85)

    /// What the renderer builds for this node, or nil when the node is drawn from document meshes
    /// (or not drawn from a product model at all).
    func spec(for node: StageNode, in document: StageDocument) -> ModelSpec? {
        let classColor = document.classes[node.classID]?.color.map(RenderColor.init(linear:))
        switch node.kind {
        case .parametric(let p) where p.importedGeometry.isEmpty:
            return ProductModels.spec(for: p, accent: classColor ?? Self.defaultAccent, catalog: catalog)
        case .fixture(let f) where f.geometry.isEmpty:
            let color = f.color.map(RenderColor.init(cie:)) ?? classColor ?? Self.defaultFixtureColor
            let type = f.gdtf.flatMap { document.fixtureTypes[$0.fixtureTypeID] }
            return ProductModels.spec(for: f, type: type, accent: color, catalog: catalog)
        default:
            return nil
        }
    }

    /// A key that is equal for nodes with identical product geometry (same shape, size, colour and
    /// rigging), so callers can build each model once. Nil when ``parts(for:in:)`` would be nil.
    public func modelKey(for node: StageNode, in document: StageDocument) -> String? {
        spec(for: node, in: document).map { String(describing: $0) }
    }

    /// The node's product model, merged per material, or nil (see ``modelKey(for:in:)``).
    public func parts(for node: StageNode, in document: StageDocument) -> [Part]? {
        guard let spec = spec(for: node, in: document) else { return nil }
        return ProductModels.make(spec).parts.compactMap { part -> Part? in
            guard !part.mesh.isEmpty, let (material, doubleSided) = Self.material(part.material) else { return nil }
            return Part(material: material, doubleSided: doubleSided, positions: part.mesh.positions,
                        normals: part.mesh.normals.count == part.mesh.positions.count ? part.mesh.normals : [],
                        indices: part.mesh.indices)
        }
    }

    /// The light cones the 3D view draws for this node's product model, in the node's frame (model
    /// space), or an empty list. Used by the photoreal render job (X1-01) to place a spot light where
    /// the 3D view shows a beam. Effect cones (hazer and jet plumes) are included too: the caller
    /// filters by product shape.
    public func beams(for node: StageNode, in document: StageDocument) -> [BeamHint] {
        guard let spec = spec(for: node, in: document) else { return [] }
        return ProductModels.make(spec).beams
    }

    /// The ID of materials made here: they are values for export, never added to a document.
    static let unsavedMaterialID = MaterialID(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))

    /// A document material for a renderer material key; nil for effects (not exported).
    static func material(_ key: MaterialKey) -> (StageMaterial, doubleSided: Bool)? {
        func name(_ prefix: String, _ c: RenderColor) -> String {
            let hex = [c.red, c.green, c.blue].map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
            return "\(prefix) \(hex)"
        }
        switch key {
        case let .pbr(c, roughness, metallic):
            return (StageMaterial(id: Self.unsavedMaterialID, name: name(metallic > 0.5 ? "Metal" : "Surface", c),
                                  baseColor: c.linear, metallic: Double(metallic), roughness: Double(roughness)), false)
        case let .translucent(c, roughness, opacity):
            var base = c.linear
            base.alpha = Double(min(max(opacity, 0), 1))
            return (StageMaterial(id: Self.unsavedMaterialID, name: name("Canopy", c), baseColor: base,
                                  roughness: Double(roughness)), true)
        case .glow(let c):
            return (StageMaterial(id: Self.unsavedMaterialID, name: name("Emitter", c), baseColor: c.linear,
                                  roughness: 1, emissiveColor: c.linear), false)
        case .document(let look):
            return (StageMaterial(id: Self.unsavedMaterialID, name: name("Material", look.baseColor),
                                  baseColor: look.baseColor.linear, metallic: Double(look.metallic), roughness: Double(look.roughness),
                                  emissiveColor: look.emissive?.linear), look.baseColor.alpha < 1)
        case .effect:
            return nil
        }
    }
}

extension RenderColor {
    /// The colour as linear light (``RenderColor`` holds sRGB-encoded components).
    var linear: StageColor {
        func decode(_ v: Float) -> Double {
            let v = Double(min(max(v, 0), 1))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return StageColor(red: decode(red), green: decode(green), blue: decode(blue), alpha: Double(min(max(alpha, 0), 1)))
    }
}
