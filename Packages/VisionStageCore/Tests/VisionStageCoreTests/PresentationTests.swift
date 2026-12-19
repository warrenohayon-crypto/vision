import Foundation
import Testing
@testable import VisionStageCore

/// P3-02: presentation views and options in the document.
@Suite("Presentation views and options")
struct PresentationTests {
    /// A document with two layers, a class, and an LED wall and a projection screen on them.
    private func makeDoc() throws -> (doc: StageDocument, led: NodeID, screen: NodeID, video: LayerID, truss: LayerID, cls: ClassID) {
        var doc = StageDocument()
        let video = DesignLayer(name: "Video"), truss = DesignLayer(name: "Truss", isVisible: false)
        doc.layers = [video, truss]
        let cls = StageClass(name: "Lighting")
        doc.classes.upsert(cls)
        let led = try doc.add(StageNode(name: "LED wall", kind: .group, layerID: video.id))
        let screen = try doc.add(StageNode(name: "Screen", kind: .group, layerID: video.id, isVisible: false))
        return (doc, led, screen, video.id, truss.id, cls.id)
    }

    private func view(_ name: String) -> PresentationViewpoint {
        PresentationViewpoint(name: name, eye: [0, -20, 1.6], target: [0, 0, 2], scale: .fullSize)
    }

    // MARK: Storage

    @Test func emptySetupIsNotEncoded() throws {
        let (doc, _, _, _, _, _) = try makeDoc()
        #expect(doc.presentation == nil)
        #expect(!(try jsonString(doc)).contains("presentation"))
        // Setting an empty setup leaves nil (byte-identical saves).
        var edited = doc
        _ = try SetDocumentTablesCommand.setPresentation(PresentationSetup()).apply(to: &edited)
        #expect(edited == doc)
    }

    @Test func setupRoundTripsAndEncodesDeterministically() throws {
        var (doc, led, screen, video, truss, cls) = try makeDoc()
        var a = PresentationOption(name: "LED", group: "Video")
        a.overrides = VisibilityOverrides(nodes: [led: true, screen: false], layers: [video: true], classes: [cls: true])
        let b = PresentationOption(name: "Projection", group: "Video",
                                   overrides: VisibilityOverrides(nodes: [led: false, screen: true]))
        let v = PresentationViewpoint(name: "FOH", eye: [0, -25, 1.7], target: [0, 0, 3], scale: .fullSize,
                                      visibility: VisibilityOverrides(layers: [truss: true]), optionIDs: [b.id])
        doc.presentation = PresentationSetup(viewpoints: [v, view("Stage left")], options: [a, b])
        let back = try jsonRoundTrip(doc)
        #expect(back == doc)
        #expect(try jsonString(doc) == jsonString(back))
        // Overrides are arrays sorted by ID, whatever the dictionary order.
        let json = try jsonString(a.overrides)
        let sortedNodes = [led, screen].sorted().map(\.uuidString)
        let first = try #require(json.range(of: sortedNodes[0])), second = try #require(json.range(of: sortedNodes[1]))
        #expect(first.lowerBound < second.lowerBound)
    }

    @Test func reorderingSurvivesSaving() throws {
        var (doc, _, _, _, _, _) = try makeDoc()
        let one = view("One"), two = view("Two"), three = view("Three")
        for v in [one, two, three] { _ = try SetDocumentTablesCommand.addViewpoint(v, in: doc).apply(to: &doc) }
        _ = try SetDocumentTablesCommand.moveViewpoint(three.id, to: 0, in: doc).apply(to: &doc)
        let package = VStagePackage(document: doc)
        let read = try VStageReader().read(try VStageWriter(appVersion: "test").fileContents(of: package))
        #expect(read.document.presentationSetup.viewpoints.map(\.name) == ["Three", "One", "Two"])
        #expect(read.problems == [])
    }

    @Test func viewpointNeedsADirection() {
        let v = PresentationViewpoint(name: "x", eye: [1, 2, 3], target: [1, 2, 3])
        #expect(v.target != v.eye)
        #expect(v.horizontalDirection == SIMD2(0, 1))
        // Node entries are not part of a view's visibility.
        let w = PresentationViewpoint(name: "y", eye: .zero, target: [0, 1, 0],
                                      visibility: VisibilityOverrides(nodes: [NodeID(): false], layers: [LayerID(): true]))
        #expect(w.visibility.nodes.isEmpty)
        #expect(w.visibility.layers.count == 1)
    }

