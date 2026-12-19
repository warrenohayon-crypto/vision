import Foundation
import simd

extension SampleDocuments {
    /// The resource name of the showcase demo's LED wall content (a test pattern, bundled with
    /// this package) in the document's package (`textures/`).
    public static let showcaseLEDContentName = "led-test-pattern.png"

    /// The showcase demo's LED wall test pattern (a 448 × 256 PNG, about 4 KB; regenerate with
    /// `scripts/make-led-test-pattern.py`). Nil only if the package's resources are missing.
    public static var showcaseLEDContent: Data? {
        Bundle.module.url(forResource: "ShowcaseLEDTestPattern", withExtension: "png").flatMap { try? Data(contentsOf: $0) }
    }

    /// The showcase demo as a package: the document plus the LED wall's content image, ready to
    /// open or save ("New from Demo Rig").
    public static func showcaseDemoPackage(catalog: ProductCatalog = .bundled, createdAt: Date? = nil,
                                           language: SampleLanguage = .english) throws -> VStagePackage {
        let document = try showcaseDemo(catalog: catalog, createdAt: createdAt, language: language)
        var textures: [String: Data] = [:]
        if let content = showcaseLEDContent { textures[showcaseLEDContentName] = content }
        return VStagePackage(document: document, textures: textures)
    }

