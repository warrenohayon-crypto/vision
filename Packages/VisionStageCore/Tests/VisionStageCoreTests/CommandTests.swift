import Foundation
import Testing
@testable import VisionStageCore

@Suite("Commands: apply, undo, redo")
struct CommandTests {
    let rig: StageDocument

    init() throws { rig = try SampleDocuments.demoRig() }

    private func id(_ name: String) throws -> NodeID { try #require(rig.id(named: name)) }
    private func layer(_ name: String) throws -> LayerID { try #require(rig.layer(named: name)).id }

    @Test func sampleIsValid() {
        #expect(rig.validate().isEmpty)
    }

    // MARK: Add

    @Test func addNodeToSceneAndUnderNode() throws {
        let node = StageNode(name: "Speaker", kind: .parametric(ParametricObject(typeID: .product)), layerID: try layer("Stage"))
        let (after, change) = try checkApplyUndoRedo(AddNodeCommand(node), on: rig)
        #expect(after.sceneRootIDs.last == node.id)
        #expect(change.added == [node.id])
        #expect(change.tables.contains(.sceneRoots))

        let roof = try id("Ground-support roof")
        let child = StageNode(name: "Hoist", kind: .parametric(ParametricObject(typeID: .support)), layerID: try layer("Rigging"))
        let (after2, change2) = try checkApplyUndoRedo(InsertNodeCommand(child, into: .node(roof), at: 1), on: rig)
        #expect(after2.node(roof)?.childIDs[1] == child.id)
        #expect(change2.changed == [roof])
    }

    @Test func addingADuplicateIDFailsAndLeavesDocumentUnchanged() throws {
        var doc = rig
        let existing = try #require(doc.node(try id("Main deck")))
        #expect(throws: DocumentError.duplicateNodeID(existing.id)) { try AddNodeCommand(existing).apply(to: &doc) }
        #expect(doc == rig)
    }

    // MARK: Delete

    @Test func deleteSubtreeRestoresIndexAndDescendants() throws {
        let front = try id("Front fixtures")
        let (after, change) = try checkApplyUndoRedo(DeleteNodesCommand([front]), on: rig)
        #expect(after.node(front) == nil)
        #expect(change.removed.count == 11)
        #expect(after.validate().isEmpty)
    }

    @Test func deleteSeveralSiblingsAndANestedNode() throws {
        // A nested node whose ancestor is also deleted is folded into that ancestor.
        let ids = [try id("Main deck"), try id("Front truss"), try id("Ground-support roof"), try id("DSC")]
        let (after, change) = try checkApplyUndoRedo(DeleteNodesCommand(ids), on: rig)
        #expect(change.removed.count == 5)
        #expect(after.validate().isEmpty)
    }

    @Test func deletingAFocusPointClearsReferencesAndUndoRestoresThem() throws {
        let focus = try id("Centre stage")
        let users = rig.fixtures().filter { $0.fixture.focusPointID == focus }.map(\.node.id)
        #expect(users.count == 20)

        let (after, change) = try checkApplyUndoRedo(DeleteNodesCommand([focus]), on: rig)
        #expect(after.fixtures().allSatisfy { $0.fixture.focusPointID == nil })
        #expect(after.validate().isEmpty, "no dangling focus point references")
        #expect(change.changed.isSuperset(of: users))
        #expect(change.removed == [focus])
    }

    @Test func deletingAMultipatchParentClearsReferences() throws {
        let fixtures = rig.fixtures().map(\.node.id)
        let parent = fixtures[0], child = fixtures[1], other = fixtures[2]
        var doc = rig
        for f in [child, other] {
            _ = try EditNodeCommand(f) { node in
                guard case .fixture(var data) = node.kind else { return }
                data.multipatchParentID = parent
                node.kind = .fixture(data)
            }.apply(to: &doc)
        }
        #expect(doc.validate().isEmpty)

        let (after, _) = try checkApplyUndoRedo(DeleteNodesCommand([parent]), on: doc)
        #expect(after.node(child)?.kind.fixture?.multipatchParentID == nil)
        #expect(after.node(other)?.kind.fixture?.multipatchParentID == nil)
        #expect(after.validate().isEmpty)

        // Deleting the parent together with a child that references it touches only the survivor.
        let (after2, change2) = try checkApplyUndoRedo(DeleteNodesCommand([child, parent]), on: doc)
        #expect(after2.node(other)?.kind.fixture?.multipatchParentID == nil)
        #expect(change2.changed.contains(other))
    }

    @Test func deleteRejectsUnknownAndEmpty() throws {
        var doc = rig
        let ghost = NodeID()
        #expect(throws: DocumentError.unknownNode(ghost)) { try DeleteNodesCommand([try id("DSC"), ghost]).apply(to: &doc) }
        #expect(throws: CommandError.emptySelection) { try DeleteNodesCommand([]).apply(to: &doc) }
        #expect(doc == rig)
    }

    // MARK: Transform

    @Test func setTransforms() throws {
        let deck = try id("Main deck"), light = try id("Work light")
        let t1 = StageTransform(translation: SIMD3(1, 2, 3), rotationAboutZDegrees: 30)
        let t2 = StageTransform(translation: SIMD3(-4, 0, 9))
        let (after, change) = try checkApplyUndoRedo(SetTransformsCommand.setTransforms([deck: t1, light: t2]), on: rig)
        #expect(after.node(deck)?.transform == t1)
        #expect(after.node(light)?.transform == t2)
        #expect(change == DocumentChange(changed: [deck, light]))
    }

    @Test func coalescedTransformsKeepTheFirstOldValueAndTheLastNewValue() throws {
        let deck = try id("Main deck"), light = try id("Work light")
        let a = SetTransformsCommand.setTransform(StageTransform(translation: SIMD3(1, 0, 0)), of: deck)
        let b = SetTransformsCommand.setTransforms([deck: StageTransform(translation: SIMD3(2, 0, 0)),
                                                    light: StageTransform(translation: SIMD3(0, 0, 1))])
        var doc = rig
        let ra = try a.apply(to: &doc)
        let rb = try b.apply(to: &doc)
        let merged = try #require(a.coalesced(with: b))
        let mergedInverse = try #require((rb.inverse as? any CoalescibleCommand)?.coalesced(with: ra.inverse))

        var viaMerged = rig
        _ = try merged.apply(to: &viaMerged)
        #expect(viaMerged == doc)
        _ = try mergedInverse.apply(to: &viaMerged)
        #expect(viaMerged == rig)

        // Different properties do not coalesce.
        #expect(a.coalesced(with: SetNodeValuesCommand.setClass(StageClass.noneID, of: [deck])) == nil)
    }

    // MARK: Parameters, layers, classes, edits

    @Test func setParameter() throws {
        let deck = try id("Main deck")
        let (after, _) = try checkApplyUndoRedo(SetNodeValuesCommand.setParameter("width", to: .length(16), of: [deck]), on: rig)
        #expect(after.node(deck)?.kind.parametric?.parameters["width"] == .length(16))
        // Removing a parameter (nil) is undone too.
        let (after2, _) = try checkApplyUndoRedo(SetNodeValuesCommand.setParameter("legs", to: nil, of: [deck]), on: rig)
        #expect(after2.node(deck)?.kind.parametric?.parameters["legs"] == nil)
        // Adding one that was absent: undo removes it again.
        try checkApplyUndoRedo(SetNodeValuesCommand.setParameter("skirt", to: .bool(true), of: [deck]), on: rig)
    }

    @Test func setParameterOnANonParametricNodeFailsAtomically() throws {
        let deck = try id("Main deck"), group = try id("Front fixtures")
        var doc = rig
        #expect(throws: CommandError.notParametric(group)) {
            try SetNodeValuesCommand.setParameter("width", to: .length(1), of: [deck, group]).apply(to: &doc)
        }
        #expect(doc == rig)
    }

    @Test func setLayerWithDescendantsRestoresMixedLayers() throws {
        var doc = rig
        let roof = try id("Ground-support roof"), truss = try id("Front truss")
        // Give one child a different layer first, so the inverse must restore per-node values.
        _ = try SetLayerCommand(try layer("Lighting"), of: [truss], includingDescendants: false).apply(to: &doc)
        let stage = try layer("Stage")
        let (after, change) = try checkApplyUndoRedo(SetLayerCommand(stage, of: [roof]), on: doc)
        #expect(after.subtreeIDs(of: roof).allSatisfy { after.node($0)?.layerID == stage })
        #expect(change.changed == Set(doc.subtreeIDs(of: roof)))

        let (after2, _) = try checkApplyUndoRedo(SetLayerCommand(stage, of: [roof], includingDescendants: false), on: doc)
        #expect(after2.node(truss)?.layerID == (try layer("Lighting")))
    }

    @Test func setClass() throws {
        let deck = try id("Main deck"), light = try id("Work light")
        let cls = try #require(rig.stageClass(named: "Truss")).id
        let (after, _) = try checkApplyUndoRedo(SetNodeValuesCommand.setClass(cls, of: [deck, light]), on: rig)
        #expect(after.node(deck)?.classID == cls && after.node(light)?.classID == cls)
    }

    @Test func editAndReplaceNode() throws {
        let fixture = rig.fixtures()[3].node.id
        let edit = EditNodeCommand(fixture, actionName: "Repatch") { node in
            node.name = "Renamed"
            guard case .fixture(var data) = node.kind else { return }
            data.patch = DMXPatch(universe: 2, address: 101)
            node.kind = .fixture(data)
        }
        let (after, _) = try checkApplyUndoRedo(edit, on: rig)
        #expect(after.node(fixture)?.name == "Renamed")
        #expect(after.node(fixture)?.kind.fixture?.patch == DMXPatch(universe: 2, address: 101))

        var doc = rig
        #expect(throws: DocumentError.cannotChangeNodeID(fixture)) {
            try EditNodeCommand(fixture) { $0.id = NodeID() }.apply(to: &doc)
        }
        #expect(doc == rig)
    }

