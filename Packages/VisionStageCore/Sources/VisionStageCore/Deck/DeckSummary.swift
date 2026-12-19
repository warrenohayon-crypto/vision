import Foundation

/// The catalog's stage platforms (family "Stage Decks"), as deck systems.
public enum DeckCatalog {
    /// The catalog family of single stage platforms.
    public static let platformFamily = "Stage Decks"

    /// The platform products (shape `stageDeck`, family "Stage Decks").
    public static func platforms(in catalog: ProductCatalog = .bundled) -> [CatalogProduct] {
        catalog.products.filter { $0.shape == .stageDeck && $0.family == platformFamily }
    }

    /// Brands that make platforms, in catalog order (the deck "systems").
    public static func systems(in catalog: ProductCatalog = .bundled) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for p in platforms(in: catalog) where seen.insert(p.brand).inserted { out.append(p.brand) }
        return out
    }

    /// The rated distributed load written in a product's specs ("… 750 kg/m²"), kg/m².
    public static func loadRating(of product: CatalogProduct) -> Double? {
        guard let range = product.specs.range(of: #"(\d+(?:[.,]\d+)?)\s*kg/m²"#, options: .regularExpression) else { return nil }
        let number = product.specs[range].prefix { $0.isNumber || $0 == "." || $0 == "," }
        return Double(number.replacingOccurrences(of: ",", with: "."))
    }
}

/// What a deck is made of and weighs (card D1-01): piece counts by platform size and leg length,
/// legs by type and length, area, weight and load rating. Figures are planning estimates.
public struct DeckSummary: Sendable, Equatable {
    /// Platforms of one size whose legs are the same length (to the centimetre).
    public struct PieceRow: Sendable, Equatable, Hashable {
        /// Long side then short side, millimetres.
        public var longMillimetres: Int
        public var shortMillimetres: Int
        /// The standard size, nil for cut-to-size platforms.
        public var standardSize: DeckParameters.PlatformSize?
        /// The platform's leg length (the longest of its legs), centimetres; 0 = no legs.
        public var legCentimetres: Int
        public var count: Int