    // MARK: Commands

    @Test func viewCommandsUndoAndRedo() throws {
        var (doc, _, _, _, _, _) = try makeDoc()
        let one = view("One"), two = view("Two")
        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.addViewpoint(one, in: doc), on: doc).after
        let added = try checkApplyUndoRedo(SetDocumentTablesCommand.addViewpoint(two, at: 0, in: doc), on: doc)
        #expect(added.change.tables == .presentation)
        doc = added.after
        #expect(doc.presentationSetup.viewpoints.map(\.name) == ["Two", "One"])

        let renamed = try checkApplyUndoRedo(SetDocumentTablesCommand.editViewpoint(one.id, in: doc) { $0.name = "FOH"; $0.id = ViewpointID() }, on: doc).after
        #expect(renamed.presentationSetup.viewpoint(one.id)?.name == "FOH")

        let moved = try checkApplyUndoRedo(SetDocumentTablesCommand.moveViewpoint(two.id, to: 5, in: doc), on: doc).after
        #expect(moved.presentationSetup.viewpoints.map(\.id) == [one.id, two.id])

        let removed = try checkApplyUndoRedo(SetDocumentTablesCommand.removeViewpoint(two.id, in: doc), on: doc).after
        #expect(removed.presentationSetup.viewpoints.map(\.id) == [one.id])
        // Removing the last one stores nil again.
        let empty = try checkApplyUndoRedo(SetDocumentTablesCommand.removeViewpoint(one.id, in: removed), on: removed).after
        #expect(empty.presentation == nil)

