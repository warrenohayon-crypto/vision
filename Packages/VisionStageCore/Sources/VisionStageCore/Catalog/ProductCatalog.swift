import Foundation

/// The built-in product catalog, loaded from data (card F-06).
///
/// The bundled `ProductCatalog.json` is generated from `Tools/CatalogGenerator/CatalogSource/ProductLibrary.swift`
/// by `Tools/generate-catalog.sh`, which also checks it field by field against the Swift values.
/// Regenerate it after changing the Swift catalog; do not edit the JSON by hand.
public struct ProductCatalog: Sendable, Equatable {
    /// The JSON schema version this code reads.
    public static let schemaVersion = 1

    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case resourceMissing
        case unsupportedSchemaVersion(Int)

        public var description: String {
            switch self {
            case .resourceMissing: "ProductCatalog.json is missing from the VisionStageCore bundle"
            case .unsupportedSchemaVersion(let v): "Unsupported product catalog schema version \(v) (expected \(ProductCatalog.schemaVersion))"
            }
        }
    }

    /// All products, in catalog order.
    public let products: [CatalogProduct]
    /// First product wins on a duplicate ID, as in the app; ``duplicateIDs`` reports duplicates.
    private let indexByID: [String: Int]

    public init(products: [CatalogProduct]) {
        self.products = products
        var index: [String: Int] = [:]
        for (i, p) in products.enumerated() where index[p.id] == nil { index[p.id] = i }
        self.indexByID = index
    }

    /// Decodes a catalog JSON file (`{"schemaVersion": 1, "products": [...]}`). Unknown category or
    /// shape keys are decoding errors.
    public init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.schemaVersion == Self.schemaVersion else { throw LoadError.unsupportedSchemaVersion(file.schemaVersion) }
        self.init(products: file.products)
    }

    /// Loads the catalog bundled with the package.
    public static func loadBundled() throws -> ProductCatalog {
        guard let url = Bundle.module.url(forResource: "ProductCatalog", withExtension: "json") else {
            throw LoadError.resourceMissing
        }
        return try ProductCatalog(data: Data(contentsOf: url))
    }

    /// The bundled catalog, loaded once. The resource ships with the package and is checked by the
    /// tests, so failing to load it is a build error, not a runtime condition.
    public static let bundled: ProductCatalog = {
        do { return try loadBundled() } catch { fatalError("Cannot load the bundled product catalog: \(error)") }
    }()

    public func product(id: String) -> CatalogProduct? { indexByID[id].map { products[$0] } }

    public func contains(id: String) -> Bool { indexByID[id] != nil }

    /// IDs that occur more than once, in first-occurrence order; empty for a valid catalog.
    public var duplicateIDs: [String] {
        guard indexByID.count != products.count else { return [] }
        var seen = Set<String>(), reported = Set<String>(), result: [String] = []
        for p in products where !seen.insert(p.id).inserted && reported.insert(p.id).inserted { result.append(p.id) }
        return result
    }

    public func products(in category: CatalogCategory) -> [CatalogProduct] { products.filter { $0.category == category } }

    /// Sorted brand names, optionally limited to one category.
    public func brands(in category: CatalogCategory? = nil) -> [String] {
        let items = category.map { products(in: $0) } ?? products
        return Set(items.map(\.brand)).sorted()
    }

    private struct File: Decodable {
        var schemaVersion: Int
        var products: [CatalogProduct]
    }
}
