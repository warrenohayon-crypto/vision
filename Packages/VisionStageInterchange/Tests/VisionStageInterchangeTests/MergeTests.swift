import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("Merge, undo and re-import")
struct MergeTests {
    typealias F = SampleFragment

    /// Applies the command, checks undo restores the original exactly and redo the result exactly.
    @discardableResult
    private func applyUndoRedo(_ command: ImportMergeCommand, to original: StageDocument,
                               sourceLocation: SourceLocation = #_sourceLocation) throws -> (StageDocument, DocumentChange) {
        var doc = original
        let applied = try command.apply(to: &doc)
        let merged = doc
        #expect(merged.validate().isEmpty, "merged document has issues: \(merged.validate())", sourceLocation: sourceLocation)
        let redo = try applied.inverse.apply(to: &doc)
        #expect(doc == original, "undo did not restore the document", sourceLocation: sourceLocation)
        _ = try redo.inverse.apply(to: &doc)
        #expect(doc == merged, "redo did not reproduce the merge", sourceLocation: sourceLocation)
        return (merged, applied.change)
    }

    // MARK: First import

    @Test func importIntoAnEmptyDocumentKeepsEverything() throws {
        let fragment = try F.make()
        let (doc, change) = try applyUndoRedo(ImportMergeCommand(fragment: fragment, sourceName: "rig.mvr"), to: StageDocument())
        #expect(doc.nodeCount == fragment.nodeCount)
        #expect(doc.sceneRootIDs == fragment.sceneRootIDs)
        #expect(doc.layers.map(\.id) == [F.stageLayer, F.riggingLayer])
        #expect(doc.symbol(F.symbol)?.rootNodeIDs == [F.symbolContent])
        #expect(doc.meshes[F.mesh] != nil)
        #expect(doc.node(F.trussGroup)?.childIDs == [F.trussA, F.trussB])
        #expect(doc.node(F.fixture)?.kind.fixture?.focusPointID == F.focus)
        // World positions match the fragment's (same layers, same elevations).
        let fw = fragment.worldTransforms(), dw = doc.worldTransforms()
        for id in fragment.sceneNodeIDs() { #expect(fw[id] == dw[id]) }
        #expect(change.added == Set(fragment.sceneNodeIDs() + [F.symbolContent]))
        #expect(change.tables.isSuperset(of: [.layers, .classes, .meshes, .symbols, .sceneRoots]))
    }

    @Test func importIntoAnExistingDocumentAppendsAndKeepsTheRest() throws {
        let rig = try SampleDocuments.demoRig()
        let fragment = try F.make()
        let (doc, _) = try applyUndoRedo(ImportMergeCommand(fragment: fragment, sourceName: "rig.mvr"), to: rig)
        #expect(doc.nodeCount == rig.nodeCount + fragment.nodeCount)
        #expect(Array(doc.sceneRootIDs.prefix(rig.sceneRootIDs.count)) == rig.sceneRootIDs)
        for node in rig.nodes { #expect(doc.node(node.id) == node) }
    }

    @Test func isOneUndoStepInTheDocumentStore() async throws {
        try await MainActor.run {
            let rig = try SampleDocuments.demoRig()
            let store = DocumentStore(document: rig)
            try store.apply(ImportMergeCommand(fragment: try F.make(), sourceName: "rig.mvr"))
            #expect(store.document.nodeCount > rig.nodeCount)
            #expect(try store.undo() != nil)
            #expect(store.document == rig)
            #expect(try store.redo() != nil)
            #expect(store.document.node(F.deck) != nil)
            #expect(try store.undo() != nil)
            #expect(try store.undo() == nil)
        }
    }

    // MARK: Re-import

    @Test func reimportUpdatesInPlaceWithoutDuplicating() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "rig.mvr").apply(to: &doc)
        // The user locks the deck and hides the truss; then the file changes: the deck moves.
        try doc.updateNode(F.deck) { $0.isLocked = true }
        try doc.updateNode(F.trussA) { $0.isVisible = false }
        let before = doc

        let updated = try F.make(deckX: 4)
        let command = ImportMergeCommand(fragment: updated, sourceName: "rig.mvr")
        let plan = try command.plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty)
        #expect(plan.summary.updatedNodes == [F.deck])
        #expect(plan.summary.unchangedNodes.count == updated.nodeCount - 1)