        #expect(throws: PresentationError.unknownViewpoint(two.id)) { try SetDocumentTablesCommand.removeViewpoint(two.id, in: removed) }
        #expect(throws: PresentationError.duplicateViewpoint(one.id)) { try SetDocumentTablesCommand.addViewpoint(one, in: doc) }
    }

    @MainActor @Test func deletingAnOptionAViewUsesDropsTheReferenceAndUndoRestoresIt() throws {
        var (doc, _, _, _, _, _) = try makeDoc()
        let a = PresentationOption(name: "A", group: "Truss"), b = PresentationOption(name: "B", group: "Truss")
        let c = PresentationOption(name: "C", group: "Video")
        for o in [a, b, c] { doc = try checkApplyUndoRedo(SetDocumentTablesCommand.addOption(o, in: doc), on: doc).after }
        var v1 = view("Uses B"); v1.optionIDs = [b.id]
        var v2 = view("Uses B and C"); v2.optionIDs = [b.id, c.id]
        for v in [v1, v2] { _ = try SetDocumentTablesCommand.addViewpoint(v, in: doc).apply(to: &doc) }

        let before = doc
        let result = try checkApplyUndoRedo(SetDocumentTablesCommand.removeOption(b.id, in: doc), on: doc)
        let setup = result.after.presentationSetup
        #expect(setup.options.map(\.id) == [a.id, c.id])
        #expect(setup.viewpoint(v1.id)?.optionIDs == nil)
        #expect(setup.viewpoint(v2.id)?.optionIDs == [c.id])

        // The undo through a store gives the reference back.
        let store = DocumentStore(document: before)
        try store.apply(SetDocumentTablesCommand.removeOption(b.id, in: before))
        try store.undo()
        #expect(store.document == before)
        #expect(store.document.presentationSetup.viewpoint(v1.id)?.optionIDs == [b.id])

        let moved = try checkApplyUndoRedo(SetDocumentTablesCommand.moveOption(c.id, to: 0, in: doc), on: doc).after
        #expect(moved.presentationSetup.options.map(\.id) == [c.id, a.id, b.id])
        let edited = try checkApplyUndoRedo(SetDocumentTablesCommand.editOption(a.id, in: doc) { $0.group = "Video" }, on: doc).after
        #expect(edited.presentationSetup.optionGroups == ["Video", "Truss"])
    }

    // MARK: Selection and overrides

    @Test func optionsInAGroupAreAlternatives() {
        let a = PresentationOption(name: "A", group: "Truss"), b = PresentationOption(name: "B", group: "Truss")
        let c = PresentationOption(name: "C", group: "Video")
        let setup = PresentationSetup(options: [a, b, c])
        var active = setup.toggling(a.id, in: [])
        #expect(active == [a.id])
        active = setup.toggling(c.id, in: active)
        #expect(active == [a.id, c.id])
        active = setup.toggling(b.id, in: active)    // B replaces A, C stays
        #expect(active == [b.id, c.id])
        active = setup.toggling(b.id, in: active)    // off again
        #expect(active == [c.id])
        #expect(setup.toggling(PresentationOptionID(), in: [c.id, PresentationOptionID()]) == [c.id])
        #expect(setup.normalizedSelection([c.id, a.id, b.id]) == [b.id, c.id])

        var v = PresentationViewpoint(name: "v", eye: .zero, target: [0, 1, 0], optionIDs: [a.id])
        #expect(setup.selection(arrivingAt: v, from: [b.id, c.id]) == [a.id, c.id])
        v.optionIDs = nil
        #expect(setup.selection(arrivingAt: v, from: [b.id, c.id]) == [b.id, c.id])
        #expect(setup.selection(arrivingAt: nil, from: [b.id]) == [b.id])
    }

    @Test func overridesStackDocumentThenViewThenOptions() throws {
        let (doc, led, screen, video, truss, cls) = try makeDoc()
        let ledNode = try #require(doc.node(led)), screenNode = try #require(doc.node(screen))
        // Document: LED shown, screen hidden.
        #expect(VisibilityOverrides.none.isLocallyVisible(ledNode, in: doc))
        #expect(!VisibilityOverrides.none.isLocallyVisible(screenNode, in: doc))

        let projection = PresentationOption(name: "Projection", overrides: VisibilityOverrides(nodes: [led: false, screen: true]))
        let hideVideo = PresentationOption(name: "No video", group: "Other", overrides: VisibilityOverrides(layers: [video: false]))
        let v = PresentationViewpoint(name: "v", eye: .zero, target: [0, 1, 0],
                                      visibility: VisibilityOverrides(layers: [video: true, truss: true], classes: [cls: false]))
        let setup = PresentationSetup(viewpoints: [v], options: [projection, hideVideo])

        let viewOnly = setup.overrides(viewpoint: v, activeOptions: [])
        #expect(viewOnly.layers[truss] == true)
        #expect(viewOnly.isLocallyVisible(ledNode, in: doc))

        let withProjection = setup.overrides(viewpoint: v, activeOptions: [projection.id, PresentationOptionID()])
        #expect(!withProjection.isLocallyVisible(ledNode, in: doc))
        #expect(withProjection.isLocallyVisible(screenNode, in: doc))

        // A later option wins over the view (layer hidden again).
        let both = setup.overrides(viewpoint: v, activeOptions: [projection.id, hideVideo.id])
        #expect(!both.isLocallyVisible(screenNode, in: doc))

        // A class override applies to nodes in that class.
        var classed = doc
        try classed.updateNode(led) { $0.classID = cls }
        let ledInClass = try #require(classed.node(led))
        #expect(!viewOnly.isLocallyVisible(ledInClass, in: classed))

        // Dangling entries are ignored and can be pruned.
        let dangling = VisibilityOverrides(nodes: [NodeID(): false, led: true], layers: [LayerID(): false], classes: [ClassID(): true])
        #expect(dangling.isLocallyVisible(ledNode, in: doc))
        #expect(dangling.pruned(to: doc) == VisibilityOverrides(nodes: [led: true]))
    }

    @Test func sceneVisibilityFollowsAncestors() throws {
        var (doc, led, _, _, _, _) = try makeDoc()
        let child = try doc.add(StageNode(name: "Tile", kind: .group), under: led)
        #expect(doc.isVisibleInScene(child, overrides: .none))
        #expect(!doc.isVisibleInScene(child, overrides: VisibilityOverrides(nodes: [led: false])))
        #expect(!doc.isVisibleInScene(NodeID(), overrides: .none))
    }

    @Test func layersAndClassesCaptureTheDocument() throws {
        let (doc, _, _, video, truss, cls) = try makeDoc()
        let captured = VisibilityOverrides.layersAndClasses(of: doc)
        #expect(captured.layers == [video: true, truss: false])
        #expect(captured.classes[cls] == true)
        #expect(captured.classes[StageClass.noneID] == true)
        #expect(captured.nodes.isEmpty)
    }
}
