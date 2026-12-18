import Foundation
import simd

extension SampleDocuments {
    /// The app's Phase 0 demo rig (`StageViewModel.loadDefaultStage()` before F-08) as a document:
    /// a festival stage with roof, LED walls, PA, three lighting positions, backline, SFX and FOH,
    /// built from catalog products (card F-08). The app opens it from "New from demo rig".
    ///
    /// **Conversion from the Phase 0 element list:**
    /// - Phase 0 positions are RealityKit-style (x right, y up, −z upstage); model space is Z up, so
    ///   (x, y, z) becomes (x, −z, y). The Phase 0 rotation about the vertical axis becomes a rotation
    ///   about Z, in the same direction.
    /// - **Hanging:** the Phase 0 "Auto" rule decided from height (above 2.5 m). It is applied here,
    ///   once, as the F-07 convention wants: a hangable light fixture hangs at identity rotation, and
    ///   one standing on a floor (the X4 bars and blinders on the deck) gets a 180° turn about X.
    ///   A non-fixture product above 2.5 m (the K2 hangs) gets the `hung` parameter.
    /// - Cabinet counts become the `quantity` parameter.
    /// - Colours: parametric products take their class colour, so classes carry the Phase 0 colours;
    ///   fixtures whose Phase 0 colour differed from their class get it as their own `color`.
    /// - The stage deck, roof and FOH tent are locked, as in Phase 0.
    /// - An ID missing from `catalog` becomes a visible placeholder (a generic box named
    ///   "Missing: <id>" in a red "Manquant" class) that keeps the ID, as P0-04 did.
    ///
    /// IDs are deterministic, so two builds are equal (with the same `createdAt`).
    public static func festivalDemo(catalog: ProductCatalog = .bundled, createdAt: Date? = nil) throws -> StageDocument {
        var ids = DeterministicIDs(prefix: 0xF08)
        var doc = StageDocument(info: DocumentInfo(title: "Nouvel Événement", createdAt: createdAt),
                                units: DocumentUnits(displayUnit: .meter, displayPrecision: 2))

        let stageLayer = DesignLayer(id: ids.next(), name: "Scène")
        let fohLayer = DesignLayer(id: ids.next(), name: "Façade")
        doc.layers = [stageLayer, fohLayer]

        func addClass(_ name: String, _ color: StageColor) -> StageClass {
            let c = StageClass(id: ids.next(), name: name, color: color)
            doc.classes.upsert(c)
            return c
        }
        let white = StageColor.white
        let structure = addClass("Structure", white)
        let deck = addClass("Scène", FestivalDemoColor.blue.linear)
        let video = addClass("Vidéo", FestivalDemoColor.purple.linear)
        let audio = addClass("Son", white)
        let lighting = addClass("Lumière", white)
        let drums = addClass("Batterie", FestivalDemoColor.red.linear)
        let backline = addClass("Backline", white)
        let sfx = addClass("Effets spéciaux", white)
        let control = addClass("Régie", white)
        let power = addClass("Énergie", white)
        var missingClass: StageClass?

        func put(_ productID: String, _ x: Double, _ y: Double, _ z: Double, rot: Double = 0, qty: Int = 1,
                 color: FestivalDemoColor? = nil, name: String, layer: DesignLayer = stageLayer,
                 cls: StageClass, locked: Bool = false) throws {
            let position = SIMD3(x, -z, y)
            guard let product = catalog.product(id: productID) else {
                if missingClass == nil { missingClass = addClass("Manquant", FestivalDemoColor.red.linear) }
                try doc.add(StageNode(id: ids.next(), name: "Missing: \(productID)",
                                      kind: .parametric(ParametricObject(typeID: .product, catalogProductID: productID)),
                                      transform: StageTransform(translation: position, rotationAboutZDegrees: rot),
                                      layerID: layer.id, classID: missingClass!.id))
                return
            }
            try doc.add(product.makePlacedNode(id: ids.next(), name: name, position: position, rotationDegrees: rot,
                                               quantity: qty, layerID: layer.id, classID: cls.id, isLocked: locked,
                                               color: color?.cie))
        }

        // Stage, roof and wings (stage front edge 3 m upstage of the origin, deck height 1.5 m).
        try put("generique-scene-12-10-m-h150", 0, 0, -8, name: "Scène principale 12×10", cls: deck, locked: true)
        try put("prolyte-st-roof-14-12-m", 0, 0, -8, name: "Toit de scène 14×12", cls: structure, locked: true)
        try put("generique-escalier-h160-cm", -5.5, 0, -12.5, rot: 90, name: "Escalier jardin", cls: structure)

        // Video
        try put("generique-mur-led-10-5-6-m", 0, 1.6, -12.6, name: "Mur LED lointain", cls: video)
        try put("generique-ecran-led-lateral-3-5-m", -10.5, 2.5, -3.5, rot: 15, name: "IMAG jardin", cls: video)
        try put("generique-ecran-led-lateral-3-5-m", 10.5, 2.5, -3.5, rot: -15, name: "IMAG cour", cls: video)

        // PA
        try put("l-acoustics-k2", -7.8, 8.4, -2.6, rot: 8, qty: 12, name: "K2 gauche ×12", cls: audio)
        try put("l-acoustics-k2", 7.8, 8.4, -2.6, rot: -8, qty: 12, name: "K2 droite ×12", cls: audio)
        try put("l-acoustics-ks28", 0, 0, -2.4, qty: 6, name: "KS28 ×6", cls: audio)
        try put("l-acoustics-kara-ii", -4, 0, -2.4, rot: 20, qty: 2, name: "Front-fill G", cls: audio)
        try put("l-acoustics-kara-ii", 4, 0, -2.4, rot: -20, qty: 2, name: "Front-fill D", cls: audio)

        // Lighting: front truss (spots), mid truss (washes), upstage (beams), stage floor (bars).
        for (i, x) in [-5.0, -3.0, -1.0, 1.0, 3.0, 5.0].enumerated() {
            try put("robe-megapointe", x, 8.5, -2.4, name: "MegaPointe \(i + 1)", cls: lighting)
            try put("martin-mac-aura-xb", x, 8.5, -8, color: .blue, name: "Aura XB \(i + 1)", cls: lighting)
            try put("clay-paky-sharpy", x, 8.5, -13.6, color: .purple, name: "Sharpy \(i + 1)", cls: lighting)
        }
        for (i, x) in [-4.5, -1.5, 1.5, 4.5].enumerated() {
            try put("glp-impression-x4-bar-20", x, 1.5, -3.4, color: .orange, name: "X4 Bar \(i + 1)", cls: lighting)
        }
        try put("chauvet-professional-strike-array-4", -6, 1.5, -3.4, color: .yellow, name: "Blinder G", cls: lighting)
        try put("chauvet-professional-strike-array-4", 6, 1.5, -3.4, color: .yellow, name: "Blinder D", cls: lighting)
        try put("martin-atomic-3000-led", 0, 8.5, -5.2, name: "Atomic 3000 LED", cls: lighting)
        try put("look-solutions-unique-2-1", 5.5, 1.5, -12.5, name: "Hazer", cls: lighting)

        // Backline
        try put("generique-rolling-riser-2-4-2-4-m-h40", 0, 1.5, -10, name: "Riser batterie", cls: drums)
        try put("dw-collector-s-series-kit", 0, 1.9, -10.2, name: "Batterie", cls: drums)
        try put("marshall-jcm800-stack", -3.5, 1.5, -11, name: "Ampli guitare", cls: backline)
        try put("ampeg-svt-cl-8-10", 3.5, 1.5, -11, name: "Ampli basse", cls: backline)
        try put("nord-stage-4-stand", 5, 1.5, -8.5, rot: -30, name: "Claviers", cls: backline)
        try put("shure-sm58-pied", 0, 1.5, -5, name: "Micro chant", cls: audio)
        try put("d-b-audiotechnik-m4", -1.2, 1.5, -4, name: "Wedge 1", cls: audio)
        try put("d-b-audiotechnik-m4", 1.2, 1.5, -4, name: "Wedge 2", cls: audio)

        // SFX
        try put("magicfx-sparkular", -5, 1.5, -3.6, name: "Sparkular G", cls: sfx)
        try put("magicfx-sparkular", 5, 1.5, -3.6, name: "Sparkular D", cls: sfx)
        try put("magicfx-co2-jet", -3, 1.5, -3.6, name: "CO2 G", cls: sfx)
        try put("magicfx-co2-jet", 3, 1.5, -3.6, name: "CO2 D", cls: sfx)

        // FOH
        try put("generique-regie-foh-3-3-m", 0, 0, 7, name: "Régie façade", layer: fohLayer, cls: structure, locked: true)
        try put("digico-sd7-quantum", -0.8, 0, 7, name: "Console son", layer: fohLayer, cls: control)
        try put("ma-lighting-grandma3-full-size", 0.9, 0, 7, name: "Console lumière", layer: fohLayer, cls: control)
        try put("robert-juliat-cyrano-2500", -2.5, 0, 8, name: "Poursuite 1", layer: fohLayer, cls: lighting)
        try put("robert-juliat-cyrano-2500", 2.5, 0, 8, name: "Poursuite 2", layer: fohLayer, cls: lighting)
        try put("sony-hdc-3500", -4, 0, 6, name: "Caméra 1", layer: fohLayer, cls: control)
        try put("generique-distro-powerlock-400-a", 9, 0, -12, name: "Distro 400 A", cls: power)
        return doc
    }
}

