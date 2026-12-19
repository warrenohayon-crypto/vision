import Foundation

/// The equipment in a document (or a selection), grouped for a hire list or a rigging and power
/// estimate (card P1-01).
///
/// Four views of the same items:
/// - ``products``: one row per catalog product, the list a rental company prices;
/// - ``fixtureTypes``: light fixtures (and DMX effects) per GDTF type and mode, the lighting view;
/// - ``truss``: truss pieces per type and length, the rigging view;
/// - ``uncatalogued``: items without a known catalog product, grouped by kind and name;
/// - ``deckPieces`` and ``deckLegs``: the platforms and legs of parametric decks (card D1-01), by
///   size and leg length, the staging view. A deck is one item; its weight is its derived weight.
///
/// Fixtures and truss pieces with a catalog product appear both in ``products`` and in their own
/// view, so the views must not be added together; ``totals`` counts each item once.
///
/// Counting follows ``StageItems``, so the totals equal the app's overview (`StageTotals`): units
/// count each item's `quantity` (cabinets in a hang), weights and power are catalog figures and
/// only estimates, and items without a product or with an unknown weight are counted in
/// ``Totals/itemsWithoutWeight``.
public struct EquipmentList: Sendable, Equatable {
    public struct Options: Sendable, Hashable {
        /// Also list items hidden in the 3D view (hidden node, ancestor, layer or class).
        public var includeHidden: Bool

        public init(includeHidden: Bool = false) { self.includeHidden = includeHidden }
    }

    /// How many units hang and how many stand (``StageItems/isFlown(_:world:catalog:)``).
    public struct Counts: Sendable, Equatable {
        /// Nodes (an array of 12 cabinets is one placement).
        public var placements = 0
        /// Physical units (the array above is 12).
        public var quantity = 0
        public var flown = 0
        public var ground = 0

        public init() {}

        mutating func add(_ item: StageItems.Item) {
            placements += 1
            quantity += item.units
            if item.isFlown { flown += item.units } else { ground += item.units }
        }
    }

    public struct ProductRow: Sendable, Equatable, Identifiable {
        public var product: CatalogProduct
        public var counts: Counts
        public var id: String { product.id }
        /// Kilograms per unit; nil when the catalog does not know it (the totals are then estimates).
        public var unitWeight: Double? { product.weight > 0 ? product.weight : nil }
        public var totalWeight: Double? { unitWeight.map { $0 * Double(counts.quantity) } }
        /// Watts per unit; nil when unknown or passive.
        public var unitPower: Int? { product.power > 0 ? product.power : nil }
        public var totalPower: Int? { unitPower.map { $0 * counts.quantity } }
    }

    public struct FixtureTypeRow: Sendable, Equatable {
        public enum Source: String, Sendable, Hashable {
            /// The fixture's GDTF type, from the document's fixture types.
            case gdtf
            /// No GDTF type: the catalog product's brand and model.
            case catalog
            /// Neither: the fixture's name.
            case unknown
        }

        public var source: Source
        /// The catalog product's category (lighting, SFX …), nil without a product.
        public var category: CatalogCategory?
        public var manufacturer: String
        /// The GDTF type name, the catalog model, or the fixture's name.
        public var typeName: String
        public var modeName: String?
        /// Set when ``source`` is `.gdtf`.
        public var fixtureTypeID: FixtureTypeID?
        public var counts: Counts
    }

    public struct TrussRow: Sendable, Equatable {
        /// The catalog product, if the piece has one.
        public var product: CatalogProduct?
        /// The product's brand and model, else the `profile` parameter (e.g. "F34"), else "".
        public var typeName: String
        /// Metres, from the `length` parameter; nil for pieces without one (corners, base plates,
        /// towers). Rows group lengths to the millimetre.
        public var length: Double?
        public var counts: Counts
        /// Metres of truss in this row, when the length is known.
        public var totalLength: Double? { length.map { $0 * Double(counts.quantity) } }
    }

    public struct UncataloguedRow: Sendable, Equatable {
        public var kind: NodeKind.Tag
        /// The GDTF type name for fixtures that have one, the symbol name for symbol instances,
        /// else the node's name.
        public var name: String
        /// A catalog ID the document refers to but the catalog does not know.
        public var unknownProductID: String?
        public var counts: Counts
    }

