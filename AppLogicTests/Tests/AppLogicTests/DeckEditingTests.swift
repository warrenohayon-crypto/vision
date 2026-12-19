import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// D1-01: the deck's Library and inspector edits through the editor, and the overview totals.
@Suite("Parametric deck editing")
@MainActor
struct DeckEditingTests {
    @Test func addingADeckSelectsItOnTheFirstLayerAsOneUndoStep() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addDeck(DeckParameters(width: 6, depth: 3, height: 0.8)) }
        let id = try #require(editor.selectedID)
        let node = try #require(editor.document.node(id))
        #expect(node.layerID == editor.document.layers.first?.id)
        #expect(node.name == DeckText.defaultName)
        #expect(node.transform.translation == SIMD3(0, 8, 0))
        #expect(editor.deck(of: id) == DeckParameters(width: 6, depth: 3, height: 0.8))
        // A second deck is placed beside the first.
        grouped(undo) { editor.addDeck(DeckParameters()) }
        #expect(editor.document.node(editor.selectedID!)!.transform.translation == SIMD3(2, 8, 0))
        undo.undo()
        undo.undo()
        #expect(editor.document.node(id) == nil)
    }

    @Test func inspectorEditsAreOneUndoStepEachAndSkipNoChanges() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addDeck(DeckParameters()) }
        let id = try #require(editor.selectedID)
        let original = try #require(editor.deck(of: id))
        grouped(undo) { editor.editDeck(id) { $0.width = 8 } }
        grouped(undo) { editor.editDeck(id) { $0.heightMode = .rake; $0.rakeAngle = 4 } }
        grouped(undo) { editor.editDeck(id) { $0.railEdges = [.back]; $0.stairs = [.init(edge: .front, offset: 1, width: 1.2)] } }
        #expect(editor.deck(of: id)?.width == 8 && editor.deck(of: id)?.isRaked == true)
        let revision = editor.store.revision
        editor.editDeck(id) { $0.width = 8 }   // unchanged: registers nothing
        #expect(editor.store.revision == revision)
        undo.undo(); undo.undo()
        #expect(editor.deck(of: id)?.isRaked == false && editor.deck(of: id)?.width == 8)
        undo.undo()
        #expect(editor.deck(of: id) == original)
        #expect(undo.redoActionName == CommandNames.localized("Edit Deck"))
    }

    @Test func olderDecksConvertToParametricDecks() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers = [layer]
        let old = StageNode(name: "Riser", kind: .parametric(ParametricObject(typeID: .deck, catalogProductID: "prolyte-stagedex-2-1-m-h40-cm")),
                            layerID: layer.id)
        try doc.add(old)
        let (editor, undo) = makeEditor(doc)
        #expect(editor.canConvertToParametricDeck(old.id))
        #expect(editor.deck(of: old.id) == nil)
        grouped(undo) { editor.convertToParametricDeck(old.id) }
        let deck = try #require(editor.deck(of: old.id))
        #expect(deck.width == 2 && deck.depth == 1 && deck.height == 0.4 && deck.system == "Prolyte")
        #expect(!editor.canConvertToParametricDeck(old.id))
        undo.undo()
        #expect(editor.document.node(old.id) == old)
    }

    @Test func overviewTotalsCountTheDecksWeightLikeTheEquipmentList() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addDeck(DeckParameters(width: 4, depth: 2, height: 0.6, system: "Litedeck")) }
        let doc = editor.document
        let totals = StageTotals(document: doc)
        let list = EquipmentList(document: doc)
        let platform = try #require(ProductCatalog.bundled.product(id: "litedeck-2-1-m-h60-cm"))
        #expect(abs(totals.groundWeight - 4 * platform.weight) < 1e-9)
        #expect(totals.groundWeight == list.totals.groundWeight)
        #expect(totals.itemsWithoutData == 0)
        #expect(totals.countByCategory[.staging] == 1)
    }

    @Test func textHelpers() {
        #expect(DeckText.parseAngle("4,5 °") == 4.5)
        #expect(DeckText.parseAngle("abc") == nil)
        #expect(DeckText.formatAngle(3) == "3°")
        let s = DeckParameters(width: 4, depth: 2, height: 0.6, system: "Litedeck").summary()
        #expect(DeckText.pieceLine(s.pieces[0]).contains("2 × 1 m"))
        #expect(DeckText.weight(s) != nil)
        #expect(DeckText.loadNote(s).contains("750"))
        let raked = DeckParameters(heightMode: .rake, rakeAngle: 5).summary()
        #expect(DeckText.loadNote(raked) != DeckText.loadNote(DeckParameters().summary()))
        #expect(DeckText.system(nil) != "" && DeckText.system("Bütec") != "")
    }
}
