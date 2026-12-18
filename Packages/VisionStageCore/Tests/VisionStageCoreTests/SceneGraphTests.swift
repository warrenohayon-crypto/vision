import Foundation
import Testing
@testable import VisionStageCore

@Suite("Scene graph editing")
struct SceneGraphTests {
    @Test func insertKeepsIDAndOrder() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = group("A", layer: layer), b = group("B", layer: layer), c = group("C", layer: layer)
        try doc.insert(a)
        try doc.insert(c)
        try doc.insert(b, at: 1)
        #expect(doc.sceneRootIDs == [a.id, b.id, c.id])
        #expect(doc.node(b.id)?.name == "B")
        #expect(doc.node(b.id)?.parent == .scene)

        let child = group("A1", layer: layer)
        try doc.add(child, under: a.id)
        #expect(doc.node(a.id)?.childIDs == [child.id])
        #expect(doc.node(child.id)?.parent == .node(a.id))
        #expect(doc.validate().isEmpty)
    }

    @Test func insertingAnExistingIDNeverDuplicates() throws {
        var (doc, layer) = makeEmptyDoc()
        let id = NodeID()
        try doc.insert(group("first", layer: layer, id: id))
        #expect(throws: DocumentError.duplicateNodeID(id)) { try doc.insert(group("second", layer: layer, id: id)) }
        #expect(doc.nodeCount == 1)
        #expect(doc.sceneRootIDs == [id])
        #expect(doc.node(id)?.name == "first")
    }

    @Test func insertRejectsBadParentAndIndex() throws {
        var (doc, layer) = makeEmptyDoc()
        let ghost = NodeID()
        #expect(throws: DocumentError.unknownParent(.node(ghost))) { try doc.insert(group("x", layer: layer), into: .node(ghost)) }
        #expect(throws: DocumentError.indexOutOfRange(2)) { try doc.insert(group("x", layer: layer), at: 2) }
        #expect(doc.nodeCount == 0)
    }

    @Test func insertIgnoresIncomingTreeLinks() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = group("A", layer: layer)
        try doc.insert(a)
        try doc.add(StageNode(id: NodeID(), name: "kid", kind: .group, layerID: layer), under: a.id)
        // A node value that carries tree links from elsewhere is inserted without children.
        var stale = doc.node(a.id)!
        stale.id = NodeID()
        try doc.insert(stale)
        #expect(doc.node(stale.id)?.childIDs == [])
        #expect(doc.node(stale.id)?.parent == .scene)
    }

    @Test func removeAndRestoreSubtreeIsExact() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let b = try doc.add(group("B", layer: layer))
        let b1 = try doc.add(group("B1", layer: layer), under: b)
        let b2 = try doc.add(group("B2", layer: layer), under: b)
        let b21 = try doc.add(group("B21", layer: layer), under: b2)
        let c = try doc.add(group("C", layer: layer))
        let before = doc

        let removed = try doc.removeNode(b)
        #expect(removed.nodes.map(\.id) == [b, b1, b2, b21])
        #expect(removed.index == 1 && removed.parent == .scene)
        #expect(doc.sceneRootIDs == [a, c])
        #expect(doc.nodeCount == 2)
        #expect(doc.validate().isEmpty)

        try doc.insertSubtree(removed)
        #expect(doc == before)
        #expect(throws: DocumentError.duplicateNodeID(b)) { try doc.insertSubtree(removed) }
    }

    @Test func removeChildUpdatesParent() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let a1 = try doc.add(group("A1", layer: layer), under: a)
        let a2 = try doc.add(group("A2", layer: layer), under: a)
        let removed = try doc.removeNode(a1)
        #expect(doc.node(a)?.childIDs == [a2])
        #expect(removed.parent == .node(a) && removed.index == 0)
        #expect(throws: DocumentError.unknownNode(a1)) { try doc.removeNode(a1) }
    }

    @Test func moveNodeReparentsAndReturnsOldPlace() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let b = try doc.add(group("B", layer: layer))
        let c = try doc.add(group("C", layer: layer))
        let old = try doc.moveNode(c, to: .node(a))
        #expect(old.parent == .scene && old.index == 2)
        #expect(doc.sceneRootIDs == [a, b])
        #expect(doc.node(a)?.childIDs == [c])
        #expect(doc.node(c)?.parent == .node(a))

        // Undo by moving back to the recorded place.
        try doc.moveNode(c, to: old.parent, at: old.index)
        #expect(doc.sceneRootIDs == [a, b, c])
        #expect(doc.node(a)?.childIDs == [])
        #expect(doc.validate().isEmpty)
    }

    @Test func moveWithinSameParentUsesPostRemovalIndex() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let b = try doc.add(group("B", layer: layer))
        let c = try doc.add(group("C", layer: layer))
        try doc.moveNode(a, to: .scene, at: 2)
        #expect(doc.sceneRootIDs == [b, c, a])
        try doc.moveNode(a, to: .scene, at: 0)
        #expect(doc.sceneRootIDs == [a, b, c])
        #expect(throws: DocumentError.indexOutOfRange(3)) { try doc.moveNode(a, to: .scene, at: 3) }
    }

    @Test func moveRejectsCycles() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let a1 = try doc.add(group("A1", layer: layer), under: a)
        let a11 = try doc.add(group("A11", layer: layer), under: a1)
        #expect(throws: DocumentError.wouldCreateCycle(a)) { try doc.moveNode(a, to: .node(a11)) }
        #expect(throws: DocumentError.wouldCreateCycle(a)) { try doc.moveNode(a, to: .node(a)) }
        #expect(doc.validate().isEmpty)
    }

    @Test func updateNodeCannotBreakTreeLinks() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let a1 = try doc.add(group("A1", layer: layer), under: a)
        try doc.updateNode(a) {
            $0.name = "Renamed"
            $0.isLocked = true
            $0.childIDs = []
            $0.parent = .node(a1)
        }
        #expect(doc.node(a)?.name == "Renamed")
        #expect(doc.node(a)?.isLocked == true)
        #expect(doc.node(a)?.childIDs == [a1])
        #expect(doc.node(a)?.parent == .scene)
        #expect(throws: DocumentError.cannotChangeNodeID(a)) { try doc.updateNode(a) { $0.id = NodeID() } }
        #expect(throws: DocumentError.unknownNode(NodeID(UUID(uuidString: "00000000-0000-0000-0000-000000000099")!))) {
            try doc.updateNode(NodeID(UUID(uuidString: "00000000-0000-0000-0000-000000000099")!)) { _ in }
        }
    }

    @Test func setLayerRecursively() throws {
        var (doc, layer) = makeEmptyDoc()
        let other = DesignLayer(name: "Other")
        doc.layers.append(other)
        let a = try doc.add(group("A", layer: layer))
        let a1 = try doc.add(group("A1", layer: layer), under: a)
        try doc.setLayer(other.id, of: a)
        #expect(doc.node(a)?.layerID == other.id)
        #expect(doc.node(a1)?.layerID == other.id)
        try doc.setLayer(layer, of: a, includingDescendants: false)
        #expect(doc.node(a1)?.layerID == other.id)
        // Mixed layers are valid; the child is shown only if both layers are visible.
        #expect(doc.validate().isEmpty)
        doc.layers[0].isVisible = false // A's layer
        #expect(!doc.isEffectivelyVisible(a1))
        doc.layers[0].isVisible = true
        doc.layers[1].isVisible = false // A1's own layer
        #expect(!doc.isEffectivelyVisible(a1))
        #expect(doc.isEffectivelyVisible(a))
        // Moves never touch layers, so moving back restores the exact previous document.
        let before = doc
        let old = try doc.moveNode(a1, to: .scene)
        #expect(doc.node(a1)?.layerID == other.id)
        try doc.moveNode(a1, to: old.parent, at: old.index)
        #expect(doc == before)
    }

    @Test func treeQueries() throws {
        var (doc, layer) = makeEmptyDoc()
        let a = try doc.add(group("A", layer: layer))
        let a1 = try doc.add(group("A1", layer: layer), under: a)
        let a11 = try doc.add(group("A11", layer: layer), under: a1)
        let a2 = try doc.add(group("A2", layer: layer), under: a)
        let b = try doc.add(group("B", layer: layer))
        #expect(doc.sceneNodeIDs() == [a, a1, a11, a2, b])
        #expect(doc.subtreeIDs(of: a) == [a, a1, a11, a2])
        #expect(doc.descendantIDs(of: a1) == [a11])
        #expect(doc.ancestorIDs(of: a11) == [a1, a])
        #expect(doc.isAncestor(a, of: a11))
        #expect(!doc.isAncestor(b, of: a11))
        #expect(doc.sceneRootID(of: a11) == a)
        #expect(doc.children(of: a).map(\.name) == ["A1", "A2"])
        #expect(doc.container(of: a11) == .scene)
    }
}

