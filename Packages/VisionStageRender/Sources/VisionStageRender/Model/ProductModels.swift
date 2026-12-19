import Foundation
import RealityKit
import simd
import VisionStageCore

/// Everything a procedural product model is built from. Two nodes with equal specs share one mesh.
public struct ModelSpec: Sendable, Hashable {
    /// Nil draws a plain box of the size.
    public var shape: CatalogShape?
    /// Metres: `width` along X, `height` up, `depth` front to back (the catalog's names).
    public var width: Float
    public var height: Float
    public var depth: Float
    public var accent: RenderColor
    public var quantity: Int
    /// Flown or hung. Hanging light fixtures always are: their geometry follows GDTF (see ``ProductModels``).
    public var elevated: Bool
    /// A parametric deck (D1-01), drawn from its layout instead of ``shape``.
    public var deck: DeckParameters?
    /// A parametric LED wall or line array (D1-02), drawn from its core model instead of ``shape``.
    public var parametric: ParametricSpec?

    public init(shape: CatalogShape?, width: Float, height: Float, depth: Float, accent: RenderColor,
                quantity: Int = 1, elevated: Bool = false, deck: DeckParameters? = nil, parametric: ParametricSpec? = nil) {
        self.shape = shape; self.width = width; self.height = height; self.depth = depth
        self.accent = accent; self.quantity = quantity; self.elevated = elevated; self.deck = deck
        self.parametric = parametric
    }

    /// Lighting and SFX shapes (MVR fixtures): their hit and selection box is the product's own size,
    /// not the visual bounds, so beams and plumes don't count.
    var isFixtureShape: Bool { shape?.objectType == .fixture }

    /// Turned upside down: hung lights and anything set to hang, except line arrays (they have their
    /// own hung layout), as in the app's `StageEntityBuilder.isFlipped`.
    var isFlipped: Bool { elevated && shape != .lineArrayBox }

    /// Structures you can stand under or inside, which get per-part hit boxes.
    var isStructural: Bool {
        // A parametric deck: its top, its legs and its rails are separate parts, so the air above
        // the top (performers, fixtures on stands) stays free for taps.
        if deck != nil || parametric != nil { return true }
        switch shape {
        case .roofSystem, .mobileStage, .tent: return true
        default: return HitRules.isLarge([width, height, depth])
        }
    }
}

/// A product model ready for the renderer, in the node's frame (model metres, Z up).
struct ProceduralModel {
    /// Geometry merged per material.
    var parts: [(material: MaterialKey, mesh: MeshData)]
    var hit: HitShape
    /// The box the selection highlight goes around: the physical object, without beams.
    var selectionBounds: BoundingBox
    var beams: [BeamHint]
}

/// Builds product models and resolves document nodes to ``ModelSpec``s.
///
/// **Fixture convention (decided here, F-07):** a light fixture that hangs (moving heads, pars, battens,
/// strobes, blinders, profiles, fresnels, lasers, tubes, panels: the app's `hangableShapes`) has its origin
/// at the mounting point, with the body below it and the beam along local −Z, as in GDTF. The demo rig
/// hangs its fixtures this way at identity rotation just under the truss. Such a fixture standing on the
/// floor needs a 180° rotation (about X) in its transform; the renderer does not guess from height as
/// the Phase 0 app did. Floor equipment (followspots, hazers, SFX units) stands on its origin.
enum ProductModels {
    /// Light fixtures that are rigged hanging (the app's `StageEntityBuilder.hangableShapes`).
    static let hangableShapes: Set<CatalogShape> = [
        .movingHead, .movingHeadWash, .movingBar, .parCan, .ledPar, .ledBatten,
        .strobe, .blinder, .profileSpot, .fresnel, .laser, .tube, .panel,
    ]

