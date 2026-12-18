import Foundation

/// Large, deterministic documents for performance work (card F-10): 500, 2,000 or 10,000 scene
/// objects built from real catalog products, laid out like a show rather than a random cloud.
///
/// **"Object" means scene node.** `make(_:objects:)` returns a document whose `nodeCount` is exactly
/// `objects`. Groups (category roots, line-array hangs, LED walls) and focus points count.
///
/// **Layout.** Truss spans hang in rows at trim height, with chain hoists and fixtures as their
/// *children* (so moving a span moves its fixtures, which exercises dirty-subtree updates). Fixtures
/// aim at focus points on the deck. Decks tile the stage, line arrays hang in groups of 12, LED panels
/// tile walls, and console, road-case and barrier products fill the remainder. The `meshHeavy`
/// profile adds imported document meshes (one ~100k-triangle venue shell and 24 ~4k-triangle props).
///
/// The same profile, count and seed always give an equal document (deterministic IDs and colours).
public enum StressDocuments {
    public enum Profile: String, CaseIterable, Sendable, CustomStringConvertible {
        /// Mostly truss spans and hoists, a light rig.
        case trussHeavy
        /// Mostly fixtures on a smaller truss grid.
        case fixtureHeavy
        /// A full show: truss, fixtures, decks, audio, video, symbols and misc products.
        case mixed
        /// `mixed` plus imported document meshes (venue shell and props).
        case meshHeavy

        public var description: String { rawValue }

        /// Shares of the object budget per category; fixtures take what is left.
        var shares: [Category: Double] {
            switch self {
            case .trussHeavy: [.truss: 0.62, .staging: 0.12, .misc: 0.04]
            case .fixtureHeavy: [.truss: 0.16, .staging: 0.06, .misc: 0.02]
            case .mixed: [.truss: 0.25, .staging: 0.12, .audio: 0.08, .video: 0.14, .symbols: 0.04, .misc: 0.04]
            case .meshHeavy: [.truss: 0.2, .staging: 0.1, .audio: 0.06, .video: 0.1, .symbols: 0.04, .meshes: 0.12, .misc: 0.03]
            }
        }
    }

    enum Category: CaseIterable { case truss, lighting, staging, audio, video, symbols, meshes, misc }

    /// The standard sizes the benchmark runs.
    public static let standardSizes = [500, 2_000, 10_000]

    /// Builds a stress document with exactly `objects` scene nodes (at least 16).
    public static func make(_ profile: Profile, objects: Int, seed: UInt64 = 1,
                            catalog: ProductCatalog = .bundled) throws -> StageDocument {
        var b = try Builder(profile: profile, objects: max(objects, 16), seed: seed, catalog: catalog)
        try b.build()
        return b.doc
    }

    // MARK: - Builder

    struct Builder {
        let profile: Profile
        let objects: Int
        let catalog: ProductCatalog
        var doc: StageDocument
        var ids = DeterministicIDs()
        var rng: StressRNG
        var budget: [Category: Int] = [:]

        // Tables
        var layers: [String: LayerID] = [:]
        var classes: [String: ClassID] = [:]
        var spans: [NodeID] = []
        var focusPoints: [NodeID] = []
        var meshes: [MeshID] = []
        var materials: [MaterialID] = []

        // Products by role (resolved from the catalog).
        let truss: [CatalogProduct]
        let hoist: CatalogProduct
        let spots: [CatalogProduct]
        let washes: [CatalogProduct]
        let others: [CatalogProduct]      // pars, battens, strobes, blinders
        let decks: [CatalogProduct]
        let lineArray: CatalogProduct
        let ledPanel: CatalogProduct
        let misc: [CatalogProduct]

