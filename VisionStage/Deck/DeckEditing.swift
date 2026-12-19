//
//  DeckEditing.swift
//  VisionStage
//
//  The parametric stage deck's edits and display text (card D1-01): adding a deck from the
//  Library, editing its parameters from the inspector (each edit one undo step), and the names
//  and summary lines the views show. Foundation and VisionStageCore only, so it can be checked
//  on a Mac (AppLogicTests).
//

import Foundation
import VisionStageCore

extension StageEditor {
    /// The parametric deck parameters of a node, nil when it is not a parametric deck.
    func deck(of id: NodeID) -> DeckParameters? {
        document.node(id)?.kind.parametric.flatMap(DeckParameters.init)
    }

    /// True for an older deck (a catalog platform, an assembled stage) that can become parametric.
    func canConvertToParametricDeck(_ id: NodeID) -> Bool {
        guard let p = document.node(id)?.kind.parametric else { return false }
        return p.typeID == .deck && p.importedGeometry.isEmpty && !DeckParameters.isParametricDeck(p)
    }

    /// Adds a parametric deck downstage centre (where the Library puts staging), on the first
    /// layer, and selects it.
    func addDeck(_ deck: DeckParameters, name: String = DeckText.defaultName) {
        let position = Self.defaultDeckPosition(sameKindCount: document.sceneNodeIDs().filter { id in
            document.node(id)?.kind.parametric?.typeID == .deck
        }.count)
        insertOnFirstLayer(actionName: String(localized: "Add \(name)")) { layerID in
            deck.makeNode(name: name, position: position, layerID: layerID)
        }
    }

    /// The Library's staging spot (8 m upstage of the origin, model space), moved 2 m to the right
    /// for each deck already there so new decks don't overlap exactly.
    nonisolated static func defaultDeckPosition(sameKindCount: Int) -> SIMD3<Double> {
        SIMD3(Double(sameKindCount % 7) * 2, 8, 0)
    }

    /// Sets a deck's parameters as one undo step (an older deck becomes parametric). Nothing
    /// happens when they are unchanged.
    func setDeck(_ id: NodeID, _ deck: DeckParameters, actionName: String = String(localized: "Edit Deck")) {
        guard let p = document.node(id)?.kind.parametric, p.typeID == .deck else { return }
        if let current = DeckParameters(p), current == deck.clamped { return }
        perform(SetNodeValuesCommand.setDeck(deck, of: [id], in: document, actionName: actionName))
    }

    /// Edits one value of a deck (`body` changes a copy) as one undo step.
    func editDeck(_ id: NodeID, actionName: String = String(localized: "Edit Deck"), _ body: (inout DeckParameters) -> Void) {
        guard var deck = deck(of: id) else { return }
        body(&deck)
        setDeck(id, deck, actionName: actionName)
    }

    /// Turns an older deck into a parametric deck of the same size and height.
    func convertToParametricDeck(_ id: NodeID) {
        guard canConvertToParametricDeck(id), let p = document.node(id)?.kind.parametric else { return }
        setDeck(id, DeckParameters(converting: p), actionName: String(localized: "Make Parametric Deck"))
    }
}

/// Names and lines the deck views show, in the UI language.
enum DeckText {
    static var defaultName: String { String(localized: "Stage Deck", comment: "Name of a new parametric deck.") }

    static func name(_ size: DeckParameters.PlatformSize) -> String { size.label }

    static func name(_ o: DeckParameters.Orientation) -> String {
        switch o {
        case .alongWidth: String(localized: "Long Side Across", comment: "Deck platforms: long side runs left to right.")
        case .alongDepth: String(localized: "Long Side Front to Back", comment: "Deck platforms: long side runs from the front to the back.")
        }
    }

    static func name(_ e: DeckParameters.Edge) -> String {
        switch e {
        case .front: String(localized: "deck.edge.front", defaultValue: "Front", comment: "Deck edge facing the audience.")
        case .back: String(localized: "deck.edge.back", defaultValue: "Back", comment: "Deck edge away from the audience.")
        case .left: String(localized: "deck.edge.left", defaultValue: "Left", comment: "Deck edge on the left as seen from the audience.")
        case .right: String(localized: "deck.edge.right", defaultValue: "Right", comment: "Deck edge on the right as seen from the audience.")
        }
    }

