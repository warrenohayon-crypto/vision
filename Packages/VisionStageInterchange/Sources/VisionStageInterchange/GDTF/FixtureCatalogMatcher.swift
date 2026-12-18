import Foundation
import VisionStageCore

/// Matches GDTF fixture types to products of the built-in ``ProductCatalog`` by manufacturer and
/// name, so imported fixtures get the catalog's planning data (size, weight, power) and icon.
///
/// Names are compared after folding case and dropping everything but letters and digits.
/// - The manufacturer must equal the brand, or the words of one must start with the words of the
///   other ("Robe Lighting" ↔ "Robe", but not "Robert Juliat").
/// - Then an exact model match wins; otherwise the longest catalog model (at least 4 characters)
///   contained in the GDTF name, long name or short name ("Robin MegaPointe" → "MegaPointe"). A
///   short GDTF name is never matched by containment the other way ("Spot" does not pick "BMFL Spot").
public struct FixtureCatalogMatcher: Sendable {
    public struct Match: Sendable, Equatable {
        public var productID: String
        /// The names are equal after folding, not just contained.
        public var isExact: Bool
    }

    private struct Entry: Sendable {
        var id: String
        var brand: String
        var brandWords: [String]
        var model: String
    }

    private let entries: [Entry]

    public init(catalog: ProductCatalog) {
        entries = catalog.products.map {
            Entry(id: $0.id, brand: Self.fold($0.brand), brandWords: Self.words($0.brand), model: Self.fold($0.model))
        }
    }

    public func match(manufacturer: String, names: [String]) -> Match? {
        let maker = Self.fold(manufacturer)
        let makerWords = Self.words(manufacturer)
        guard maker.count >= 2 else { return nil }
        let candidates = Set(names.map(Self.fold).filter { $0.count >= 2 })
        guard !candidates.isEmpty else { return nil }
        var best: (score: Int, length: Int, match: Match)?
        for e in entries where !e.model.isEmpty && Self.brandMatches(e, maker: maker, makerWords: makerWords) {
            var score = 0
            if candidates.contains(e.model) {
                score = 3
            } else if e.model.count >= 4, candidates.contains(where: { $0.contains(e.model) }) {
                score = 2
            }
            guard score > 0 else { continue }
            if best == nil || (score, e.model.count) > (best!.score, best!.length) {
                best = (score, e.model.count, Match(productID: e.id, isExact: score == 3))
            }
        }
        return best?.match
    }

    public func match(_ type: GDTFFixtureType) -> Match? {
        let names = [type.name, type.details?.longName, type.details?.shortName].compactMap { $0 }
        return match(manufacturer: type.manufacturer, names: names)
    }

    private static func brandMatches(_ e: Entry, maker: String, makerWords: [String]) -> Bool {
        guard e.brand.count >= 2 else { return false }
        if e.brand == maker { return true }
        guard !e.brandWords.isEmpty, !makerWords.isEmpty else { return false }
        return makerWords.starts(with: e.brandWords) || e.brandWords.starts(with: makerWords)
    }

    /// Folded words: "Clay Paky S.p.A." → ["clay", "paky", "s", "p", "a"].
    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    static func fold(_ s: String) -> String {
        String(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}