    /// Platforms of parametric decks with the same system, size and leg length.
    public struct DeckPieceRow: Sendable, Equatable {
        /// The deck system (catalog brand), "" for generic decks.
        public var system: String
        public var longMillimetres: Int
        public var shortMillimetres: Int
        public var standardSize: DeckParameters.PlatformSize?
        /// Centimetres; 0 = lying on the floor.
        public var legCentimetres: Int
        public var count: Int
        /// "2 × 1 m", or the cut size.
        public var sizeLabel: String {
            DeckSummary.PieceRow(longMillimetres: longMillimetres, shortMillimetres: shortMillimetres, standardSize: standardSize,
                                 legCentimetres: legCentimetres, count: count).sizeLabel
        }
    }

    /// Legs of parametric decks with the same system, type and length.
    public struct DeckLegRow: Sendable, Equatable {
        public var system: String
        public var type: DeckParameters.LegType
        public var centimetres: Int
        public var count: Int
    }

    public struct Totals: Sendable, Equatable {
        public var counts = Counts()
        /// Kilograms, items with a known weight only.
        public var flownWeight: Double = 0
        public var groundWeight: Double = 0
        public var totalWeight: Double { flownWeight + groundWeight }
        /// Watts.
        public var totalPower = 0
        /// Items (nodes) without a catalog product or with an unknown weight: the weights are
        /// estimates when this is not 0. The app's overview calls it `itemsWithoutData`.
        public var itemsWithoutWeight = 0
        /// Items (nodes) without a power figure: no catalog product, or a product whose power is
        /// unknown or 0 (passive equipment). The power total leaves them out.
        public var itemsWithoutPower = 0

        public init() {}
    }

    public var products: [ProductRow] = []
    public var fixtureTypes: [FixtureTypeRow] = []
    public var truss: [TrussRow] = []
    public var uncatalogued: [UncataloguedRow] = []
    public var deckPieces: [DeckPieceRow] = []
    public var deckLegs: [DeckLegRow] = []
    public var totals = Totals()

    /// True when some weights are missing, so the weight totals are lower bounds.
    public var weightsAreEstimates: Bool { totals.itemsWithoutWeight > 0 }

    public init() {}

    /// Builds the list.
    /// - Parameter selection: when given, only these nodes and their descendants (a selection).
    public init(document: StageDocument, selection: [NodeID]? = nil, options: Options = Options(),
                catalog: ProductCatalog = .bundled) {
        let items = StageItems.items(in: document, selection: selection, catalog: catalog)
            .filter { options.includeHidden || $0.isVisible }
        self.init(items: items, document: document)
    }

