import Foundation
import Testing
import VisionStageCore
@testable import AppLogic

/// D5-01: a fixture drag that snaps to a truss goes through the editor as the 3D view sends it
/// (samples under the drag's key, the settle command under the same key, then the end) and is
/// one step on the window's undo manager, reparenting included.
@Suite("Truss snap through the editor")
@MainActor
struct TrussSnapUndoTests {
    @Test func snapDragIsOneUndoManagerStep() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Rigging")
        doc.layers = [layer]
        let trussID = try doc.add(StageNode(name: "Truss", kind: .parametric(ParametricObject(typeID: .truss, parameters: [
            "length": .length(3), "profile": .string("F34"),
        ])), transform: StageTransform(translation: SIMD3(0, 0, 6)), layerID: layer.id))
        let product = try #require(ProductCatalog.bundled.products.first { $0.shape == .movingHead })
        let fixtureID = try doc.add(StageNode(name: "Spot", kind: .fixture(FixtureData(catalogProductID: product.id)),
                                              transform: StageTransform(translation: SIMD3(1, -2, 0)), layerID: layer.id))
        let (editor, undoManager) = makeEditor(doc)
        let original = editor.store.document

        let frame = try #require(original.parentFrame(of: fixtureID))
        let start = frame * original.node(fixtureID)!.transform
        let index = TrussSnapIndex(document: original, catalog: .bundled, excluding: Set(original.subtreeIDs(of: fixtureID)))
        let mounting = TrussMounting.of(original.node(fixtureID)!, world: start, catalog: .bundled)
        let key = UUID()
        var snap: TrussSnapResult?
        for p in [SIMD3<Double>(1, -1, 3), SIMD3(0.7, -0.3, 5.8), SIMD3(0.55, 0.1, 5.95)] {
            snap = TrussSnapper.snap(.point(p), in: index, mounting: mounting, fixtureWorld: start,
                                     settings: .headset(displayScale: 1.0 / 20), current: snap)
            let world = snap?.worldTransform ?? StageTransform(translation: p)
            #expect(editor.update(SetTransformsCommand.setTransform(frame.inverse * world, of: fixtureID), interaction: key))
        }
        let settled = try #require(snap)
        let settle = try #require(TrussSnapper.settleCommand(for: fixtureID, snap: settled, in: editor.store.document))
        #expect(editor.update(settle, interaction: key))
        grouped(undoManager) { editor.endInteraction(key) }

        let snapped = editor.store.document
        #expect(snapped.node(fixtureID)?.parent == .node(trussID))
        #expect(editor.document == snapped)
        #expect(undoManager.canUndo && editor.store.undoCount == 1)
        editor.undo()
        #expect(editor.store.document == original)
        #expect(!undoManager.canUndo && undoManager.canRedo)
        editor.redo()
        #expect(editor.store.document == snapped)
    }
}