    /// The demo rig clients and testers open first (card DEMO-02): a festival main stage that shows
    /// every panel with real data.
    ///
    /// - **Rigging:** a flown grid of three 14 m H40V spans (front, mid, back), each picked by two
    ///   1 t chain hoists snapped on top of it and parented to it, as a drag would leave them
    ///   (D5-01 / DEMO-02 snapping). Two K2 line arrays hang from their own 1 t hoists. Every hoist
    ///   has a working load limit, every span and item a weight, so the Rigging panel shows real,
    ///   mostly green loads.
    /// - **Lighting:** six spots, six washes and six beams hung under the trusses (snapped and
    ///   parented), two blinders and a hazer on the deck, all numbered (101…) and patched without
    ///   conflicts from per-product channel counts (stored as the app's L1-02 table).
    /// - **Staging and video:** a parametric 12 × 8 m deck with two stairs (D1-01) and a parametric
    ///   7 × 4 m LED wall of catalog cabinets under the back truss, showing a test pattern (D1-02).
    ///   A projection screen in the same place is hidden; the Option A/B pair switches between them.
    /// - **Programme:** three looks and a four-cue list (L3-01); three presentation views (FOH at
    ///   full size, a 1:20 tabletop model, a VIP seat house left) and the LED / projection options
    ///   (P3-02); one A3 sheet with a 1:100 top plan and the equipment table (D3-01).
    /// - **Power:** a 400 V three-phase supply, the LED wall on its own 32 A circuit (typical power
    ///   entered as an override: a wall draws its maximum only on full white), everything else
    ///   auto-assigned to 16 A circuits with balanced phases (P1-02).
    ///
    /// Model space as everywhere: metres, Z up, the audience towards −Y. Stage right is −X.
    /// IDs are deterministic (prefix `DE02`), so two builds with the same `createdAt` are equal,
    /// and `language: .french` changes names only, never IDs or anything else.
    public static func showcaseDemo(catalog: ProductCatalog = .bundled, createdAt: Date? = nil,
                                    language: SampleLanguage = .english) throws -> StageDocument {
        let t = { (english: String) in ShowcaseDemoNames.name(english, in: language) }
        var ids = DeterministicIDs(prefix: 0xDE02)
        var doc = StageDocument(info: DocumentInfo(title: t("Summer Festival — Main Stage"), createdAt: createdAt),
                                units: DocumentUnits(displayUnit: .meter, displayPrecision: 2))
        doc.foreignData[StageDocument.eventVenueKey] = t("Riverside Park")
        doc.foreignData[StageDocument.eventDateKey] = "2027-07-10"

        let stageLayer = DesignLayer(id: ids.next(), name: t("Stage"))
        let riggingLayer = DesignLayer(id: ids.next(), name: t("Rigging"))
        let fohLayer = DesignLayer(id: ids.next(), name: t("FOH"))
        doc.layers = [stageLayer, riggingLayer, fohLayer]

        func addClass(_ name: String, _ color: StageColor) -> StageClass {
            let c = StageClass(id: ids.next(), name: t(name), color: color)
            doc.classes.upsert(c)
            return c
        }
        let white = StageColor.white
        let staging = addClass("Staging", FestivalDemoColor.blue.linear)
        let truss = addClass("Truss", white)
        let rigging = addClass("Rigging", FestivalDemoColor.orange.linear)
        let video = addClass("Video", FestivalDemoColor.purple.linear)
        let audio = addClass("Audio", white)
        let lighting = addClass("Lighting", white)
        let control = addClass("Control", white)
        let power = addClass("Power", white)

        func product(_ id: String) throws -> CatalogProduct {
            guard let p = catalog.product(id: id) else { throw ShowcaseDemoError.missingProduct(id) }
            return p
        }
        /// A catalog product placed at `position` (scene root, or under `parent` with a local position).
        @discardableResult
        func put(_ productID: String, _ position: SIMD3<Double>, rot: Double = 0, qty: Int = 1, name: String,
                 layer: DesignLayer, cls: StageClass, locked: Bool = false, under parent: NodeID? = nil,
                 edit: (inout StageNode) -> Void = { _ in }) throws -> NodeID {
            var node = try product(productID).makePlacedNode(id: ids.next(), name: t(name), position: position,
                                                             rotationDegrees: rot, quantity: qty, layerID: layer.id,
                                                             classID: cls.id, isLocked: locked)
            edit(&node)
            return try doc.add(node, under: parent)
        }

        // MARK: Stage: a parametric deck with stairs on both sides (D1-01).
        let deckHeight = 1.2
        let deckParameters = DeckParameters(width: 12, depth: 8, platform: .m2x1, height: deckHeight, legType: .square,
                                            skirtEdges: [.front, .left, .right], railEdges: [.back],
                                            stairs: [DeckParameters.StairAttachment(edge: .left, offset: -2.5, width: 1.2),
                                                     DeckParameters.StairAttachment(edge: .right, offset: -2.5, width: 1.2)],
                                            system: "Litedeck")
        try doc.add(StageNode(id: ids.next(), name: t("Main Stage Deck 12×8"),
                              kind: .parametric(ParametricObject(typeID: .deck, parameters: deckParameters.parameterValues)),
                              transform: StageTransform(translation: SIMD3(0, 4, 0)), layerID: stageLayer.id, classID: staging.id))

        // MARK: Flown grid: three 14 m spans, 8 m to the bottom chord.
        let trimHeight = 8.0
        let spanProduct = "prolyte-pont-h40v-14-m"
        let front = try put(spanProduct, SIMD3(0, 1, trimHeight), name: "Front Truss", layer: riggingLayer, cls: truss)
        let mid = try put(spanProduct, SIMD3(0, 4, trimHeight), name: "Mid Truss", layer: riggingLayer, cls: truss)
        let back = try put(spanProduct, SIMD3(0, 7, trimHeight), name: "Back Truss", layer: riggingLayer, cls: truss)

        /// Snaps a node onto a span with D5-01's snapper, as a drag that ends on the span would, and
        /// adds it as the span's child.
        @discardableResult
        func snapOnto(_ span: NodeID, _ node: StageNode, probe: SIMD3<Double>, mounting: TrussMounting) throws -> NodeID {
            let index = TrussSnapIndex(document: doc, catalog: catalog)
            let settings = TrussSnapSettings(captureDistance: 0.5, grid: .step(TrussSnapSettings.defaultGridStep))
            guard let snap = TrussSnapper.snap(.point(probe), in: index, mounting: mounting, fixtureWorld: node.transform,
                                               settings: settings),
                  snap.trussID == span else { throw ShowcaseDemoError.snapFailed(node.name) }
            var placed = node
            placed.transform = snap.localTransform
            return try doc.add(placed, under: span)
        }

        // Two 1 t hoists per span, on top of it, 5.5 m either side of centre.
        let hoistProduct = try product("columbus-mckinnon-lodestar-1-t")
        for (span, y, label) in [(front, 1.0, "Front"), (mid, 4.0, "Mid"), (back, 7.0, "Back")] {
            for (k, x) in [-5.5, 5.5].enumerated() {
                let hoist = hoistProduct.makePlacedNode(id: ids.next(), name: t("Hoist \(label) \(k == 0 ? "SR" : "SL")"),
                                                        position: SIMD3(x, y, trimHeight + 0.4), layerID: riggingLayer.id,
                                                        classID: rigging.id)
                try snapOnto(span, hoist, probe: SIMD3(x, y, trimHeight + 0.45), mounting: .pick)
            }
        }

        // MARK: Moving heads hung under the spans (audience-side bottom chord), numbered and coloured.
        var fixtureIDs: [NodeID] = []
        let xs = [-5.0, -3.0, -1.0, 1.0, 3.0, 5.0]
        for (span, y, productID, label, number) in [
            (front, 1.0, "robe-megapointe", "Spot", 101),
            (mid, 4.0, "martin-mac-aura-xb", "Wash", 201),
            (back, 7.0, "clay-paky-sharpy", "Beam", 301),
        ] {
            for (i, x) in xs.enumerated() {
                var node = try product(productID).makePlacedNode(id: ids.next(), name: "\(t(label)) \(i + 1)",
                                                                 position: SIMD3(x, y, 0), layerID: riggingLayer.id,
                                                                 classID: lighting.id)
                node.transform = .identity   // hung (F-07): identity rotation, facing +X along the span
                if case .fixture(var f) = node.kind {
                    f.fixtureIDNumeric = number + i
                    f.unitNumber = i + 1
                    node.kind = .fixture(f)
                }
                fixtureIDs.append(try snapOnto(span, node, probe: SIMD3(x, y - 0.2, trimHeight - 0.1), mounting: .hung))
            }
        }

        // MARK: LED wall under the back span, upstage of the beams (D1-02).
        let cabinet = LEDCabinets.cabinet(id: "absen-polaris-pl3-9-0-5-1", catalog: catalog) ?? LEDCabinets.generic500x1000
        let wallParameters = LEDWallParameters(cabinet: cabinet, columns: 14, rows: 4, mounting: .flown, bottomHeight: 3.3,
                                               content: showcaseLEDContentName)
        let wallTypicalWatts = wallParameters.cabinet.typicalPower * Double(wallParameters.cabinetCount)
        var wallNode = StageNode(id: ids.next(), name: t("Upstage LED Wall"), kind: .parametric(wallParameters.parametricObject),
                                 // Local to the back span (bottom chord at 8 m): origin on the floor, 45 cm upstage.
                                 transform: StageTransform(translation: SIMD3(0, 0.45, -trimHeight)),
                                 layerID: stageLayer.id, classID: video.id)
        wallNode.foreignData[ProductionEstimate.Key.powerWatts] = ProductionEstimate.storedText(wallTypicalWatts)
        let wall = try doc.add(wallNode, under: back)

        // Option B: a projection screen where the wall is, hidden unless the option shows it.
        let screen = try put("fast-fold-ecran-16-9-6-3-4-m", SIMD3(0, 7.4, deckHeight), name: "Projection Screen 6×3.4",
                             layer: stageLayer, cls: video) { $0.isVisible = false }

        // MARK: PA: two K2 hangs under their own hoists (direct loads), subs on the ground.
        // Fronts face −Y: a positive turn about Z toes the house-left (−X) hang in towards the centre.
        for (x, rot, side) in [(-8.5, 8.0, "Left"), (8.5, -8.0, "Right")] {
            let hoistZ = 10.0
            let hoist = try put("columbus-mckinnon-lodestar-1-t", SIMD3(x, -0.5, hoistZ), name: "Hoist PA \(side)",
                                layer: riggingLayer, cls: rigging)
            let box = LineArrayCatalog.box(id: "l-acoustics-k2", catalog: catalog) ?? LineArrayCatalog.fallbackBox
            let frame = LineArrayCatalog.frame(id: "l-acoustics-k2-bump", catalog: catalog) ?? LineArrayCatalog.genericFrame
            // Aimed at the mix position (the plan's aim line ends near FOH, inside the sheet's crop).
            let array = LineArrayParameters(box: box, count: 12, frame: frame, trimHeight: hoistZ - 0.1, siteAngle: 2,
                                            coverageDistance: 13.5, showsCoverage: false)
            try doc.add(StageNode(id: ids.next(), name: t("K2 \(side) ×12"), kind: .parametric(array.parametricObject),
                                  // Local to the hoist: origin on the floor under it, turned towards the centre.
                                  transform: StageTransform(translation: SIMD3(0, 0, -hoistZ), rotationAboutZDegrees: rot),
                                  layerID: stageLayer.id, classID: audio.id), under: hoist)
        }
        try put("l-acoustics-ks28", SIMD3(0, -0.8, 0), qty: 6, name: "KS28 ×6", layer: stageLayer, cls: audio)

        // MARK: Deck lighting: blinders on the downstage edge, a hazer upstage.
        for (i, x) in [-5.5, 5.5].enumerated() {
            let id = try put("chauvet-professional-strike-array-4", SIMD3(x, 0.4, deckHeight), name: i == 0 ? "Blinder SR" : "Blinder SL",
                             layer: stageLayer, cls: lighting) { node in
                if case .fixture(var f) = node.kind { f.fixtureIDNumeric = 401 + i; node.kind = .fixture(f) }
            }
            fixtureIDs.append(id)
        }
        fixtureIDs.append(try put("look-solutions-unique-2-1", SIMD3(5, 7.6, deckHeight), name: "Hazer", layer: stageLayer,
                                  cls: lighting) { node in
            if case .fixture(var f) = node.kind { f.fixtureIDNumeric = 501; node.kind = .fixture(f) }
        })

        // MARK: FOH, 14 m from the stage front.
        try put("generique-regie-foh-3-3-m", SIMD3(0, -13, 0), name: "FOH Position", layer: fohLayer, cls: control, locked: true)
        try put("digico-sd7-quantum", SIMD3(-0.8, -13, 0), name: "Sound Console", layer: fohLayer, cls: control)
        try put("ma-lighting-grandma3-full-size", SIMD3(0.9, -13, 0), name: "Lighting Console", layer: fohLayer, cls: control)
        try put("generique-distro-powerlock-400-a", SIMD3(7.5, 7.5, 0), name: "Distro 400 A", layer: stageLayer, cls: power)

        // MARK: Patch (L1-02): channels per product, then an auto-patch in fixture-number order.
        let channels: [String: Int] = [
            "robe-megapointe": 39, "martin-mac-aura-xb": 14, "clay-paky-sharpy": 16,
            "chauvet-professional-strike-array-4": 4, "look-solutions-unique-2-1": 2,
        ]
        for (productID, n) in channels { doc.foreignData[showcaseChannelKeyPrefix + productID] = String(n) }
        let footprints = PatchFootprints(catalogFallback: channels)
        let patchPlan = try AutoPatch.plan(fixtureIDs, in: doc, options: AutoPatchOptions(order: .fixtureID), footprints: footprints)
        guard patchPlan.isComplete else { throw ShowcaseDemoError.patchIncomplete }
        for (id, patch) in patchPlan.patches {
            try doc.updateNode(id) { node in
                if case .fixture(var f) = node.kind { f.patch = patch; node.kind = .fixture(f) }
            }
        }

        // MARK: Looks and cues (L3-01).
        let spots = Array(fixtureIDs[0..<6]), washes = Array(fixtureIDs[6..<12]), beams = Array(fixtureIDs[12..<18])
        let blinders = Array(fixtureIDs[18..<20])
        func states(_ groups: [([NodeID], FixtureLookState)]) -> [NodeID: FixtureLookState] {
            var out: [NodeID: FixtureLookState] = [:]
            for (members, state) in groups { for id in members { out[id] = state } }
            return out
        }
        let amber = LookColor(red: 1, green: 0.55, blue: 0.18), blue = LookColor(red: 0.1, green: 0.25, blue: 1)
        let warm = Look(id: ids.next(), name: t("Warm Wash"), states: states([
            (washes, FixtureLookState(intensity: 0.85, color: amber, tilt: 20, zoom: 40)),
            (spots, FixtureLookState(intensity: 0.5, color: .white, tilt: 30, zoom: 20)),
            (beams, FixtureLookState(intensity: 0)), (blinders, FixtureLookState(intensity: 0)),
        ]))
        let beamsLook = Look(id: ids.next(), name: t("Blue Beams"), states: states([
            (beams, FixtureLookState(intensity: 1, color: blue, pan: 0, tilt: 35, zoom: 4)),
            (washes, FixtureLookState(intensity: 0.4, color: blue, tilt: 10)),
            (spots, FixtureLookState(intensity: 0)), (blinders, FixtureLookState(intensity: 0)),
        ]))
        let full = Look(id: ids.next(), name: t("Full Out"), states: states([
            (spots + washes + beams, FixtureLookState(intensity: 1, color: .white, tilt: 25)),
            (blinders, FixtureLookState(intensity: 1)),
        ]))
        doc.lightingProgram = LightingProgram(looks: IDTable([warm, beamsLook, full]), cues: [
            Cue(id: ids.next(), lookID: warm.id, name: t("Walk-in"), fadeTime: 3),
            Cue(id: ids.next(), lookID: beamsLook.id, name: t("Opener"), fadeTime: 2),
            Cue(id: ids.next(), lookID: full.id, name: t("Chorus"), fadeTime: 0.5),
            Cue(id: ids.next(), lookID: warm.id, name: t("Outro"), fadeTime: 5),
        ])

        // MARK: Presentation (P3-02): three views, LED wall vs projection.
        let optionA = PresentationOption(id: ids.next(), name: t("A: LED Wall"), group: t("Upstage Video"),
                                         overrides: VisibilityOverrides(nodes: [wall: true, screen: false]))
        let optionB = PresentationOption(id: ids.next(), name: t("B: Projection Screen"), group: t("Upstage Video"),
                                         overrides: VisibilityOverrides(nodes: [wall: false, screen: true]))
        let stageCentre = SIMD3<Double>(0, 4, 4)
        doc.presentation = PresentationSetup(viewpoints: [
            PresentationViewpoint(id: ids.next(), name: t("FOH"), eye: SIMD3(0, -13, 1.7), target: stageCentre,
                                  scale: .fullSize, optionIDs: [optionA.id]),
            PresentationViewpoint(id: ids.next(), name: t("Tabletop Overview"), eye: SIMD3(14, -16, 14),
                                  target: SIMD3(0, 2, 3), scale: .tabletop),
            PresentationViewpoint(id: ids.next(), name: t("VIP Side"), eye: SIMD3(-13, -2, 2.6), target: stageCentre,
                                  scale: .fullSize),
        ], options: [optionA, optionB])

        // MARK: Sheet (D3-01): A3 landscape, 1:100 top plan beside the equipment table.
        let plan = SheetViewport(id: ids.next(), name: t("Top Plan"), content: .drawing, projection: .top, scale: 100,
                                 cropMin: SIMD2(-10.5, -14.8), cropMax: SIMD2(10.5, 8.4), paperCenter: SIMD2(120, 170))
        let table = SheetViewport(id: ids.next(), name: t("Equipment"), content: .equipmentTable,
                                  paperCenter: SIMD2(320, 163), tableSize: SIMD2(170, 220))
        doc.sheets = SheetSet(sheets: [
            Sheet(id: ids.next(), number: "A-101", title: t("Top Plan & Equipment"), revision: "A",
                  paper: .iso(.a3), orientation: .landscape, viewports: [plan, table]),
        ], titleBlock: TitleBlockInfo(drawnBy: "VisionStage"))

        // MARK: Power (P1-02): LED wall on its own 32 A circuit, the rest auto-assigned and balanced.
        let videoCircuit = PowerCircuit(id: ids.nextUUID().uuidString, name: t("LED Wall 32 A"), phase: .l1, breakerAmps: 32,
                                        distro: t("Distro 400 A"))
        doc.foreignData[ProductionEstimate.Key.powerSetup] = PowerSetup(system: .threePhase400, circuits: [videoCircuit]).storedText
        try doc.updateNode(wall) { $0.foreignData[ProductionEstimate.Key.powerCircuit] = videoCircuit.id }
        let powerPlan = PowerAutoAssign.plan(PowerAnalysis(document: doc, catalog: catalog),
                                             options: PowerAutoAssign.Options(newCircuitDistro: t("Distro 400 A"),
                                                                              newCircuitPrefix: t("Circuit")),
                                             makeID: { ids.nextUUID().uuidString })
        doc.foreignData[ProductionEstimate.Key.powerSetup] = powerPlan.setup.storedText
        for (id, circuit) in powerPlan.assignments.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            try doc.updateNode(id) { $0.foreignData[ProductionEstimate.Key.powerCircuit] = circuit }
        }
        return doc
    }

    /// The app's per-product channel count key (L1-02 `PatchChannelCounts.keyPrefix`).
    static let showcaseChannelKeyPrefix = "visionstage.patch.channels."
}

