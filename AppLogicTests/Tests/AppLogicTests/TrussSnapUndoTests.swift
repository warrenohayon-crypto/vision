import Foundation
import simd
import Testing
import VisionStageCore
@testable import AppLogic

/// D5-01: fixture drags through `NodeDrag` and the editor, as `SpaceRig` sends them (samples under
/// the drag's key, the settle command under the same key, then the end).
@Suite("Truss snap through the editor")
@MainActor
struct TrussSnapUndoTests {
    let headset = TrussSnapSettings.headset(displayScale: 1.0 / 20)

    /// A 3 m F34 span at 6 m and a moving head on the floor, on one layer.
    func rig() throws -> (doc: StageDocument, truss: NodeID, fixture: NodeID) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Rigging")
        doc.layers = [layer]
        let trussID = try doc.add(StageNode(name: "Truss", kind: .parametric(ParametricObject(typeID: .truss, parameters: [
            "length": .length(3), "profile": .string("F34"),
        ])), transform: StageTransform(translation: SIMD3(0, 0, 6)), layerID: layer.id))
        let product = try #require(ProductCatalog.bundled.products.first { $0.shape == .movingHead })
        let fixtureID = try doc.add(StageNode(name: "Spot", kind: .fixture(FixtureData(catalogProductID: product.id)),
                                              transform: StageTransform(translation: SIMD3(1, -2, 0)), layerID: layer.id))
        return (doc, trussID, fixtureID)
    }

    /// One drag as SpaceRig runs it. `pinches` are model-space pinch points; the drag starts at the
    /// fixture's origin unless `start` is given.
    @discardableResult
    func drag(_ editor: StageEditor, _ undoManager: UndoManager, _ id: NodeID, start: SIMD3<Double>? = nil,
              through pinches: [SIMD3<Double>], rayOrigin: SIMD3<Double>? = nil, settings: TrussSnapSettings) throws -> NodeDrag {
        let doc = editor.store.document
        let origin = try #require(doc.worldTransform(of: id)).translation
        var d = try #require(NodeDrag(document: doc, id: id, startPinch: start ?? origin, hold: settings))
        for p in pinches {
            let target = d.sample(pinch: p, rayOrigin: rayOrigin, settings: settings)
            if target != d.last, editor.update(SetTransformsCommand.setTransform(target, of: id), interaction: d.key) { d.last = target }
        }
        if let settle = d.settleCommand(in: editor.store.document, actionName: "Move") {
            #expect(editor.update(settle, interaction: d.key))
        }
        grouped(undoManager) { editor.endInteraction(d.key) }
        return d
    }

    @Test func snapDragIsOneUndoManagerStep() throws {
        let (doc, trussID, fixtureID) = try rig()
        let (editor, undoManager) = makeEditor(doc)
        let d = try drag(editor, undoManager, fixtureID,
                         through: [SIMD3(1, -1, 3), SIMD3(0.7, -0.3, 5.8), SIMD3(0.55, 0.1, 5.95)], settings: headset)
        let snap = try #require(d.snap)
        let snapped = editor.store.document
        #expect(snapped.node(fixtureID)?.parent == .node(trussID))
        #expect(snapped.node(fixtureID)?.transform == snap.localTransform)
        #expect(editor.document == snapped)
        #expect(undoManager.canUndo && editor.store.undoCount == 1)
        editor.undo()
        #expect(editor.store.document == doc)
        #expect(!undoManager.canUndo && undoManager.canRedo)
        editor.redo()
        #expect(editor.store.document == snapped)
    }

    @Test func fixtureOnItsTrussStartsHeldAndUnsnapsWhenDraggedAway() throws {
        let (doc, trussID, fixtureID) = try rig()
        let (editor, undoManager) = makeEditor(doc)
        try drag(editor, undoManager, fixtureID, through: [SIMD3(0.55, 0.1, 5.95)], settings: headset)
        #expect(editor.store.document.node(fixtureID)?.parent == .node(trussID))
        // Grabbed by its body (40 cm below the chord) and moved straight out of reach: the first
        // sample is outside the capture radius, but the drag started held by the truss.
        let origin = try #require(editor.store.document.worldTransform(of: fixtureID)).translation
        let grab = origin - SIMD3(0, 0, 0.4)
        let d = try drag(editor, undoManager, fixtureID, start: grab, through: [grab + SIMD3(3, 3, 0)], settings: headset)
        #expect(d.snap == nil && d.wasSnapped)
        let after = editor.store.document
        #expect(after.node(fixtureID)?.parent == .scene)
        #expect(after.worldTransform(of: fixtureID)!.isApproximatelyEqual(
            to: StageTransform(translation: origin + SIMD3(3, 3, 0)), tolerance: 1e-6))
        #expect(editor.store.undoCount == 2)
    }

    @Test func fixtureFarBelowItsTrussStaysItsChildWhenMovedFreely() throws {
        var (doc, trussID, fixtureID) = try rig()
        try doc.moveNode(fixtureID, to: .node(trussID))
        try doc.updateNode(fixtureID) { $0.transform = StageTransform(translation: SIMD3(0, 0, -3)) }
        let (editor, undoManager) = makeEditor(doc)
        let d = try drag(editor, undoManager, fixtureID, through: [SIMD3(0.4, 0.4, 3)], settings: headset)
        #expect(!d.wasSnapped)
        #expect(editor.store.document.node(fixtureID)?.parent == .node(trussID))
    }

    @Test func cursorRayFindsTheTrussAtFullSize() throws {
        let (doc, trussID, fixtureID) = try rig()
        let (editor, undoManager) = makeEditor(doc)
        // A Mac camera 15 m in front, looking down past the truss: the cursor's plane point (at
        // the fixture's height, the floor) is far beyond the truss, but the ray to it passes the chord.
        let camera = SIMD3<Double>(0, -15, 12)
        let chord = SIMD3<Double>(0.3, 0.12, 6)
        let onPlane = camera + (0 - camera.z) / (chord.z - camera.z) * (chord - camera)
        // The pinch starts at the fixture's origin, so the probe ray goes through the plane point.
        let d = try drag(editor, undoManager, fixtureID, through: [onPlane], rayOrigin: camera,
                         settings: .viewport(radiansPerPoint: 0.0015))
        #expect(d.snap?.trussID == trussID)
        #expect(editor.store.document.node(fixtureID)?.parent == .node(trussID))
    }

    // MARK: Hoists (DEMO-02)

    /// The rig plus a 1 t chain hoist on the floor.
    func hoistRig() throws -> (doc: StageDocument, truss: NodeID, hoist: NodeID) {
        var (doc, trussID, _) = try rig()
        let product = try #require(ProductCatalog.bundled.product(id: "columbus-mckinnon-lodestar-1-t"))
        let hoistID = try doc.add(product.makePlacedNode(name: "Hoist", position: SIMD3(-1, -3, 0), layerID: doc.layers[0].id))
        return (doc, trussID, hoistID)
    }

    @Test func hoistSnapsOnTopOfTheTrussInOneUndoStep() throws {
        let (doc, trussID, hoistID) = try hoistRig()
        let (editor, undoManager) = makeEditor(doc)
        let d = try drag(editor, undoManager, hoistID, through: [SIMD3(-1, -1, 4), SIMD3(-0.9, 0.05, 6.3)], settings: headset)
        let snap = try #require(d.snap)
        #expect(snap.trussID == trussID && snap.mounting == .pick)
        let after = editor.store.document
        #expect(after.node(hoistID)?.parent == .node(trussID))
        // Hook on top of the 29 cm truss, centred across it, on the 25 cm grid.
        let world = try #require(after.worldTransform(of: hoistID))
        #expect(simd_distance(world.translation, SIMD3(-1, 0, 6.29)) < 1e-9)
        #expect(editor.store.undoCount == 1 && undoManager.canUndo)
        editor.undo()
        #expect(editor.store.document == doc)
        editor.redo()
        #expect(editor.store.document == after)
        // The rigging panel sees the hoist as the span's point.
        let rigging = RiggingAnalysis(document: after)
        #expect(rigging.point(hoistID)?.runIndex == 0)
    }

    @Test func cursorRayFindsTheTrussForAHoist() throws {
        let (doc, trussID, hoistID) = try hoistRig()
        let (editor, undoManager) = makeEditor(doc)
        let camera = SIMD3<Double>(0, -15, 12)
        let top = SIMD3<Double>(0.5, 0, 6.3)
        let onPlane = camera + (0 - camera.z) / (top.z - camera.z) * (top - camera)
        // The pinch starts at the hoist's origin, so the probe ray goes through the plane point.
        let d = try drag(editor, undoManager, hoistID, through: [onPlane], rayOrigin: camera,
                         settings: .viewport(radiansPerPoint: 0.0015))
        #expect(d.snap?.trussID == trussID)
        #expect(editor.store.document.node(hoistID)?.parent == .node(trussID))
    }
}
