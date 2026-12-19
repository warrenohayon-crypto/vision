import Foundation

/// The rules that decide what a document's physical items are and how they count: shared by the
/// app's overview totals (`StageTotals`, cards F-08 and P0-07) and ``EquipmentList`` (card P1-01),
/// so both give the same numbers.
public enum StageItems {
    /// Items are scene nodes that are physical objects: products, fixtures, imported geometry and
    /// symbol instances (one item each; the symbol's content is not expanded). Groups, cameras,
    /// focus points, light sources and annotations are not items.
    public static func isItem(_ node: StageNode) -> Bool {
        switch node.kind {
        case .parametric, .fixture, .geometry, .symbolInstance: true
        case .group, .lightSource, .camera, .annotation, .focusPoint: false
        }
    }

    /// The catalog product ID of a parametric object or fixture, if it has one.
    public static func productID(of node: StageNode) -> String? {
        node.kind.parametric?.catalogProductID ?? node.kind.fixture?.catalogProductID
    }

    /// The `quantity` parameter (cabinets in a line-array hang or a sub stack), 1 when absent.
    /// Not clamped: use ``units(of:)`` when counting.
    public static func quantity(of node: StageNode) -> Int {
        node.kind.parametric?.parameters["quantity"]?.intValue ?? 1
    }

    /// How many physical units the node stands for: its ``quantity(of:)``, at least 1.
    public static func units(of node: StageNode) -> Int { max(1, quantity(of: node)) }

    /// True when the transform's local up axis points down in the world (the F-07 standing
    /// fixture convention). The app's `TransformEditing.isUpsideDown` is the same test.
    public static func isUpsideDown(_ t: StageTransform) -> Bool {
        t.matrix.columns.2.z < 0
    }

    /// Whether the item hangs, by the rule the 3D view draws it with (F-07):
    /// - a light fixture of a hangable shape hangs unless its world transform turns it upside down
    ///   (the standing convention). A fixture without a catalog product is drawn as a hangable
    ///   shape guessed from its GDTF type, so it counts as hangable;
    /// - a parametric object hangs when its `hung` parameter is true;
    /// - everything else stands on the floor, a deck or a riser.
    public static func isFlown(_ node: StageNode, world: StageTransform, catalog: ProductCatalog) -> Bool {
        switch node.kind {
        case .fixture(let f):
            let shape = f.catalogProductID.flatMap { catalog.product(id: $0) }?.shape
            let hangable = shape.map { CatalogProduct.hangableFixtureShapes.contains($0) } ?? true
            return hangable && !isUpsideDown(world)
        case .parametric(let p):
            return p.parameters["hung"]?.boolValue ?? false
        default:
            return false
        }
    }

    /// One item of a document, with what the totals need.
    public struct Item: Sendable, Equatable {
        public var node: StageNode
        /// The catalog product, nil when the node has none or its ID is unknown to the catalog.
        public var product: CatalogProduct?
        /// Physical units (``StageItems/units(of:)``).
        public var units: Int
        public var isFlown: Bool
        /// Shown in the 3D view: the node, its ancestors, their layers and classes are visible.
        public var isVisible: Bool
        /// A parametric deck's pieces and weight (card D1-01); nil for other items.
        public var deck: DeckSummary?

        public var id: NodeID { node.id }
        /// The totals cannot be trusted for this item: no product, or a product of unknown weight
        /// (a deck: no catalog platform data). (Power 0 is not counted: it also means passive.)
        public var lacksWeightData: Bool { totalWeight == nil }
        /// Kilograms for the whole item: the product's weight times its units, or a deck's derived
        /// weight; nil when unknown.
        public var totalWeight: Double? {
            if let deck { return deck.weight }
            guard let product, product.weight > 0 else { return nil }
            return product.weight * Double(units)
        }
        /// The catalog category, with parametric decks counted as staging.
        public var category: CatalogCategory? { product?.category ?? (deck != nil ? .staging : nil) }
    }

    /// The document's items in scene (pre-order) order.
    ///
    /// - Parameter selection: when given, only these nodes and their descendants; IDs that are not
    ///   in the scene (symbol content, unknown IDs) are ignored.
    public static func items(in document: StageDocument, selection: [NodeID]? = nil,
                             catalog: ProductCatalog = .bundled) -> [Item] {
        let visible = Set(document.visibleSceneNodeIDs())
        let world = document.worldTransforms()
        let selected = selection.map(Set.init)
        var result: [Item] = []
        for id in document.sceneNodeIDs() {
            guard let node = document.node(id), isItem(node) else { continue }
            if let selected, !selected.contains(id), !document.ancestorIDs(of: id).contains(where: selected.contains) {
                continue
            }
            let product = productID(of: node).flatMap { catalog.product(id: $0) }
            let deck = node.kind.parametric.flatMap(DeckParameters.init).map { $0.summary(catalog: catalog) }
            result.append(Item(node: node, product: product, units: units(of: node),
                               isFlown: isFlown(node, world: world[id] ?? node.transform, catalog: catalog),
                               isVisible: visible.contains(id), deck: deck))
        }
        return result
    }
}