        init(profile: Profile, objects: Int, seed: UInt64, catalog: ProductCatalog) throws {
            self.profile = profile
            self.objects = objects
            self.catalog = catalog
            self.rng = StressRNG(seed: seed)
            doc = StageDocument(info: DocumentInfo(title: "Stress \(profile) \(objects)"), units: DocumentUnits(displayUnit: .millimeter))

            func pick(_ shape: CatalogShape, category: CatalogCategory? = nil, count: Int) throws -> [CatalogProduct] {
                let found = catalog.products.filter { $0.shape == shape && (category == nil || $0.category == category) }
                guard !found.isEmpty else { throw StressError.missingProduct(shape.rawValue) }
                // Spread the picks over the list so different brands appear.
                return (0..<min(count, found.count)).map { found[$0 * found.count / min(count, found.count)] }
            }
            // Three-metre box truss spans (the common rental length).
            let threeMetre = catalog.products.filter { $0.shape == .boxTruss && abs($0.width - 3) < 0.01 }
            guard !threeMetre.isEmpty else { throw StressError.missingProduct("3 m box truss") }
            truss = Array(threeMetre.prefix(3))
            hoist = try pick(.chainHoist, count: 1)[0]
            spots = try pick(.movingHead, count: 3)
            washes = try pick(.movingHeadWash, count: 2)
            others = try pick(.ledPar, count: 1) + pick(.ledBatten, count: 1) + pick(.strobe, count: 1) + pick(.blinder, count: 1)
            decks = catalog.products.filter { $0.shape == .stageDeck && abs($0.width - 2) < 0.01 && abs($0.depth - 1) < 0.01 }
                .prefix(2).map { $0 }
            guard !decks.isEmpty else { throw StressError.missingProduct("2 × 1 m deck") }
            lineArray = try pick(.lineArrayBox, category: .audio, count: 1)[0]
            ledPanel = try pick(.ledPanel, count: 1)[0]
            misc = try pick(.mixingConsole, count: 1) + pick(.lightingConsole, count: 1) + pick(.roadCase, count: 2)
                + pick(.barrier, count: 1)
        }

        mutating func build() throws {
            setUpTables()
            // Budget: each category's share, fixtures take the rest.
            var used = 0
            for (category, share) in profile.shares {
                var n = Int(Double(objects) * share)
                if category == .symbols && n < 5 { n = 0 }   // the symbol's 3 content nodes need room
                budget[category] = n
                used += n
            }
            budget[.lighting] = objects - used
            try addTruss(budget[.truss] ?? 0)
            try addLighting(budget[.lighting] ?? 0)
            try addStaging(budget[.staging] ?? 0)
            try addAudio(budget[.audio] ?? 0)
            try addVideo(budget[.video] ?? 0)
            try addSymbols(budget[.symbols] ?? 0)
            try addMeshes(budget[.meshes] ?? 0)
            try addMisc(budget[.misc] ?? 0)
            guard doc.nodeCount == objects else { throw StressError.countMismatch(expected: objects, got: doc.nodeCount) }
        }

        mutating func setUpTables() {
            for name in ["Venue", "Stage", "Rigging", "Lighting", "Audio", "Video", "Misc"] {
                let l = DesignLayer(id: ids.next(), name: name)
                doc.layers.append(l)
                layers[name] = l.id
            }
            let aluminium = StageMaterial(id: ids.next(), name: "Aluminium", baseColor: StageColor(red: 0.8, green: 0.8, blue: 0.82),
                                          metallic: 1, roughness: 0.35)
            let concrete = StageMaterial(id: ids.next(), name: "Concrete", baseColor: StageColor(red: 0.55, green: 0.55, blue: 0.52), roughness: 0.9)
            let black = StageMaterial(id: ids.next(), name: "Black", baseColor: StageColor(red: 0.05, green: 0.05, blue: 0.05), roughness: 0.7)
            let wood = StageMaterial(id: ids.next(), name: "Wood", baseColor: StageColor(red: 0.45, green: 0.3, blue: 0.18), roughness: 0.8)
            for m in [aluminium, concrete, black, wood] { doc.materials.upsert(m); materials.append(m.id) }
            let defs: [(String, StageColor?, MaterialID?)] = [
                ("Truss", nil, aluminium.id), ("Hoist", StageColor(red: 0.1, green: 0.1, blue: 0.1), nil),
                ("Lighting-Spot", nil, nil), ("Lighting-Wash", StageColor(red: 0.3, green: 0.6, blue: 1), nil),
                ("Lighting-FX", StageColor(red: 1, green: 0.4, blue: 0.2), nil),
                ("Deck", nil, black.id), ("Audio", StageColor(red: 0.15, green: 0.15, blue: 0.15), nil),
                ("Video", StageColor(red: 0.2, green: 0.2, blue: 0.25), nil), ("Misc", nil, nil), ("Venue", nil, concrete.id),
            ]
            for (name, color, material) in defs {
                var c = StageClass(id: ids.next(), name: name)
                c.color = color
                c.materialID = material
                doc.classes.upsert(c)
                classes[name] = c.id
            }
        }