enum ShowcaseDemoError: Error, Equatable {
    case missingProduct(String)
    case snapFailed(String)
    case patchIncomplete
}

/// The showcase demo's names: English (the source) and French.
enum ShowcaseDemoNames {
    static func name(_ english: String, in language: SampleLanguage) -> String {
        switch language {
        case .english: english
        case .french: french[english] ?? english
        }
    }

    /// French for every English name that differs.
    static let french: [String: String] = [
        "Summer Festival — Main Stage": "Festival d'été — Grande scène", "Riverside Park": "Parc des Berges",
        // Layers and classes
        "Stage": "Scène", "Rigging": "Accroches", "FOH": "Façade",
        "Staging": "Praticables", "Truss": "Structure", "Video": "Vidéo", "Audio": "Son", "Lighting": "Lumière",
        "Control": "Régie", "Power": "Énergie",
        // Objects
        "Main Stage Deck 12×8": "Plateau principal 12×8",
        "Front Truss": "Pont face", "Mid Truss": "Pont milieu", "Back Truss": "Pont lointain",
        "Hoist Front SR": "Moteur face jardin", "Hoist Front SL": "Moteur face cour",
        "Hoist Mid SR": "Moteur milieu jardin", "Hoist Mid SL": "Moteur milieu cour",
        "Hoist Back SR": "Moteur lointain jardin", "Hoist Back SL": "Moteur lointain cour",
        "Hoist PA Left": "Moteur diffusion G", "Hoist PA Right": "Moteur diffusion D",
        "Spot": "Spot", "Wash": "Wash", "Beam": "Beam",
        "Upstage LED Wall": "Mur LED lointain", "Projection Screen 6×3.4": "Écran de projection 6×3,4",
        "K2 Left ×12": "K2 gauche ×12", "K2 Right ×12": "K2 droite ×12",
        "Blinder SR": "Blinder jardin", "Blinder SL": "Blinder cour",
        "FOH Position": "Régie façade", "Sound Console": "Console son", "Lighting Console": "Console lumière",
        // Looks, cues, views, options
        "Warm Wash": "Douche chaude", "Blue Beams": "Faisceaux bleus", "Full Out": "Plein feux",
        "Walk-in": "Entrée public", "Opener": "Ouverture", "Chorus": "Refrain", "Outro": "Final",
        "Tabletop Overview": "Maquette sur table", "VIP Side": "Côté VIP",
        "A: LED Wall": "A : mur LED", "B: Projection Screen": "B : écran de projection", "Upstage Video": "Vidéo lointain",
        // Sheet and power
        "Top Plan": "Plan de dessus", "Equipment": "Matériel", "Top Plan & Equipment": "Plan de dessus et matériel",
        "LED Wall 32 A": "Mur LED 32 A", "Circuit": "Circuit",
    ]
}