@Suite("Symbols")
struct SymbolTests {
    @Test func symbolContentIsOutsideTheScene() throws {
        var (doc, layer) = makeEmptyDoc()
        let sym = SymbolDefinition(name: "Chair")
        try doc.addSymbol(sym)
        let part = StageNode(name: "Seat", kind: .group)
        try doc.insert(part, into: .symbol(sym.id))
        let inst = try doc.add(StageNode(name: "Chair 1", kind: .symbolInstance(SymbolInstance(symbolID: sym.id)), layerID: layer))
        #expect(doc.symbol(sym.id)?.rootNodeIDs == [part.id])
        #expect(doc.container(of: part.id) == .symbol(sym.id))
        #expect(!doc.sceneNodeIDs().contains(part.id))
        #expect(doc.instanceIDs(of: sym.id) == [inst])
        #expect(doc.validate().isEmpty) // symbol content needs no layer
    }

    @Test func directAndNestedSymbolCyclesAreRejected() throws {
        var doc = StageDocument()
        let a = SymbolDefinition(name: "A"), b = SymbolDefinition(name: "B")
        try doc.addSymbol(a)
        try doc.addSymbol(b)
        // A contains B (allowed).
        try doc.insert(StageNode(name: "B in A", kind: .symbolInstance(SymbolInstance(symbolID: b.id))), into: .symbol(a.id))
        // A contains A: rejected.
        #expect(throws: DocumentError.symbolCycle(a.id)) {
            try doc.insert(StageNode(name: "A in A", kind: .symbolInstance(SymbolInstance(symbolID: a.id))), into: .symbol(a.id))
        }
        // B contains A (through an inline geometry item): rejected because A already contains B.
        #expect(throws: DocumentError.symbolCycle(b.id)) {
            try doc.insert(StageNode(name: "A in B", kind: .geometry(FreeGeometry(items: [.symbol(a.id)]))), into: .symbol(b.id))
        }
        // Turning existing content into a cycle via updateNode is rejected too.
        let inB = StageNode(name: "plain", kind: .group)
        try doc.insert(inB, into: .symbol(b.id))
        #expect(throws: DocumentError.symbolCycle(b.id)) {
            try doc.updateNode(inB.id) { $0.kind = .symbolInstance(SymbolInstance(symbolID: a.id)) }
        }
        #expect(doc.validate().isEmpty)
    }

    @Test func removeSymbolInUseFailsThenRestores() throws {
        var (doc, layer) = makeEmptyDoc()
        let sym = SymbolDefinition(name: "Wedge")
        try doc.addSymbol(sym)
        try doc.insert(StageNode(name: "Outline", kind: .group), into: .symbol(sym.id))
        let inst = try doc.add(StageNode(name: "Wedge 1", kind: .symbolInstance(SymbolInstance(symbolID: sym.id)), layerID: layer))
        #expect(throws: DocumentError.symbolInUse(sym.id)) { try doc.removeSymbol(sym.id) }

        try doc.removeNode(inst)
        let before = doc
        let removed = try doc.removeSymbol(sym.id)
        #expect(doc.symbols.isEmpty)
        #expect(doc.nodeCount == 0)
        try doc.restoreSymbol(removed)
        #expect(doc == before)
    }

    @Test func updateSymbolKeepsContentLinks() throws {
        var doc = StageDocument()
        let sym = SymbolDefinition(name: "Old")
        try doc.addSymbol(sym)
        let part = StageNode(name: "Part", kind: .group)
        try doc.insert(part, into: .symbol(sym.id))
        try doc.updateSymbol(sym.id) { $0.name = "New"; $0.rootNodeIDs = [] }
        #expect(doc.symbol(named: "New")?.rootNodeIDs == [part.id])
        #expect(throws: DocumentError.duplicateSymbolID(sym.id)) { try doc.addSymbol(sym) }
    }
}