        let (after, change) = try applyUndoRedo(command, to: before)
        #expect(after.nodeCount == before.nodeCount)
        #expect(after.node(F.deck)?.transform.translation == SIMD3(4, 0, 0))
        #expect(after.node(F.deck)?.isLocked == true)            // user state kept
        #expect(after.node(F.trussA)?.isVisible == false)
        #expect(change.added.isEmpty && change.removed.isEmpty)
        #expect(change.changed == [F.deck])
    }

    @Test func reimportingAnUnchangedFileIsANoOp() throws {
        for placement in [LayerPlacement.sourceLayers, .newLayer(name: "Imported")] {
            let options = ImportOptions(layerPlacement: placement, originAlignment: .centreOnFloor)
            var doc = try SampleDocuments.demoRig()
            _ = try ImportMergeCommand(fragment: try F.make(), options: options, sourceName: "rig.mvr").apply(to: &doc)
            let plan = try ImportMergeCommand(fragment: try F.make(), options: options, sourceName: "rig.mvr").plan(for: doc)
            #expect(plan.isNoOp, "\(placement): \(plan.summary)")
        }
    }

    @Test func reimportingALayerlessFragmentReusesItsLayer() throws {
        // OBJ/STL/glTF-style content has no layers: the first import puts it on a layer named
        // after the file; a re-import must not create another one or move the nodes.
        var fragment = StageDocument()
        let a = try fragment.add(StageNode(name: "A", kind: .group))
        let b = try fragment.add(StageNode(name: "B", kind: .group), under: a)
        for placement in [LayerPlacement.sourceLayers, .newLayer(name: "Venue")] {
            let options = ImportOptions(layerPlacement: placement)
            var doc = try SampleDocuments.demoRig()
            _ = try ImportMergeCommand(fragment: fragment, options: options, sourceName: "chair.obj").apply(to: &doc)
            let layerCount = doc.layers.count
            let layer = doc.node(a)?.layerID
            let again = ImportMergeCommand(fragment: fragment, options: options, sourceName: "chair.obj")
            #expect(try again.plan(for: doc).isNoOp, "\(placement)")
            // A changed file with one new node goes to the same layer, not a second one.
            var grown = fragment
            let c = try grown.add(StageNode(name: "C", kind: .group))
            _ = try ImportMergeCommand(fragment: grown, options: options, sourceName: "chair.obj").apply(to: &doc)
            #expect(doc.layers.count == layerCount, "\(placement)")
            #expect(doc.node(c)?.layerID == layer)
            #expect(doc.node(b)?.layerID == layer)
            #expect(doc.validate().isEmpty)
        }
    }

    @Test func anExistingNodeWithoutALayerGetsTheTargetLayer() throws {
        // A node that was symbol content (no layer) becomes a scene root in the new file.
        var doc = StageDocument()
        let symbol = SymbolDefinition(name: "S")
        try doc.addSymbol(symbol)
        let content = StageNode(name: "Part", kind: .group)
        try doc.insert(content, into: .symbol(symbol.id))
        var fragment = StageDocument()
        try fragment.addSymbol(SymbolDefinition(id: symbol.id, name: "S"))
        try fragment.add(StageNode(id: content.id, name: "Part", kind: .group))
        let layerID = LayerID()
        let command = ImportMergeCommand(fragment: fragment, options: ImportOptions(layerPlacement: .newLayer(name: "New")),
                                         sourceName: "x", newLayerID: layerID)
        let (after, _) = try applyUndoRedo(command, to: doc)
        #expect(after.node(content.id)?.parent == .scene)
        #expect(after.node(content.id)?.layerID == layerID)
        #expect(after.layer(layerID) != nil)
    }

    @Test func reimportWithoutPreservingUserStateTakesTheFilesFlags() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        try doc.updateNode(F.deck) { $0.isLocked = true }
        _ = try ImportMergeCommand(fragment: try F.make(), options: ImportOptions(preserveUserState: false), sourceName: "a").apply(to: &doc)
        #expect(doc.node(F.deck)?.isLocked == false)
    }

    @Test func reimportMovesNodesWhoseParentChanged() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        // In the new file, truss B is a scene root and the deck sits under truss A.
        var changed = try F.make()
        let trussB = try #require(changed.node(F.trussB))
        _ = try changed.removeNode(F.trussB)
        try changed.insert(trussB, into: .scene)
        _ = try changed.moveNode(F.deck, to: .node(F.trussA))

        let command = ImportMergeCommand(fragment: changed, sourceName: "a")
        #expect(Set(try command.plan(for: doc).summary.movedNodes) == [F.trussB, F.deck])
        let (after, _) = try applyUndoRedo(command, to: doc)
        #expect(after.nodeCount == doc.nodeCount)
        #expect(after.node(F.trussB)?.parent == .scene)
        #expect(after.node(F.deck)?.parent == .node(F.trussA))
        #expect(after.node(F.trussGroup)?.childIDs == [F.trussA])
    }

    @Test func reimportSwapsParentAndChild() throws {
        // Document: A ⊃ B. New file: B ⊃ A. Pre-order planning must not create a cycle.
        let a = NodeID(), b = NodeID(), layer = DesignLayer(name: "L")
        var v1 = StageDocument(); v1.layers = [layer]
        try v1.add(StageNode(id: a, name: "A", kind: .group, layerID: layer.id))
        try v1.add(StageNode(id: b, name: "B", kind: .group, layerID: layer.id), under: a)
        var v2 = StageDocument(); v2.layers = [layer]
        try v2.add(StageNode(id: b, name: "B", kind: .group, layerID: layer.id))
        try v2.add(StageNode(id: a, name: "A", kind: .group, layerID: layer.id), under: b)

        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: v1, sourceName: "x").apply(to: &doc)
        let (after, _) = try applyUndoRedo(ImportMergeCommand(fragment: v2, sourceName: "x"), to: doc)
        #expect(after.sceneRootIDs == [b])
        #expect(after.node(b)?.childIDs == [a])
    }

    @Test func nodesMissingFromTheNewFileAreKept() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        var smaller = try F.make()
        _ = try smaller.removeNode(F.focus)
        try smaller.updateNode(F.fixture) { node in
            if case .fixture(var f) = node.kind { f.focusPointID = nil; node.kind = .fixture(f) }
        }
        let (after, _) = try applyUndoRedo(ImportMergeCommand(fragment: smaller, sourceName: "a"), to: doc)
        #expect(after.node(F.focus) != nil)
        #expect(after.node(F.fixture)?.kind.fixture?.focusPointID == nil)
    }

    // MARK: Layers

    @Test func newLayerPlacementPutsNewNodesOnOneLayerAndKeepsHeights() throws {
        let rig = try SampleDocuments.demoRig()
        let fragment = try F.make()
        let layerID = LayerID()
        let command = ImportMergeCommand(fragment: fragment, options: ImportOptions(layerPlacement: .newLayer(name: "Imported venue")),
                                         sourceName: "venue.dxf", newLayerID: layerID)
        let (doc, _) = try applyUndoRedo(command, to: rig)
        #expect(doc.layers.count == rig.layers.count + 1)
        #expect(doc.layers.last == DesignLayer(id: layerID, name: "Imported venue"))
        for id in fragment.sceneNodeIDs() { #expect(doc.node(id)?.layerID == layerID) }
        // The rigging layer had elevation 6; the truss keeps its world height on the new layer.
        let fw = fragment.worldTransforms(), dw = doc.worldTransforms()
        for id in fragment.sceneNodeIDs() {
            #expect(try #require(dw[id]).isApproximatelyEqual(to: try #require(fw[id])), "\(fragment.node(id)!.name)")
        }
        // Symbol content stays without a layer.
        #expect(doc.node(F.symbolContent)?.layerID == nil)
    }

    @Test func existingLayerPlacementAndUpdatedNodesKeepTheirLayer() throws {
        var doc = try SampleDocuments.demoRig()
        let target = try #require(doc.layers.first)
        let options = ImportOptions(layerPlacement: .existingLayer(target.id))
        _ = try ImportMergeCommand(fragment: try F.make(), options: options, sourceName: "a").apply(to: &doc)
        #expect(doc.node(F.deck)?.layerID == target.id)
        // The user moves the deck to another layer; a re-import does not move it back.
        let other = try #require(doc.layers.last)
        try doc.setLayer(other.id, of: F.deck)
        _ = try ImportMergeCommand(fragment: try F.make(deckX: 1), options: options, sourceName: "a").apply(to: &doc)
        #expect(doc.node(F.deck)?.layerID == other.id)
        #expect(doc.node(F.deck)?.transform.translation.x == 1)

        let unknown = LayerID()
        #expect(throws: CommandError.unknownLayer(unknown)) {
            var copy = doc
            _ = try ImportMergeCommand(fragment: try F.make(), options: ImportOptions(layerPlacement: .existingLayer(unknown)),
                                       sourceName: "a").apply(to: &copy)
        }
    }

    @Test func layersAndClassesAreMatchedByNameWhenIDsDiffer() throws {
        // The document already has "Rigging" (elevation 3) and "Truss" under other IDs, as a DXF
        // import would see them.
        var doc = StageDocument()
        let docRigging = DesignLayer(name: "Rigging", elevation: 3)
        let docTruss = StageClass(name: "Truss")
        doc.layers = [docRigging]
        doc.classes.upsert(docTruss)
        let fragment = try F.make()
        let command = ImportMergeCommand(fragment: fragment, sourceName: "a")
        let plan = try command.plan(for: doc)
        #expect(plan.summary.layerMapping == [F.riggingLayer: docRigging.id])
        #expect(plan.summary.classMapping == [F.trussClass: docTruss.id])
        let (after, _) = try applyUndoRedo(command, to: doc)
        #expect(after.layers.map(\.name) == ["Rigging", "Stage"])
        #expect(after.node(F.trussGroup)?.layerID == docRigging.id)
        #expect(after.node(F.trussGroup)?.classID == docTruss.id)
        #expect(after.classes[F.trussClass] == nil)
        // World height kept although the document's Rigging layer is at 3 m, not 6 m.
        #expect(after.worldTransform(of: F.trussA)?.translation.z == 6)

        // Without name matching the file's layers come in as new layers.
        let separate = try ImportMergeCommand(fragment: fragment, options: ImportOptions(matchByName: false), sourceName: "a").plan(for: doc)
        #expect(separate.summary.layerMapping.isEmpty)
        #expect(Set(separate.summary.addedLayers) == [F.stageLayer, F.riggingLayer])
    }

    @Test func nodesWithoutAUsableLayerGoToAFallbackLayer() throws {
        var fragment = StageDocument()
        let orphan = try fragment.add(StageNode(name: "No layer", kind: .group))
        let dangling = try fragment.add(StageNode(name: "Unknown layer", kind: .group, layerID: LayerID()))
        let layerID = LayerID()
        let (doc, _) = try applyUndoRedo(ImportMergeCommand(fragment: fragment, sourceName: "loose.obj", newLayerID: layerID),
                                         to: StageDocument())
        #expect(doc.layer(layerID)?.name == "loose.obj")
        #expect(doc.node(orphan)?.layerID == layerID)
        #expect(doc.node(dangling)?.layerID == layerID)
    }

    @Test func existingLayerAndClassFlagsArePreservedOnReimport() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        _ = try SetDocumentTablesCommand.editLayer(F.riggingLayer, in: doc) { $0.isVisible = false }.apply(to: &doc)
        _ = try SetDocumentTablesCommand.editClass(F.trussClass, in: doc) { $0.isVisible = false }.apply(to: &doc)
        var renamed = try F.make()
        renamed.layers[1].name = "Rigging (new)"
        _ = try ImportMergeCommand(fragment: renamed, sourceName: "a").apply(to: &doc)
        #expect(doc.layer(F.riggingLayer)?.name == "Rigging (new)")
        #expect(doc.layer(F.riggingLayer)?.isVisible == false)
        #expect(doc.classes[F.trussClass]?.isVisible == false)
    }

    // MARK: Origin, classes, tables

    @Test func originAlignment() throws {
        let fragment = try F.make()
        let bounds = try #require(DocumentBounds.sceneBounds(of: fragment))
        var doc = StageDocument()
        let command = ImportMergeCommand(fragment: fragment, options: ImportOptions(originAlignment: .centreOnFloor), sourceName: "a")
        #expect(try command.plan(for: doc).summary.originOffset == SIMD3(-bounds.centre.x, -bounds.centre.y, -bounds.min.z))
        _ = try command.apply(to: &doc)
        let placed = try #require(DocumentBounds.sceneBounds(of: doc))
        expectClose(SIMD3(placed.centre.x, placed.centre.y, placed.min.z), .zero)

        var shifted = StageDocument()
        _ = try ImportMergeCommand(fragment: fragment, options: ImportOptions(originAlignment: .translate(SIMD3(10, 0, 1))),
                                   sourceName: "a").apply(to: &shifted)
        #expect(shifted.worldTransform(of: F.trussA)?.translation == SIMD3(7, 0, 7))
        var centred = StageDocument()
        _ = try ImportMergeCommand(fragment: fragment, options: ImportOptions(originAlignment: .centreOnOrigin),
                                   sourceName: "a").apply(to: &centred)
        let c = try #require(DocumentBounds.sceneBounds(of: centred))
        expectClose(c.centre * SIMD3(1, 1, 0), .zero)
        #expect(c.min.z == bounds.min.z)
    }

    @Test func unknownClassesBecomeNone() throws {
        var fragment = StageDocument()
        let layer = DesignLayer(name: "L")
        fragment.layers = [layer]
        let id = try fragment.add(StageNode(name: "N", kind: .group, layerID: layer.id, classID: ClassID()))
        let command = ImportMergeCommand(fragment: fragment, sourceName: "a")
        #expect(try command.plan(for: StageDocument()).summary.nodesMovedToNoneClass == 1)
        let (doc, _) = try applyUndoRedo(command, to: StageDocument())
        #expect(doc.node(id)?.classID == StageClass.noneID)
    }

    @Test func tablesAreUpsertedByID() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        var changed = try F.make()
        changed.meshes.upsert(FakeImporter.boxMesh(id: F.mesh, size: SIMD3(3, 1, 0.2)))
        let material = StageMaterial(name: "Black")
        changed.materials.upsert(material)
        changed.foreignData["mvr.UserData"] = "<UserData/>"
        let command = ImportMergeCommand(fragment: changed, sourceName: "a")
        let plan = try command.plan(for: doc)
        #expect(plan.summary.updatedTableEntries == 1)
        #expect(plan.summary.addedTableEntries == 1)
        let (after, change) = try applyUndoRedo(command, to: doc)
        #expect(after.meshes.count == 1)
        #expect(after.meshes[F.mesh]?.bounds?.max.x == 3)
        #expect(after.materials[material.id] == material)
        #expect(after.foreignData["mvr.UserData"] == "<UserData/>")
        #expect(change.tables == [.meshes, .materials, .foreignData])
        #expect(change.changed.isEmpty)
    }

    @Test func symbolsAreUpdatedInPlace() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try F.make(), sourceName: "a").apply(to: &doc)
        var changed = try F.make()
        try changed.updateSymbol(F.symbol) { $0.name = "Speaker v2" }
        try changed.updateNode(F.symbolContent) { $0.transform = StageTransform(translation: SIMD3(0, 0, 1)) }
        let extra = StageNode(name: "Grille", kind: .group)
        try changed.insert(extra, into: .symbol(F.symbol))
        let plan = try ImportMergeCommand(fragment: changed, sourceName: "a").plan(for: doc)
        #expect(plan.summary.updatedSymbols == [F.symbol])
        #expect(plan.summary.addedNodes == [extra.id])
        let (after, _) = try applyUndoRedo(ImportMergeCommand(fragment: changed, sourceName: "a"), to: doc)
        #expect(after.symbols.count == 1)
        #expect(after.symbol(F.symbol)?.name == "Speaker v2")
        #expect(after.symbol(F.symbol)?.rootNodeIDs == [F.symbolContent, extra.id])
        #expect(after.node(F.symbolContent)?.transform.translation.z == 1)
    }

    // MARK: Failure

    @Test func aSymbolCycleInTheFragmentFailsAtomically() throws {
        var fragment = StageDocument()
        let symbol = SymbolDefinition(name: "Loop")
        try fragment.addSymbol(symbol)
        let other = SymbolDefinition(name: "Other")
        try fragment.addSymbol(other)
        // Other ⊃ instance of Loop is fine; the cycle is made below via the document.
        try fragment.insert(StageNode(name: "Use loop", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id))),
                            into: .symbol(other.id))
        // The document already has Loop ⊃ instance of Other (same symbol IDs): merging closes a cycle.
        var doc = StageDocument()
        try doc.addSymbol(SymbolDefinition(id: symbol.id, name: "Loop"))
        try doc.addSymbol(SymbolDefinition(id: other.id, name: "Other"))
        try doc.insert(StageNode(name: "Use other", kind: .symbolInstance(SymbolInstance(symbolID: other.id))), into: .symbol(symbol.id))
        // Make the failure happen mid-way: a new material, layer, symbol and scene node are
        // planned (and applied) before the failing symbol content.
        fragment.materials.upsert(StageMaterial(name: "Steel"))
        let layer = DesignLayer(name: "L")
        fragment.layers = [layer]
        try fragment.addSymbol(SymbolDefinition(name: "New"))
        try fragment.add(StageNode(name: "Root", kind: .group, layerID: layer.id))
        let plan = try ImportMergeCommand(fragment: fragment, sourceName: "loop").plan(for: doc)
        #expect(plan.commands.count >= 4)
        let original = doc
        #expect(throws: DocumentError.symbolCycle(other.id)) {
            _ = try ImportMergeCommand(fragment: fragment, sourceName: "loop").apply(to: &doc)
        }
        #expect(doc == original)
    }
}
