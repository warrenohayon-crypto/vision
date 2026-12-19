import Foundation
import RealityKit
import Testing
import VisionStageCore
@testable import VisionStageRender

/// P3-02: presentation visibility and beam strength over the document, without editing it.
@MainActor
@Suite("Visibility overlay")
struct VisibilityOverlayTests {
    let store: DocumentStore
    let renderer: DocumentRenderer
    let spot: NodeID

    init() throws {
        let doc = try SampleDocuments.demoRig()
        store = DocumentStore(document: doc)
        renderer = DocumentRenderer()
        renderer.attach(to: store)
        spot = doc.fixtures()[0].node.id
    }

    @Test func overridesHideAndShowWithoutTouchingTheDocument() throws {
        let doc = store.document
        let revision = store.revision
        let entity = try #require(renderer.entity(for: spot))
        #expect(entity.isEnabled)
        #expect(!renderer.drawnBeams(of: spot).isEmpty)

        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [spot: false]))
        #expect(!entity.isEnabled)
        #expect(renderer.drawnBeams(of: spot).isEmpty)        // its beams go too

        // A layer override hides everything on it; a node override inside it wins nothing back
        // (the layer is hidden), as in the document.
        let layer = try #require(doc.node(spot)?.layerID)
        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [spot: true], layers: [layer: false]))
        #expect(!entity.isEnabled)

        renderer.setVisibilityOverrides(.none)
        #expect(entity.isEnabled)
        #expect(!renderer.drawnBeams(of: spot).isEmpty)
        #expect(store.document == doc)
        #expect(store.revision == revision)
    }

    @Test func overridesSurviveEdits() throws {
        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [spot: false]))
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [1, 2, 6]), of: spot, actionName: "Move"))
        #expect(renderer.entity(for: spot)?.isEnabled == false)
        // A node the document hides can be shown.
        try store.apply(EditNodeCommand(spot, actionName: "Hide") { $0.isVisible = false })
        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [spot: true]))
        #expect(renderer.entity(for: spot)?.isEnabled == true)
    }

    @Test func beamIntensityIsClampedAndKeepsTheBeams() {
        let count = renderer.beamCount
        renderer.setBeamIntensity(2)
        #expect(renderer.beamIntensity == 2)
        renderer.setBeamIntensity(99)
        #expect(renderer.beamIntensity == 4)
        renderer.setBeamIntensity(1)
        #expect(renderer.beamCount == count)
    }
}