    // MARK: Move

    @Test func moveWithinAndBetweenParents() throws {
        let rear = try id("Rear fixtures")
        let fixture = try #require(rig.node(rear)?.childIDs[2])
        try checkApplyUndoRedo(MoveNodeCommand(fixture, to: .node(rear), at: 7), on: rig)
        try checkApplyUndoRedo(MoveNodeCommand(fixture, to: .node(try id("Front fixtures")), at: 0), on: rig)
        try checkApplyUndoRedo(MoveNodeCommand(try id("DSC"), to: .scene, at: 0), on: rig)

        var doc = rig
        #expect(throws: DocumentError.wouldCreateCycle(rear)) { try MoveNodeCommand(rear, to: .node(fixture)).apply(to: &doc) }
        #expect(doc == rig)
    }

    @Test func moveNodesKeepsWorldTransforms() throws {
        var doc = rig
        // Give the lighting layer an elevation so moving to the scene root must compensate.
        _ = try SetDocumentTablesCommand.editLayer(try layer("Lighting"), in: doc) { $0.elevation = 0.5 }.apply(to: &doc)
        let front = try id("Front fixtures")
        let fixtures = Array(try #require(doc.node(front)?.childIDs.prefix(3)))
        let worldBefore = fixtures.map { doc.worldTransform(of: $0)! }

        let (after, _) = try checkApplyUndoRedo(MoveNodesCommand(fixtures, to: .node(try id("Ground-support roof")), at: 0), on: doc)
        for (f, w) in zip(fixtures, worldBefore) { #expect(after.worldTransform(of: f)!.isApproximatelyEqual(to: w)) }

        let (atRoot, _) = try checkApplyUndoRedo(MoveNodesCommand(fixtures, to: .scene), on: doc)
        for (f, w) in zip(fixtures, worldBefore) { #expect(atRoot.worldTransform(of: f)!.isApproximatelyEqual(to: w)) }
        #expect(atRoot.validate().isEmpty)
    }

    // MARK: Group and ungroup

    @Test func groupSiblingsKeepsLocalTransformsExactly() throws {
        let rear = try id("Rear fixtures")
        let children = try #require(rig.node(rear)?.childIDs)
        let picked = [children[5], children[1], children[3]]
        let groupID = NodeID()
        let (after, change) = try checkApplyUndoRedo(GroupCommand(picked, groupID: groupID, groupName: "Picked"), on: rig)
        let group = try #require(after.node(groupID))
        #expect(group.parent == .node(rear))
        #expect(group.childIDs == [children[1], children[3], children[5]], "document order")
        #expect(after.node(rear)?.childIDs.firstIndex(of: groupID) == 1, "at the first member's place")
        for c in picked { #expect(after.node(c)?.transform == rig.node(c)?.transform) }
        #expect(change.added == [groupID])
        #expect(after.validate().isEmpty)
    }

    @Test func groupAcrossParentsAndLayersKeepsWorldTransforms() throws {
        var doc = rig
        _ = try SetDocumentTablesCommand.editLayer(try layer("Rigging"), in: doc) { $0.elevation = 1.5 }.apply(to: &doc)
        let picked = [try id("Work light"), try id("Front truss"), rig.fixtures()[12].node.id, try id("Main deck")]
        let worldBefore = picked.map { doc.worldTransform(of: $0)! }
        let groupID = NodeID()
        let (after, _) = try checkApplyUndoRedo(GroupCommand(picked, groupID: groupID), on: doc)
        let group = try #require(after.node(groupID))
        #expect(group.parent == .scene)
        #expect(group.layerID == (try layer("Stage")), "the first member in document order is the deck")
        for (n, w) in zip(picked, worldBefore) { #expect(after.worldTransform(of: n)!.isApproximatelyEqual(to: w)) }
        #expect(after.validate().isEmpty)
    }

    @Test func groupRejectsMixedContainersAndEmpty() throws {
        var doc = rig
        let symbolContent = try #require(rig.symbol(named: "Monitor wedge")?.rootNodeIDs.first)
        #expect(throws: CommandError.mixedContainers) { try GroupCommand([try id("DSC"), symbolContent]).apply(to: &doc) }
        #expect(throws: CommandError.emptySelection) { try GroupCommand([]).apply(to: &doc) }
        #expect(doc == rig)
    }

    @Test func ungroupKeepsWorldTransformsAndOrder() throws {
        let front = try id("Front fixtures")
        let children = try #require(rig.node(front)?.childIDs)
        let worldBefore = children.map { rig.worldTransform(of: $0)! }
        let rootIndex = try #require(rig.sceneRootIDs.firstIndex(of: front))
        let (after, change) = try checkApplyUndoRedo(UngroupCommand([front]), on: rig)
        #expect(after.node(front) == nil)
        #expect(Array(after.sceneRootIDs[rootIndex..<rootIndex + children.count]) == children)
        for (c, w) in zip(children, worldBefore) { #expect(after.worldTransform(of: c)!.isApproximatelyEqual(to: w)) }
        #expect(change.removed == [front])
        #expect(after.validate().isEmpty)

        var doc = rig
        let deck = try id("Main deck")
        #expect(throws: CommandError.notAGroup(deck)) { try UngroupCommand([front, deck]).apply(to: &doc) }
        #expect(doc == rig)
    }

    @Test func groupThenUngroupRoundTrips() throws {
        let picked = [try id("DSC"), try id("Work light")]
        var doc = rig
        let groupID = NodeID()
        _ = try GroupCommand(picked, groupID: groupID).apply(to: &doc)
        _ = try UngroupCommand([groupID]).apply(to: &doc)
        for n in picked { #expect(doc.worldTransform(of: n)!.isApproximatelyEqual(to: rig.worldTransform(of: n)!)) }
        #expect(doc.validate().isEmpty)
    }

    // MARK: Tables and symbols

    @Test func tableEditsReportTables() throws {
        let lighting = try layer("Lighting")
        let edit = try SetDocumentTablesCommand.editLayer(lighting, in: rig) { $0.isVisible = false; $0.elevation = 2 }
        let (after, change) = try checkApplyUndoRedo(edit, on: rig)
        #expect(after.layer(lighting)?.isVisible == false)
        #expect(change == DocumentChange(tables: .layers))

        let truss = try #require(rig.stageClass(named: "Truss")).id
        try checkApplyUndoRedo(try SetDocumentTablesCommand.editClass(truss, in: rig) { $0.isVisible = false }, on: rig)

        var info = rig.info
        info.title = "Renamed show"
        let material = StageMaterial(name: "Gold")
        var materials = rig.materials
        materials.upsert(material)
        let (after3, change3) = try checkApplyUndoRedo(
            SetDocumentTablesCommand(DocumentTablesEdit(info: info, materials: materials), actionName: "Edit"), on: rig)
        #expect(after3.info.title == "Renamed show")
        #expect(change3.tables == [.info, .materials])

        #expect(throws: CommandError.unknownLayer(LayerID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))) {
            try SetDocumentTablesCommand.editLayer(LayerID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!), in: rig) { _ in }
        }
    }

    @Test func symbols() throws {
        let symbol = SymbolDefinition(name: "Riser")
        let (withSymbol, _) = try checkApplyUndoRedo(AddSymbolCommand(symbol), on: rig)
        let content = StageNode(name: "Riser body", kind: .group)
        let (withContent, change) = try checkApplyUndoRedo(InsertNodeCommand(content, into: .symbol(symbol.id)), on: withSymbol)
        #expect(change.tables.contains(.symbols))
        let (removed, removeChange) = try checkApplyUndoRedo(RemoveSymbolCommand(symbol.id), on: withContent)
        #expect(removed.symbol(symbol.id) == nil)
        #expect(removeChange.removed == [content.id])
        try checkApplyUndoRedo(EditSymbolCommand(symbol.id, name: "Riser 2", foreignData: ["k": "v"]), on: withContent)

        var doc = rig
        let wedge = try #require(rig.symbol(named: "Monitor wedge")).id
        #expect(throws: DocumentError.symbolInUse(wedge)) { try RemoveSymbolCommand(wedge).apply(to: &doc) }
        #expect(doc == rig)
    }

    // MARK: Composite

    @Test func compositeRollsBackOnFailure() throws {
        var doc = rig
        let ghost = NodeID()
        let composite = CompositeCommand("Batch", [
            SetTransformsCommand.setTransform(StageTransform(translation: SIMD3(9, 9, 9)), of: try id("Main deck")),
            DeleteNodesCommand([try id("DSC")]),
            MoveNodeCommand(ghost, to: .scene),
        ])
        #expect(throws: DocumentError.unknownNode(ghost)) { try composite.apply(to: &doc) }
        #expect(doc == rig)

        try checkApplyUndoRedo(CompositeCommand("Batch", Array(composite.commands.prefix(2))), on: rig)
    }

    // MARK: Change algebra

    @Test func changeComposition() {
        let a = NodeID(), b = NodeID(), c = NodeID(), d = NodeID()
        let first = DocumentChange(added: [a], removed: [b], changed: [c], tables: .layers)
        let second = DocumentChange(added: [b], removed: [a, c], changed: [d], tables: .classes)
        let net = first.then(second)
        #expect(net.added.isEmpty, "added then removed cancels")
        #expect(net.removed == [c], "changed then removed is removed")
        #expect(net.changed == [b, d], "removed then added is changed")
        #expect(net.tables == [.layers, .classes])

        let addThenChange = DocumentChange(added: [a]).then(DocumentChange(changed: [a]))
        #expect(addThenChange == DocumentChange(added: [a]))
    }
}