    static func name(_ m: DeckParameters.HeightMode) -> String {
        switch m {
        case .level: String(localized: "deck.height.level", defaultValue: "Level", comment: "Deck height mode: flat.")
        case .rake: String(localized: "Raked", comment: "Deck height mode: sloping at an angle.")
        case .corners: String(localized: "Per Corner", comment: "Deck height mode: one height per corner.")
        }
    }

    static func name(_ t: DeckParameters.LegType) -> String {
        switch t {
        case .round: String(localized: "Round Legs", comment: "Deck leg type: fixed round tube.")
        case .square: String(localized: "Square Legs", comment: "Deck leg type: fixed square leg.")
        case .telescopic: String(localized: "Telescopic Legs", comment: "Deck leg type: adjustable.")
        case .scaffold: String(localized: "Scaffold Tube", comment: "Deck leg type: scaffold tube on a base plate.")
        }
    }

    static func name(_ m: DeckParameters.TopMaterial) -> String {
        switch m {
        case .blackMatte: String(localized: "Black Matte", comment: "Deck top surface.")
        case .greyAntiSlip: String(localized: "Grey Anti-Slip", comment: "Deck top surface.")
        case .birchPlywood: String(localized: "Birch Plywood", comment: "Deck top surface.")
        case .blackDance: String(localized: "Black Dance Floor", comment: "Deck top surface.")
        case .whiteDance: String(localized: "White Dance Floor", comment: "Deck top surface.")
        }
    }

    /// A deck system (catalog brand), or "Generic" for none.
    static func system(_ brand: String?) -> String {
        guard let brand, !brand.isEmpty else { return String(localized: "Generic", comment: "Brand of unbranded products.") }
        return CatalogProduct.displayBrand(brand)
    }

    /// "4 × 2 × 1 m, legs 50 cm" — count, size and leg length of one piece row.
    static func pieceLine(_ row: DeckSummary.PieceRow) -> String {
        if row.legCentimetres == 0 {
            return String(localized: "\(row.count) × \(row.sizeLabel), on the floor", comment: "Deck pieces: count and platform size, no legs.")
        }
        return String(localized: "\(row.count) × \(row.sizeLabel), legs \(row.legCentimetres) cm",
                      comment: "Deck pieces: count, platform size and leg length in centimetres.")
    }

    /// "16 × 50 cm" — count and length of one leg row.
    static func legLine(_ row: DeckSummary.LegRow) -> String {
        String(localized: "\(row.count) × \(row.centimetres) cm", comment: "Deck legs: count and length in centimetres.")
    }

    /// The weight, with where it comes from; nil when unknown.
    static func weight(_ s: DeckSummary) -> String? {
        guard let w = s.weight else { return nil }
        let kg = w.formatted(.number.precision(.fractionLength(0)))
        switch s.weightSource {
        case .catalog: return String(localized: "\(kg) kg", comment: "Deck weight from catalog data.")
        case .catalogScaled: return String(localized: "≈ \(kg) kg (some sizes estimated)", comment: "Deck weight, partly estimated from other sizes.")
        case .unknown: return nil
        }
    }

    /// The load rating note shown under the summary.
    static func loadNote(_ s: DeckSummary) -> String {
        var text: String
        if let rating = s.loadRating {
            let value = rating.formatted(.number.precision(.fractionLength(0)))
            text = String(localized: "Rated \(value) kg/m² distributed load (catalog figure).", comment: "Deck load rating note.")
        } else {
            text = String(localized: "No load rating in the catalog for this system.", comment: "Deck load rating note.")
        }
        if s.rakeAngle != nil || s.maxHeight - s.minHeight > 0.0005 {
            text += " " + String(localized: "Raked decks need bracing and a lower rating.", comment: "Deck load rating note for raked decks.")
        }
        return text + " " + String(localized: "Planning estimate: check the manufacturer’s data before building.", comment: "Deck load rating note.")
    }

    /// An angle typed in degrees, with an optional ° sign and a dot or comma decimal mark.
    static func parseAngle(_ text: String) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("°") { t = String(t.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let v = Double(t.replacingOccurrences(of: ",", with: ".")), v.isFinite else { return nil }
        return v
    }

    static func formatAngle(_ degrees: Double) -> String {
        var text = String(format: "%.2f", degrees)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "°"
    }
}