        mutating func group(_ name: String, layer: String, cls: String = "Misc", at t: StageTransform = .identity,
                            under parent: NodeID? = nil) throws -> NodeID {
            try doc.add(StageNode(id: ids.next(), name: name, kind: .group, transform: t, layerID: layers[layer],
                                  classID: classes[cls] ?? StageClass.noneID), under: parent)
        }

        @discardableResult
        mutating func place(_ product: CatalogProduct, name: String, layer: String, cls: String, at t: StageTransform,
                            under parent: NodeID?, kind: NodeKind? = nil) throws -> NodeID {
            try doc.add(StageNode(id: ids.next(), name: name, kind: kind ?? product.makeNodeKind(), transform: t,
                                  layerID: layers[layer], classID: classes[cls] ?? StageClass.noneID), under: parent)
        }

        // MARK: Categories

        /// Rows of 3 m spans at 8 m trim (8 spans per row, rows 2.5 m apart), one hoist per two spans.
        mutating func addTruss(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Truss grid", layer: "Rigging", cls: "Truss")
            let spanCount = ((n - 1) * 2 + 2) / 3
            let hoistCount = n - 1 - spanCount
            for i in 0..<spanCount {
                let row = i / 8, col = i % 8
                let p = truss[row % truss.count]
                var kind = p.makeNodeKind()
                if case .parametric(var obj) = kind { obj.parameters["profile"] = .string(p.height > 0.35 ? "F44" : "F34"); kind = .parametric(obj) }
                let t = StageTransform(translation: SIMD3(-10.5 + Double(col) * 3, -6 + Double(row) * 2.5, 8))
                spans.append(try place(p, name: "Span \(row + 1).\(col + 1)", layer: "Rigging", cls: "Truss", at: t, under: root, kind: kind))
            }
            for i in 0..<hoistCount {
                let parent = spans.isEmpty ? root : spans[(i * 2) % spans.count]
                try place(hoist, name: "Hoist \(i + 1)", layer: "Rigging", cls: "Hoist",
                          at: StageTransform(translation: SIMD3(0, 0, 0.4)), under: parent)
            }
        }

        /// Fixtures hang under the spans (or a lighting group when there is no truss) and aim at focus
        /// points on the deck, one per 25 fixtures.
        mutating func addLighting(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Focus points", layer: "Lighting")
            let focusCount = n >= 3 ? max(1, n / 26) : 0
            for i in 0..<focusCount {
                let t = StageTransform(translation: SIMD3(-8 + Double(i % 9) * 2, -3 + Double((i / 9) % 4) * 2, 1.5))
                focusPoints.append(try doc.add(StageNode(id: ids.next(), name: "Focus \(i + 1)", kind: .focusPoint(FocusPoint()),
                                                         transform: t, layerID: layers["Lighting"]), under: root))
            }
            let fixtureCount = n - 1 - focusCount
            let gels: [CIEColor?] = [nil, CIEColor(x: 0.15, y: 0.06), CIEColor(x: 0.64, y: 0.33), CIEColor(x: 0.3, y: 0.6)]
            var address = 1, universe = 1
            for i in 0..<fixtureCount {
                let (product, cls): (CatalogProduct, String) = switch i % 10 {
                case 0, 1, 2, 3: (spots[i % spots.count], "Lighting-Spot")
                case 4, 5, 6: (washes[i % washes.count], "Lighting-Wash")
                default: (others[i % others.count], "Lighting-FX")
                }
                let parent: NodeID? = spans.isEmpty ? root : spans[i % spans.count]
                let slot = i / max(spans.count, 1)
                let t = spans.isEmpty
                    ? StageTransform(translation: SIMD3(-12 + Double(i % 25), -6 + Double(i / 25 % 12), 7.5))
                    : StageTransform(translation: SIMD3(-1.25 + Double(slot % 6) * 0.5, Double(slot / 6) * 0.35, -0.3))
                if address + 40 > 512 { universe += 1; address = 1 }
                let fixture = FixtureData(patch: DMXPatch(universe: universe, address: address), catalogProductID: product.id,
                                          fixtureID: "\(i + 101)", fixtureIDNumeric: i + 101, unitNumber: slot + 1, function: cls,
                                          focusPointID: focusPoints.isEmpty ? nil : focusPoints[i % focusPoints.count],
                                          color: gels[rng.next(below: gels.count)])
                address += 40
                try place(product, name: "\(product.model) \(i + 1)", layer: "Lighting", cls: cls, at: t, under: parent,
                          kind: .fixture(fixture))
            }
        }