    static func make(_ spec: ModelSpec) -> ProceduralModel {
        let flip = spec.isFlipped ? simd_float4x4(simd_quatf(angle: .pi, axis: [1, 0, 0])) : matrix_identity_float4x4
        let b = ModelBuilder(base: flip)
        if let deck = spec.deck {
            DeckShapes.build(DeckLayout(deck), b)
        } else if let parametric = spec.parametric {
            ParametricShapes.build(parametric.model, b)
        } else {
            ProductShapes.build(spec.shape, b, w: spec.width, h: spec.height, d: spec.depth,
                                accent: spec.accent, quantity: max(1, spec.quantity), elevated: spec.elevated)
        }
        // Hit boxes and selection bounds are worked out in the app's (Y-up) container frame, as in
        // `StageEntityBuilder.build`, then everything is turned into the node's Z-up frame.
        let size = SIMD3(spec.width, spec.height, spec.depth)
        let solid = b.primitives.filter { $0.role != .effect }.reduce(BoundingBox()) { $0.union($1.bounds) }
        var hit: HitShape?
        if !spec.isFixtureShape && spec.isStructural {
            let parts = HitRules.partBounds(b.primitives)
            if !parts.isEmpty { hit = HitShape(boxes: parts, minSize: HitRules.minPartThickness, keepsRealMinimum: false) }
        }
        let fixtureCentre = SIMD3<Float>(0, spec.isFlipped ? -spec.height / 2 : spec.height / 2, 0)
        if hit == nil {
            let extents = spec.isFixtureShape ? size : solid.extents
            let capped = simd_min(extents, SIMD3(30, 12, 30))
            let centre = spec.isFixtureShape ? fixtureCentre : solid.center
            hit = HitShape(boxes: [BoundingBox(min: centre - capped / 2, max: centre + capped / 2)],
                           minSize: HitRules.minHitSize, keepsRealMinimum: true)
        }
        let selection = spec.isFixtureShape
            ? BoundingBox(min: fixtureCentre - size / 2, max: fixtureCentre + size / 2) : solid

        var merged: [MaterialKey: MeshData] = [:]
        var order: [MaterialKey] = []
        for p in b.primitives {
            if merged[p.material] == nil { order.append(p.material); merged[p.material] = MeshData() }
            merged[p.material]!.append(p.mesh, transform: builderToModel)
        }
        return ProceduralModel(parts: order.map { ($0, merged[$0]!) },
                               hit: hit!.transformed(by: builderToModel),
                               selectionBounds: selection.transformed(by: builderToModel),
                               beams: b.beams.map { $0.transformed(by: builderToModel) })
    }

    // MARK: Resolving document nodes

    /// Default sizes (width, height, depth) for parametric types without a catalog product.
    static func defaultShape(for typeID: ParametricTypeID) -> (CatalogShape?, SIMD3<Float>) {
        switch typeID {
        case .deck: (.stageDeck, [2, 0.4, 1])
        case .stairs: (.stairs, [1, 1, 1.2])
        case .truss: (.boxTruss, [3, 0.29, 0.29])
        case .roof: (.roofSystem, [14, 9, 12])
        case .tent: (.tent, [3, 3, 3])
        case .support: (.chainHoist, [0.3, 0.55, 0.3])
        case .videoScreen: (.ledPanel, [3, 2, 0.1])
        case .projector: (.projector, [0.5, 0.25, 0.6])
        case .barrier: (.barrier, [1.2, 1.2, 1.0])
        case .mobileStage: (.mobileStage, [10, 8, 8])
        default: (nil, [0.5, 0.5, 0.5])
        }
    }

    /// Box-truss profile sizes by common name (metres). The table lives in the core
    /// (`TrussSection`), so truss snapping puts fixtures on the chords drawn here (D5-01).
    static func trussProfileSize(_ name: String) -> Float? {
        TrussSection.profileSize(named: name).map(Float.init)
    }

