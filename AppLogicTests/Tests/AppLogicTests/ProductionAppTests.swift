import Foundation
import Testing
import VisionStageCore
@testable import AppLogic

// Card P1-02: the Rigging & Power panel's UI-free logic (controller, edits through the undo
// bridge) and its catalog entries.

@MainActor
private func rigEditor() throws -> (StageEditor, UndoManager, spans: [NodeID], hoists: [NodeID]) {
    let catalog = ProductCatalog.bundled
    var doc = StageDocument()
    doc.layers = [DesignLayer(name: "Rigging")]
    let layer = doc.layers[0].id
    func place(_ id: String, _ name: String, _ p: SIMD3<Double>, under parent: NodeID? = nil) throws -> NodeID {
        try doc.add(StageNode(name: name, kind: catalog.product(id: id)!.makeNodeKind(),
                              transform: StageTransform(translation: p), layerID: layer), under: parent)
    }
    let a = try place("prolyte-h30v-3-m", "Truss A", SIMD3(-1.5, 0, 8))
    let b = try place("prolyte-h30v-3-m", "Truss B", SIMD3(1.5, 0, 8))
    let h1 = try place("chainmaster-d8-500-kg", "Hoist 1", SIMD3(-1.5, 0, 0.3), under: a)
    let h2 = try place("chainmaster-d8-500-kg", "Hoist 2", SIMD3(1.5, 0, 0.3), under: b)
    _ = try place("robe-megapointe", "Spot", SIMD3(0, 0, -0.3), under: a)
    let (editor, undo) = makeEditor(doc)
    return (editor, undo, [a, b], [h1, h2])
}

@Suite("Rigging & Power (P1-02)")
@MainActor
struct ProductionAppTests {
    @Test func controllerComputesOnlyWhileActiveAndFeedsTheOverlay() async throws {
        let (editor, _, _, hoists) = try rigEditor()
        let controller = ProductionController.for(editor)
        #expect(ProductionController.for(editor) === controller)
        #expect(controller.rigging == nil && !controller.isActive)
        var received: [[RiggingMarker]] = []
        let owner = NSObject()
        controller.addOverlayListener(owner) { received.append($0) }
        controller.showsOverlay = true
        await controller.refreshNow()
        let rigging = try #require(controller.rigging)
        #expect(rigging.points.count == 2)
        #expect(controller.power != nil)
        #expect(received.last?.map(\.id).sorted() == hoists.sorted())
        #expect(received.last?.allSatisfy { $0.severity == .green } == true)
        controller.showsOverlay = false
        #expect(received.last == [])
        controller.removeOverlayListener(owner)
    }

    @Test func riggingEditsAreSingleUndoSteps() async throws {
        let (editor, undo, spans, hoists) = try rigEditor()
        #expect(grouped(undo) { editor.setWorkingLoadLimit(30, of: hoists[0]) })
        var r = RiggingAnalysis(document: editor.document)
        #expect(r.point(hoists[0])?.workingLoadLimit == 30)
        #expect(r.point(hoists[0])?.status == .overloaded)
        #expect(grouped(undo) { editor.setCableAllowance(2, of: spans[0]) })
        r = RiggingAnalysis(document: editor.document)
        #expect(abs(r.runs[0].trussWeight - 39) < 1e-9)
        undo.undo()
        undo.undo()
        r = RiggingAnalysis(document: editor.document)
        #expect(r.point(hoists[0])?.workingLoadLimit == 500)
        #expect(abs(r.runs[0].trussWeight - 33) < 1e-9)
        // Same value: no new undo step.
        #expect(editor.setWorkingLoadLimit(nil, of: hoists[0]))
        #expect(!undo.canUndo)
    }

    @Test func powerEditsAutoAssignAndUndo() throws {
        let (editor, undo, _, hoists) = try rigEditor()
        #expect(grouped(undo) { editor.autoAssignCircuits(reassignAll: false) })
        var p = PowerAnalysis(document: editor.document)
        #expect(p.unassignedWatts == 0)
        #expect(p.circuits.count == 3)
        #expect(Set(p.circuits.map(\.circuit.phase)) == [.l1, .l2, .l3])
        // Override and circuit edits.
        let circuit = p.circuits[0].circuit
        var renamed = circuit
        renamed.name = "Dimmer Feed"
        renamed.breakerAmps = 32
        #expect(grouped(undo) { editor.updateCircuit(renamed) })
        #expect(editor.powerSetup.circuit(circuit.id)?.breakerAmps == 32)
        #expect(grouped(undo) { editor.setPowerOverride(0, of: hoists[0]) })
        p = PowerAnalysis(document: editor.document)
        #expect(p.devices.count == 2)
        #expect(grouped(undo) { editor.removeCircuit(circuit.id) })
        #expect(editor.powerSetup.circuits.count == 2)
        // Back to the start in four undo steps.
        for _ in 0..<4 { undo.undo() }
        #expect(PowerSetup(document: editor.document).circuits.isEmpty)
        #expect(PowerAnalysis(document: editor.document).unassignedWatts > 0)
        #expect(!undo.canUndo)
    }

    @Test func addCircuitUsesTheLeastLoadedPhase() throws {
        let (editor, undo, _, _) = try rigEditor()
        let id = try #require(grouped(undo) { editor.addCircuit() })
        #expect(editor.powerSetup.circuit(id)?.phase == .l1)
        #expect(editor.powerSetup.circuit(id)?.breakerAmps == 16)
        var setup = editor.powerSetup
        setup.system = .singlePhase120
        #expect(grouped(undo) { editor.setPowerSetup(setup) })
        let second = try #require(grouped(undo) { editor.addCircuit() })
        #expect(editor.powerSetup.circuit(second)?.breakerAmps == 20)
    }

    @Test func frenchStringsExistForThePanel() throws {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: Paths.root.appendingPathComponent("VisionStage/Localizable.xcstrings"))) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        for key in ["Rigging & Power", "Rigging & Power…", ProductionEstimate.rigging, ProductionEstimate.power,
                    "Show Loads in 3D", "Auto-Assign", "No rating data"] {
            let entry = try #require(strings[key] as? [String: Any], "missing key \(key)")
            let fr = ((entry["localizations"] as? [String: Any])?["fr"] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect(fr?["value"] as? String != nil, "no French for \(key)")
        }
        // The French disclaimer in the catalog is the Core one.
        let entry = strings[ProductionEstimate.rigging] as! [String: Any]
        let fr = ((entry["localizations"] as! [String: Any])["fr"] as! [String: Any])["stringUnit"] as! [String: Any]
        #expect(fr["value"] as? String == ProductionEstimate.riggingFrench)
    }
}