        /// 2 × 1 m decks tiled from downstage centre.
        mutating func addStaging(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Stage", layer: "Stage", cls: "Deck")
            let perRow = 12
            for i in 0..<(n - 1) {
                let p = decks[i % decks.count]
                let t = StageTransform(translation: SIMD3(-12 + Double(i % perRow) * 2, -6 + Double(i / perRow) * 1, 0))
                try place(p, name: "Deck \(i + 1)", layer: "Stage", cls: "Deck", at: t, under: root)
            }
        }

        /// Line-array hangs of up to 12 boxes, each hang a group.
        mutating func addAudio(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("PA", layer: "Audio", cls: "Audio")
            var left = n - 1, hang = 0
            while left > 0 {
                let side: Double = hang % 2 == 0 ? -1 : 1
                let g = try group("Hang \(hang + 1)", layer: "Audio", cls: "Audio",
                                  at: StageTransform(translation: SIMD3(side * (14 + Double(hang / 2) * 3), -7, 10)), under: root)
                left -= 1
                for k in 0..<min(12, left) {
                    try place(lineArray, name: "\(lineArray.model) \(hang + 1).\(k + 1)", layer: "Audio", cls: "Audio",
                              at: StageTransform(translation: SIMD3(0, 0, -Double(k) * lineArray.height)), under: g)
                }
                left -= min(12, left)
                hang += 1
            }
        }

        /// LED walls of 16 × 8 panels, each wall a group.
        mutating func addVideo(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Video", layer: "Video", cls: "Video")
            var left = n - 1, wall = 0
            while left > 0 {
                let g = try group("Wall \(wall + 1)", layer: "Video", cls: "Video",
                                  at: StageTransform(translation: SIMD3(-4 + Double(wall % 3) * 9, 8 + Double(wall / 3) * 2, 1)), under: root)
                left -= 1
                for k in 0..<min(128, left) {
                    let t = StageTransform(translation: SIMD3(Double(k % 16) * ledPanel.width, 0, Double(k / 16) * ledPanel.height))
                    try place(ledPanel, name: "Panel \(wall + 1).\(k + 1)", layer: "Video", cls: "Video", at: t, under: g)
                }
                left -= min(128, left)
                wall += 1
            }
        }