extension CatalogProduct {
    /// Height (metres, model Z) above which the Phase 0 "Auto" mounting treated an element as hung.
    public static let placementHangHeight = 2.5

    /// Light fixtures that are rigged hanging (the renderer's `ProductModels.hangableShapes`, which
    /// the Phase 0 app called `StageEntityBuilder.hangableShapes`).
    public static let hangableFixtureShapes: Set<CatalogShape> = [
        .movingHead, .movingHeadWash, .movingBar, .parCan, .ledPar, .ledBatten,
        .strobe, .blinder, .profileSpot, .fresnel, .laser, .tube, .panel,
    ]

    /// A scene node for this product at `position` (model metres, Z up), turned `rotationDegrees`
    /// about Z, with the Phase 0 "Auto" hang rule decided once, here, from the height:
    /// - a hangable light fixture hangs at identity rotation above ``placementHangHeight`` and is
    ///   turned 180° about X (standing, the F-07 convention) at or below it;
    /// - any other parametric product above ``placementHangHeight`` gets the `hung` parameter;
    /// - line arrays and subwoofers (and any `quantity` other than 1) get the `quantity` parameter.
    /// `color` sets a fixture's own colour (ignored for other kinds).
    public func makePlacedNode(id: NodeID = NodeID(), name: String? = nil, position: SIMD3<Double>,
                               rotationDegrees: Double = 0, quantity: Int = 1, layerID: LayerID?,
                               classID: ClassID = StageClass.noneID, isLocked: Bool = false,
                               color: CIEColor? = nil) -> StageNode {
        var kind = makeNodeKind()
        var rotation = simd_quatd(angle: rotationDegrees * .pi / 180, axis: SIMD3(0, 0, 1))
        switch kind {
        case .fixture(var f):
            if Self.hangableFixtureShapes.contains(shape) && position.z <= Self.placementHangHeight {
                rotation = rotation * simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0))
            }
            if let color { f.color = color }
            kind = .fixture(f)
        case .parametric(var p):
            if quantity != 1 || shape == .lineArrayBox || shape == .subwoofer {
                p.parameters["quantity"] = .int(quantity)
            }
            if position.z > Self.placementHangHeight { p.parameters["hung"] = .bool(true) }
            kind = .parametric(p)
        default:
            break
        }
        return StageNode(id: id, name: name ?? model, kind: kind,
                         transform: StageTransform(translation: position, rotation: rotation),
                         layerID: layerID, classID: classID, isLocked: isLocked)
    }
}