    /// Builds the list from items already chosen (``StageItems/items(in:selection:catalog:)``).
    public init(items: [StageItems.Item], document: StageDocument) {
        var products: [String: ProductRow] = [:]
        struct FixtureKey: Hashable { var source: FixtureTypeRow.Source; var key: String; var mode: String? }
        var fixtures: [FixtureKey: FixtureTypeRow] = [:]
        struct TrussKey: Hashable { var type: String; var millimetres: Int? }
        var truss: [TrussKey: TrussRow] = [:]
        struct OtherKey: Hashable { var kind: NodeKind.Tag; var name: String; var unknownID: String? }
        var others: [OtherKey: UncataloguedRow] = [:]
        struct PieceKey: Hashable { var system: String; var long: Int; var short: Int; var standard: DeckParameters.PlatformSize?; var leg: Int }
        var pieces: [PieceKey: DeckPieceRow] = [:]
        struct LegKey: Hashable { var system: String; var type: DeckParameters.LegType; var centimetres: Int }
        var legs: [LegKey: DeckLegRow] = [:]

        for item in items {
            let node = item.node
            totals.counts.add(item)
            if let product = item.product {
                products[product.id, default: ProductRow(product: product, counts: Counts())].counts.add(item)
                let weight = product.weight * Double(item.units)
                if product.weight <= 0 {
                    totals.itemsWithoutWeight += 1
                } else if item.isFlown {
                    totals.flownWeight += weight
                } else {
                    totals.groundWeight += weight
                }
                if product.power > 0 { totals.totalPower += product.power * item.units } else { totals.itemsWithoutPower += 1 }
            } else if let deck = item.deck {
                if let weight = deck.weight {
                    if item.isFlown { totals.flownWeight += weight } else { totals.groundWeight += weight }
                } else {
                    totals.itemsWithoutWeight += 1
                }
                totals.itemsWithoutPower += 1
                let system = node.kind.parametric.flatMap(DeckParameters.init)?.system ?? ""
                for r in deck.pieces {
                    let key = PieceKey(system: system, long: r.longMillimetres, short: r.shortMillimetres, standard: r.standardSize, leg: r.legCentimetres)
                    pieces[key, default: DeckPieceRow(system: system, longMillimetres: r.longMillimetres, shortMillimetres: r.shortMillimetres,
                                                      standardSize: r.standardSize, legCentimetres: r.legCentimetres, count: 0)].count += r.count
                }
                for r in deck.legs {
                    let key = LegKey(system: system, type: r.type, centimetres: r.centimetres)
                    legs[key, default: DeckLegRow(system: system, type: r.type, centimetres: r.centimetres, count: 0)].count += r.count
                }
            } else {
                totals.itemsWithoutWeight += 1
                totals.itemsWithoutPower += 1
                let unknownID = StageItems.productID(of: node)
                let key = OtherKey(kind: node.kind.tag, name: Self.uncataloguedName(of: node, in: document), unknownID: unknownID)
                others[key, default: UncataloguedRow(kind: key.kind, name: key.name, unknownProductID: unknownID,
                                                     counts: Counts())].counts.add(item)
            }

            if case .fixture(let f) = node.kind {
                let row: FixtureTypeRow
                let key: FixtureKey
                if let ref = f.gdtf, let type = document.fixtureTypes[ref.fixtureTypeID] {
                    key = FixtureKey(source: .gdtf, key: ref.fixtureTypeID.description, mode: f.modeName)
                    row = FixtureTypeRow(source: .gdtf, category: item.product?.category, manufacturer: type.manufacturer, typeName: type.name,
                                         modeName: f.modeName, fixtureTypeID: ref.fixtureTypeID, counts: Counts())
                } else if let product = item.product {
                    key = FixtureKey(source: .catalog, key: product.id, mode: f.modeName)
                    row = FixtureTypeRow(source: .catalog, category: product.category, manufacturer: product.brand, typeName: product.model,
                                         modeName: f.modeName, fixtureTypeID: nil, counts: Counts())
                } else {
                    key = FixtureKey(source: .unknown, key: node.name, mode: f.modeName)
                    row = FixtureTypeRow(source: .unknown, category: nil, manufacturer: "", typeName: node.name,
                                         modeName: f.modeName, fixtureTypeID: nil, counts: Counts())
                }
                fixtures[key, default: row].counts.add(item)
            }

            if case .parametric(let p) = node.kind, p.typeID == .truss {
                let length = p.parameters["length"]?.doubleValue
                let millimetres = length.map { Int(($0 * 1000).rounded()) }
                let type = item.product.map { "\($0.brand) \($0.model)" } ?? p.parameters["profile"]?.stringValue ?? ""
                let key = TrussKey(type: type, millimetres: millimetres)
                truss[key, default: TrussRow(product: item.product, typeName: type,
                                             length: millimetres.map { Double($0) / 1000 }, counts: Counts())].counts.add(item)
            }
        }

        let categoryOrder = Dictionary(uniqueKeysWithValues: CatalogCategory.allCases.enumerated().map { ($1, $0) })
        self.products = products.values.sorted {
            (categoryOrder[$0.product.category] ?? 0, $0.product.brand, $0.product.model, $0.product.id)
                < (categoryOrder[$1.product.category] ?? 0, $1.product.brand, $1.product.model, $1.product.id)
        }
        self.fixtureTypes = fixtures.values.sorted {
            ($0.manufacturer, $0.typeName, $0.modeName ?? "", $0.source.rawValue)
                < ($1.manufacturer, $1.typeName, $1.modeName ?? "", $1.source.rawValue)
        }
        self.truss = truss.values.sorted {
            ($0.typeName, $0.length ?? -1) < ($1.typeName, $1.length ?? -1)
        }
        self.deckPieces = pieces.values.sorted {
            ($0.system, -$0.longMillimetres * $0.shortMillimetres, -$0.longMillimetres, $0.legCentimetres)
                < ($1.system, -$1.longMillimetres * $1.shortMillimetres, -$1.longMillimetres, $1.legCentimetres)
        }
        self.deckLegs = legs.values.sorted {
            ($0.system, $0.type.rawValue, $0.centimetres) < ($1.system, $1.type.rawValue, $1.centimetres)
        }
        self.uncatalogued = others.values.sorted {
            ($0.kind.rawValue, $0.name, $0.unknownProductID ?? "") < ($1.kind.rawValue, $1.name, $1.unknownProductID ?? "")
        }
    }

    /// The name an item without a catalog product is listed under.
    static func uncataloguedName(of node: StageNode, in document: StageDocument) -> String {
        switch node.kind {
        case .fixture(let f):
            if let ref = f.gdtf, let type = document.fixtureTypes[ref.fixtureTypeID] {
                return type.manufacturer.isEmpty ? type.name : "\(type.manufacturer) \(type.name)"
            }
        case .symbolInstance(let s):
            if let symbol = document.symbol(s.symbolID) { return symbol.name }
        default:
            break
        }
        return node.name
    }
}