        /// A barrier-run symbol (three products) placed many times along the front of house. Its content
        /// nodes count as objects (they are nodes of the document).
        mutating func addSymbols(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Barriers", layer: "Stage", cls: "Misc")
            let symbol = SymbolDefinition(id: ids.next(), name: "Barrier run")
            try doc.addSymbol(symbol)
            let barrier = misc.last!
            for k in 0..<3 {
                try doc.insert(StageNode(id: ids.next(), name: "Barrier \(k + 1)", kind: barrier.makeNodeKind(),
                                         transform: StageTransform(translation: SIMD3(Double(k) * barrier.width, 0, 0)),
                                         classID: classes["Misc"]!), into: .symbol(symbol.id))
            }
            for i in 0..<(n - 4) {   // the group and the 3 content nodes count too
                let t = StageTransform(translation: SIMD3(-30 + Double(i % 20) * 3.2, -12 - Double(i / 20) * 1.5, 0))
                try doc.add(StageNode(id: ids.next(), name: "Barrier run \(i + 1)", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)),
                                      transform: t, layerID: layers["Stage"], classID: classes["Misc"]!), under: root)
            }
        }

        /// A venue shell (~100k triangles) and imported props sharing 24 meshes of ~4k triangles.
        mutating func addMeshes(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Imported", layer: "Venue", cls: "Venue")
            guard n > 1 else { return }
            let venue = StressDocuments.tessellatedBox(id: ids.next(), name: "Venue shell", size: SIMD3(60, 40, 14), subdivisions: 90)
            doc.meshes.upsert(venue)
            try doc.add(StageNode(id: ids.next(), name: "Venue", kind: .geometry(.mesh(MeshReference(meshID: venue.id, materials: [materials[1]]))),
                                  transform: StageTransform(translation: SIMD3(0, 4, 0)), layerID: layers["Venue"],
                                  classID: classes["Venue"]!, isLocked: true), under: root)
            var props: [MeshID] = []
            for k in 0..<min(24, n - 2) {
                let size = SIMD3<Float>(0.4 + Float(k % 4) * 0.3, 0.4 + Float(k % 3) * 0.25, 0.5 + Float(k % 5) * 0.2)
                let m = StressDocuments.tessellatedBox(id: ids.next(), name: "Prop \(k + 1)", size: size, subdivisions: 18)
                doc.meshes.upsert(m)
                props.append(m.id)
            }
            for i in 0..<(n - 2) {
                let ref = MeshReference(meshID: props[i % props.count], materials: [materials[i % materials.count]])
                let t = StageTransform(translation: SIMD3(-20 + Double(i % 30) * 1.4, 14 + Double(i / 30) * 1.4, 0),
                                       rotationAboutZDegrees: Double(i % 8) * 45)
                try doc.add(StageNode(id: ids.next(), name: "Prop \(i + 1)", kind: .geometry(.mesh(ref)), transform: t,
                                      layerID: layers["Venue"], classID: classes["Venue"]!), under: root)
            }
            meshes = [venue.id] + props
        }

        mutating func addMisc(_ n: Int) throws {
            guard n > 0 else { return }
            let root = try group("Backstage", layer: "Misc", cls: "Misc")
            for i in 0..<(n - 1) {
                let p = misc[i % (misc.count - 1)]
                let t = StageTransform(translation: SIMD3(-14 + Double(i % 20) * 1.5, 12 + Double(i / 20) * 1.5, 0))
                try place(p, name: "\(p.model) \(i + 1)", layer: "Misc", cls: "Misc", at: t, under: root)
            }
        }
    }

    /// A closed box (base at Z = 0) with each face split into `subdivisions`² quads:
    /// 12·s² triangles. One material slot.
    public static func tessellatedBox(id: MeshID = MeshID(), name: String, size: SIMD3<Float>, subdivisions s: Int) -> StageMesh {
        let s = max(1, s)
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        let half = SIMD3<Float>(size.x / 2, size.y / 2, 0)
        let lo = SIMD3<Float>(-half.x, -half.y, 0)
        // (origin, edge u, edge v, normal), counter-clockwise seen from outside.
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (lo, [0, size.y, 0], [size.x, 0, 0], [0, 0, -1]),
            (lo + [0, 0, size.z], [size.x, 0, 0], [0, size.y, 0], [0, 0, 1]),
            (lo, [size.x, 0, 0], [0, 0, size.z], [0, -1, 0]),
            (lo + [size.x, size.y, 0], [-size.x, 0, 0], [0, 0, size.z], [0, 1, 0]),
            (lo + [0, size.y, 0], [0, -size.y, 0], [0, 0, size.z], [-1, 0, 0]),
            (lo + [size.x, 0, 0], [0, size.y, 0], [0, 0, size.z], [1, 0, 0]),
        ]
        for (origin, u, v, n) in faces {
            let base = UInt32(positions.count)
            for j in 0...s {
                for i in 0...s {
                    let a = Float(i) / Float(s), b = Float(j) / Float(s)
                    positions.append(origin + u * a + v * b)
                    normals.append(n)
                    uvs.append([a, b])
                }
            }
            let row = UInt32(s + 1)
            for j in 0..<UInt32(s) {
                for i in 0..<UInt32(s) {
                    let p = base + j * row + i
                    indices += [p, p + 1, p + row + 1, p, p + row + 1, p + row]
                }
            }
        }
        return StageMesh(id: id, name: name, positions: positions, normals: normals, uvs: uvs, parts: [.init(indices: indices)])
    }
}

public enum StressError: Error, Equatable, CustomStringConvertible {
    case missingProduct(String)
    case countMismatch(expected: Int, got: Int)

    public var description: String {
        switch self {
        case .missingProduct(let what): "The catalog has no product for \(what)"
        case .countMismatch(let e, let g): "Built \(g) objects instead of \(e)"
        }
    }
}

/// SplitMix64: reproducible on every platform (unlike `SystemRandomNumberGenerator`).
struct StressRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(below n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
}