/// The Phase 0 accent colours (UIKit system colours, sRGB) used by the festival demo.
enum FestivalDemoColor {
    case blue, purple, orange, yellow, red

    var sRGB: SIMD3<Double> {
        switch self {
        case .blue: SIMD3(0, 0.478, 1)
        case .purple: SIMD3(0.686, 0.322, 0.871)
        case .orange: SIMD3(1, 0.584, 0)
        case .yellow: SIMD3(1, 0.8, 0)
        case .red: SIMD3(1, 0.231, 0.188)
        }
    }

    /// Linear-light RGB (document colours are linear).
    var linearRGB: SIMD3<Double> {
        func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return SIMD3(decode(sRGB.x), decode(sRGB.y), decode(sRGB.z))
    }

    var linear: StageColor { StageColor(red: linearRGB.x, green: linearRGB.y, blue: linearRGB.z) }

    /// CIE 1931 xyY (MVR fixture colour), from linear sRGB (D65).
    var cie: CIEColor {
        let c = linearRGB
        let X = 0.4124 * c.x + 0.3576 * c.y + 0.1805 * c.z
        let Y = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
        let Z = 0.0193 * c.x + 0.1192 * c.y + 0.9505 * c.z
        let sum = X + Y + Z
        return CIEColor(x: X / sum, y: Y / sum, luminance: Y * 100)
    }
}