    /// The spec for a parametric node: parameters first, then the catalog product, then type defaults.
    /// Unknown catalog IDs fall back to the type defaults.
    static func spec(for p: ParametricObject, accent: RenderColor, catalog: ProductCatalog) -> ModelSpec {
        if let deck = DeckParameters(p) {
            // The accent does not colour a parametric deck: keep it out of the key so class colour
            // edits don't rebuild it.
            return ModelSpec(shape: .stageDeck, width: Float(deck.width), height: Float(deck.maxHeight), depth: Float(deck.depth),
                             accent: RenderColor(white: 0), deck: deck)
        }
        // Parametric LED walls and line arrays (D1-02): the model is drawn from the parameters (the
        // wall's content is a separate entity); the accent does not colour them.
        if let wall = LEDWallParameters(p, catalog: catalog) {
            let l = LEDWallLayout(wall)
            return ModelSpec(shape: .ledPanel, width: Float(l.overallWidth), height: Float(l.topHeight), depth: Float(l.overallDepth),
                             accent: RenderColor(white: 0), parametric: ParametricSpec.ledWall(wall).meshKey)
        }
        if let array = LineArrayParameters(p, catalog: catalog) {
            let l = LineArrayLayout(array)
            return ModelSpec(shape: .lineArrayBox, width: Float(l.overallWidth), height: Float(array.trimHeight),
                             depth: Float(l.overallDepth), accent: RenderColor(white: 0), parametric: .lineArray(l.parameters))
        }
        let product = p.catalogProductID.flatMap { catalog.product(id: $0) }
        var (shape, size) = defaultShape(for: p.typeID)
        if let product {
            shape = product.shape
            size = SIMD3(Float(product.width), Float(product.height), Float(product.depth))
        }
        func length(_ key: String) -> Float? { p.parameters[key]?.doubleValue.map(Float.init).flatMap { $0 > 0 ? $0 : nil } }
        if let w = length("width") { size.x = w }
        if let h = length("height") { size.y = h }
        if let d = length("depth") { size.z = d }
        if let c = length("clearance") { size.y = c }
        let isTrussSpan = shape == .boxTruss || shape == .triangleTruss || shape == .ladderTruss
        if isTrussSpan {
            if let l = length("length") { size.x = l }
            if let profile = p.parameters["profile"]?.stringValue, let s = trussProfileSize(profile) { size.y = s; size.z = s }
            if let s = length("size") { size.y = s; size.z = s }
        }
        let quantity = p.parameters["quantity"]?.intValue ?? 1
        let hung = p.parameters["hung"]?.boolValue ?? false
        return ModelSpec(shape: shape, width: size.x, height: size.y, depth: size.z, accent: accent,
                         quantity: quantity, elevated: hung)
    }

    /// The spec for a fixture: its catalog product, else a shape guessed from the GDTF type name.
    static func spec(for f: FixtureData, type: GDTFFixtureType?, accent: RenderColor, catalog: ProductCatalog) -> ModelSpec {
        if let product = f.catalogProductID.flatMap({ catalog.product(id: $0) }) {
            return ModelSpec(shape: product.shape, width: Float(product.width), height: Float(product.height),
                             depth: Float(product.depth), accent: accent, elevated: hangableShapes.contains(product.shape))
        }
        let name = [type?.name, type?.manufacturer, f.function].compactMap { $0 }.joined(separator: " ").lowercased()
        let (shape, size): (CatalogShape, SIMD3<Float>) =
            if name.contains("wash") { (.movingHeadWash, [0.4, 0.65, 0.25]) }
            else if name.contains("par") { (.ledPar, [0.3, 0.35, 0.15]) }
            else if name.contains("strobe") { (.strobe, [0.6, 0.25, 0.2]) }
            else if name.contains("batten") || name.contains("bar") { (.ledBatten, [1.0, 0.1, 0.1]) }
            else if name.contains("profile") || name.contains("ellipsoidal") { (.profileSpot, [0.3, 0.6, 0.7]) }
            else if name.contains("fresnel") { (.fresnel, [0.35, 0.4, 0.3]) }
            else { (.movingHead, [0.4, 0.65, 0.25]) }
        return ModelSpec(shape: shape, width: size.x, height: size.y, depth: size.z, accent: accent,
                         elevated: hangableShapes.contains(shape))
    }
}