        /// "2 × 1 m", or the sides in metres for a cut platform ("1.3 × 1 m").
        public var sizeLabel: String {
            if let standardSize { return standardSize.label }
            func m(_ mm: Int) -> String {
                var s = String(format: "%.3f", Double(mm) / 1000)
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s.removeLast() }
                return s
            }
            return "\(m(longMillimetres)) × \(m(shortMillimetres)) m"
        }
    }

    /// Legs of one type and length (to the centimetre).
    public struct LegRow: Sendable, Equatable, Hashable {
        public var type: DeckParameters.LegType
        public var centimetres: Int
        public var count: Int
    }

    /// Where the weight comes from.
    public enum WeightSource: String, Sendable, Equatable {
        /// Every platform matched a catalog product of its size (weights include the legs).
        case catalog
        /// Some sizes are not in the catalog: their weight is scaled by area from the system's
        /// platforms.
        case catalogScaled
        /// The catalog has no platforms of the system: weight unknown.
        case unknown
    }

    public var pieces: [PieceRow]
    public var legs: [LegRow]
    public var platformCount: Int
    public var legCount: Int
    /// Plan area, m².
    public var area: Double
    /// Area of the (possibly sloped) top, m².
    public var topArea: Double
    /// Kilograms (platforms with their legs; rails and skirts not included); nil when unknown.
    public var weight: Double?
    public var weightSource: WeightSource
    /// Rated distributed load from the system's catalog data, kg/m²; nil when unknown.
    public var loadRating: Double?
    public var railLength: Double
    public var skirtLength: Double
    /// Heights the attached stairs must climb, metres, in ``DeckParameters/stairs`` order.
    public var stairHeights: [Double]
    public var maxHeight: Double
    public var minHeight: Double
    public var rakeAngle: Double?

    public init(_ layout: DeckLayout, catalog: ProductCatalog = .bundled) {
        let p = layout.parameters
        struct PieceKey: Hashable { var long: Int; var short: Int; var standard: DeckParameters.PlatformSize?; var leg: Int }
        var pieceCounts: [PieceKey: Int] = [:]
        var legCounts: [Int: Int] = [:]
        for platform in layout.platforms {
            let sides = platform.sideMillimetres
            let longest = platform.legs.map(\.length).max() ?? 0
            pieceCounts[PieceKey(long: sides.long, short: sides.short, standard: platform.standardSize,
                                 leg: Int((longest * 100).rounded())), default: 0] += 1
            for leg in platform.legs { legCounts[Int((leg.length * 100).rounded()), default: 0] += 1 }
        }
        pieces = pieceCounts.map { PieceRow(longMillimetres: $0.key.long, shortMillimetres: $0.key.short, standardSize: $0.key.standard,
                                            legCentimetres: $0.key.leg, count: $0.value) }
            .sorted { (-$0.longMillimetres * $0.shortMillimetres, -$0.longMillimetres, $0.legCentimetres)
                < (-$1.longMillimetres * $1.shortMillimetres, -$1.longMillimetres, $1.legCentimetres) }
        legs = legCounts.map { LegRow(type: p.legType, centimetres: $0.key, count: $0.value) }.sorted { $0.centimetres < $1.centimetres }
        platformCount = layout.platforms.count
        legCount = layout.platforms.reduce(0) { $0 + $1.legs.count }
        area = p.width * p.depth
        topArea = layout.platforms.reduce(0) { total, platform in
            let t = platform.cornerTops
            let sx = ((t[1] + t[3]) - (t[0] + t[2])) / (2 * platform.size.x)
            let sy = ((t[2] + t[3]) - (t[0] + t[1])) / (2 * platform.size.y)
            return total + platform.area * (1 + sx * sx + sy * sy).squareRoot()
        }
        railLength = layout.railLength
        skirtLength = layout.skirtLength
        stairHeights = layout.stairPoints.map(\.height)
        maxHeight = p.maxHeight
        minHeight = p.minHeight
        rakeAngle = p.heightMode == .rake && p.rakeAngle > 0 ? p.rakeAngle : nil

        // Weight and load rating from the system's catalog platforms.
        let all = DeckCatalog.platforms(in: catalog)
        let system = p.system.flatMap { s in all.contains { $0.brand == s } ? s : nil }
        let candidates = all.filter { system == nil || $0.brand == system }
        var total = 0.0
        var source = WeightSource.catalog
        if candidates.isEmpty {
            source = .unknown
        } else {
            for platform in layout.platforms {
                let top = platform.meanTop
                func nearest(_ list: [CatalogProduct]) -> CatalogProduct? {
                    list.min { (abs($0.height - top), $0.id) < (abs($1.height - top), $1.id) }
                }
                let sameSize = candidates.filter {
                    abs(max($0.width, $0.depth) - max(platform.size.x, platform.size.y)) < 0.005
                        && abs(min($0.width, $0.depth) - min(platform.size.x, platform.size.y)) < 0.005
                }
                if let product = nearest(sameSize), product.weight > 0 {
                    total += product.weight
                } else if let product = nearest(candidates.filter { $0.weight > 0 }) {
                    total += product.weight * platform.area / (product.width * product.depth)
                    source = .catalogScaled
                } else {
                    source = .unknown
                }
            }
        }
        weight = source == .unknown ? nil : total
        weightSource = source
        loadRating = candidates.compactMap(DeckCatalog.loadRating(of:)).min()
    }
}

extension DeckParameters {
    /// The deck's layout.
    public var layout: DeckLayout { DeckLayout(self) }
    /// The deck's derived figures.
    public func summary(catalog: ProductCatalog = .bundled) -> DeckSummary { DeckSummary(DeckLayout(self), catalog: catalog) }
}
