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

    /// Counts with the shared rules of ``StageItems`` (VisionStageCore), which the equipment list
    /// (P1-01) uses too, so the overview and the exported list agree.
    init(document doc: StageDocument, catalog: ProductCatalog = .bundled) {
        for item in StageItems.items(in: doc, catalog: catalog) {
            itemCount += 1
            countByCategory[item.category, default: 0] += 1
            guard item.isVisible else { continue }
            activeCount += 1
            if item.lacksWeightData { itemsWithoutData += 1 }
            // Catalog weight times units, or a parametric deck's derived weight (D1-01).
            let weight = item.totalWeight ?? 0
            if item.isFlown {
                flownWeight += weight
            } else {
                groundWeight += weight
            }
            // Catalog power times units, or a LED wall's or line array's derived power (D1-02).
            if let power = item.totalPower {
                totalPower += Int(power.rounded())
            } else if let product = item.product {
                totalPower += product.power * item.units
            }
        }
    }

    static func isItem(_ node: StageNode) -> Bool { StageItems.isItem(node) }

    static func productID(of node: StageNode) -> String? { StageItems.productID(of: node) }

    /// The `quantity` parameter (cabinets in a line-array hang or a sub stack), 1 when absent.
    static func quantity(of node: StageNode) -> Int { StageItems.quantity(of: node) }

    /// Whether the item hangs, by the rule the 3D view draws it with (F-07); see
    /// ``StageItems/isFlown(_:world:catalog:)``.
    static func isFlown(_ node: StageNode, world: StageTransform, catalog: ProductCatalog) -> Bool {
        StageItems.isFlown(node, world: world, catalog: catalog)
    }
}
