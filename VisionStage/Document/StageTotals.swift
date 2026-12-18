//
//  StageTotals.swift
//  VisionStage
//
//  The overview's counts and load totals, computed from the document (card F-08, keeping the
//  P0-07 rules). Pure logic on VisionStageCore types, so it can be checked on a Mac.
//

import Foundation
import VisionStageCore

nonisolated struct StageTotals: Equatable {
    /// Items: scene nodes that are physical objects (products, fixtures, imported geometry, symbol
    /// instances). Groups, cameras, focus points, light sources and annotations are not counted.
    var itemCount = 0
    /// Items shown in the 3D view: the node, its ancestors, their layers and classes are visible.
    var activeCount = 0
    /// Kilograms, active items only, counting each item's `quantity` (cabinets in a hang).
    var flownWeight: Double = 0
    var groundWeight: Double = 0
    /// Watts, active items only.
    var totalPower = 0
    /// Active items whose totals are unreliable: no catalog product (or an ID the catalog doesn't
    /// know), or a product with an unknown weight (0). Power 0 is not counted: it also means passive.
    var itemsWithoutData = 0
    /// All items (active or not) per catalog category; nil collects items without a product.
    var countByCategory: [CatalogCategory?: Int] = [:]

    var inactiveCount: Int { itemCount - activeCount }

    init() {}

    init(document doc: StageDocument, catalog: ProductCatalog = .bundled) {
        let visible = Set(doc.visibleSceneNodeIDs())
        let world = doc.worldTransforms()
        for id in doc.sceneNodeIDs() {
            guard let node = doc.node(id), Self.isItem(node) else { continue }
            itemCount += 1
            let product = Self.productID(of: node).flatMap { catalog.product(id: $0) }
            countByCategory[product?.category, default: 0] += 1
            guard visible.contains(id) else { continue }
            activeCount += 1
            let quantity = Double(max(1, Self.quantity(of: node)))
            guard let product else { itemsWithoutData += 1; continue }
            if product.weight <= 0 { itemsWithoutData += 1 }
            let weight = product.weight * quantity
            if Self.isFlown(node, world: world[id] ?? node.transform, catalog: catalog) {
                flownWeight += weight
            } else {
                groundWeight += weight
            }
            totalPower += product.power * Int(quantity)
        }
    }

    static func isItem(_ node: StageNode) -> Bool {
        switch node.kind {
        case .parametric, .fixture, .geometry, .symbolInstance: true
        case .group, .lightSource, .camera, .annotation, .focusPoint: false
        }
    }

    static func productID(of node: StageNode) -> String? {
        node.kind.parametric?.catalogProductID ?? node.kind.fixture?.catalogProductID
    }

    /// The `quantity` parameter (cabinets in a line-array hang or a sub stack), 1 when absent.
    static func quantity(of node: StageNode) -> Int {
        node.kind.parametric?.parameters["quantity"]?.intValue ?? 1
    }

    /// Whether the item hangs, by the rule the 3D view draws it with (F-07):
    /// - a light fixture of a hangable shape hangs unless its transform turns it upside down
    ///   (local Z pointing down in the world: the standing convention). A fixture without a catalog
    ///   product is drawn as a hangable shape guessed from its GDTF type, so it counts as hangable;
    /// - a parametric product hangs when its `hung` parameter is true;
    /// - everything else stands on the floor, a deck or a riser.
    static func isFlown(_ node: StageNode, world: StageTransform, catalog: ProductCatalog) -> Bool {
        switch node.kind {
        case .fixture(let f):
            let shape = f.catalogProductID.flatMap { catalog.product(id: $0) }?.shape
            let hangable = shape.map { CatalogProduct.hangableFixtureShapes.contains($0) } ?? true
            return hangable && !TransformEditing.isUpsideDown(world)
        case .parametric(let p):
            return p.parameters["hung"]?.boolValue ?? false
        default:
            return false
        }
    }
}
