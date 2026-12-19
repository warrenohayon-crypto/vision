import Foundation
import Testing
@testable import VisionStageCore

/// Complexity guards for building and tearing down large child lists (CORE-01).
///
/// No wall-clock thresholds: they count how often a child list's storage moves. Editing a list in
/// place reallocates it only when it grows (about log₂ n times for n appends) and never when an
/// entry is removed; copying it on every edit (the quadratic bug: copy-on-write defeated by a
/// second reference) moves it on every edit.
@Suite("Bulk edits stay linear")
struct BulkEditTests {
    static let count = 2_000
    /// Generous: in-place growth gives about 12 moves for 2,000 appends, a copy per edit 2,000.
    static let maxMoves = 64

    /// The address of a child list's storage.
    static func storage(of parent: NodeParent, in doc: StageDocument) -> UInt? {
        doc.childIDs(of: parent)?.withUnsafeBufferPointer { $0.baseAddress.map { UInt(bitPattern: $0) } }
    }

    /// Runs `step` `count` times and returns how often the child list of `parent` moved.
    static func storageMoves(of parent: NodeParent, in doc: inout StageDocument, _ step: (inout StageDocument, Int) throws -> Void) rethrows -> Int {
        var moves = 0
        var last = storage(of: parent, in: doc)
        for i in 0..<count {
            try step(&doc, i)
            let now = storage(of: parent, in: doc)
            if now != last { moves += 1 }
            last = now
        }
        return moves
    }

    /// A document with a layer, a group node and an empty symbol: the three kinds of parent.
    static func makeParents() throws -> (StageDocument, LayerID, [NodeParent]) {
        var (doc, layer) = makeEmptyDoc()
        let groupID = try doc.add(group("Group", layer: layer))
        let symbol = SymbolDefinition(name: "Block")
        try doc.addSymbol(symbol)
        return (doc, layer, [.scene, .node(groupID), .symbol(symbol.id)])
    }

    static func line(_ i: Int, layer: LayerID?) -> StageNode {
        StageNode(name: "Line \(i)", kind: .group, transform: StageTransform(translation: SIMD3(Double(i), 0, 0)), layerID: layer)
    }

    @Test(arguments: ["scene", "node", "symbol"])
    func insertingAppendsInPlace(_ kind: String) throws {
        var (doc, layer, parents) = try Self.makeParents()
        let parent = parents[["scene", "node", "symbol"].firstIndex(of: kind)!]
        let nodeLayer: LayerID? = kind == "symbol" ? nil : layer
        let moves = try Self.storageMoves(of: parent, in: &doc) { doc, i in
            try doc.insert(Self.line(i, layer: nodeLayer), into: parent)
        }
        #expect(moves <= Self.maxMoves, "child list of \(kind) moved \(moves) times in \(Self.count) inserts")
        #expect(doc.childIDs(of: parent)?.count == Self.count + (kind == "scene" ? 1 : 0))
        #expect(doc.validate().isEmpty)
    }

    /// The import merge path: one composite command of inserts, then its undo (which removes the
    /// children last-first) and redo. Undo must leave the list where it is and give back the
    /// document exactly.
    @Test(arguments: ["scene", "node", "symbol"])
    func compositeInsertUndoRedoInPlace(_ kind: String) throws {
        var (doc, layer, parents) = try Self.makeParents()
        let parent = parents[["scene", "node", "symbol"].firstIndex(of: kind)!]
        let nodeLayer: LayerID? = kind == "symbol" ? nil : layer
        let before = doc
        let command = CompositeCommand("Import", (0..<Self.count).map { InsertNodeCommand(Self.line($0, layer: nodeLayer), into: parent) })
        var built = before
        _ = try command.apply(to: &built)

        // Apply the composite one sub-command at a time so every step can be observed.
        var inverses: [AppliedCommand] = []
        let insertMoves = try Self.storageMoves(of: parent, in: &doc) { doc, i in
            inverses.append(try command.commands[i].apply(to: &doc))
        }
        #expect(insertMoves <= Self.maxMoves)
        #expect(doc == built)

        let undoMoves = try Self.storageMoves(of: parent, in: &doc) { doc, i in
            _ = try inverses[Self.count - 1 - i].inverse.apply(to: &doc)
        }
        #expect(undoMoves == 0, "undo moved the child list \(undoMoves) times")
        #expect(doc == before)

        // Undo removes the children last-first: each removal must find its child at once, not
        // scan the list (a front-first search examines n entries per removal: quadratic).
        let counter = WorkProbe.Counter()
        try WorkProbe.$counter.withValue(counter) {
            var redone = before
            for c in command.commands { _ = try c.apply(to: &redone) }
            for i in (0..<Self.count).reversed() { _ = try inverses[i].inverse.apply(to: &redone) }
            #expect(redone == before)
        }
        #expect(counter.childEntriesExamined <= 2 * Self.count,
                "undo examined \(counter.childEntriesExamined) child entries for \(Self.count) removals")

        // The composite itself: same result, exact inverse.
        let applied = try command.apply(to: &doc)
        #expect(doc == built)
        _ = try applied.inverse.apply(to: &doc)
        #expect(doc == before)
    }

    @Test func movingIntoAndOutOfABigParentInPlace() throws {
        var (doc, layer, parents) = try Self.makeParents()
        let source = parents[1], destination = parents[0]
        var ids: [NodeID] = []
        for i in 0..<Self.count { ids.append(try doc.add(Self.line(i, layer: layer), under: source.nodeID)) }
        let moves = try Self.storageMoves(of: destination, in: &doc) { doc, i in
            try doc.moveNode(ids[Self.count - 1 - i], to: destination)
        }
        #expect(moves <= Self.maxMoves)
        let sourceMoves = try Self.storageMoves(of: source, in: &doc) { doc, i in
            try doc.moveNode(ids[i], to: source)
        }
        #expect(sourceMoves <= Self.maxMoves)
        #expect(doc.childIDs(of: source) == ids)
        #expect(doc.validate().isEmpty)
    }

    @Test func removingAnyChildKeepsOrderAndIndex() throws {
        var (doc, layer, parents) = try Self.makeParents()
        let parent = parents[1]
        var ids: [NodeID] = []
        for i in 0..<10 { ids.append(try doc.add(Self.line(i, layer: layer), under: parent.nodeID)) }
        for position in [0, 4, 9] {
            var copy = doc
            let removed = try copy.removeNode(ids[position])
            #expect(removed.index == position)
            #expect(copy.childIDs(of: parent) == ids.filter { $0 != ids[position] })
            try copy.insertSubtree(removed)
            #expect(copy == doc)
        }
        // Moving within the same parent counts positions after taking the node out.
        let old = try doc.moveNode(ids[2], to: parent, at: 9)
        #expect(old.index == 2)
        #expect(doc.childIDs(of: parent)?.last == ids[2])
        #expect(throws: DocumentError.indexOutOfRange(10)) { try doc.moveNode(ids[3], to: parent, at: 10) }
    }

    @Test func removingASymbolWithManyRootsRestoresExactly() throws {
        var (doc, _, parents) = try Self.makeParents()
        guard case .symbol(let symbolID) = parents[2] else { return }
        for i in 0..<Self.count { try doc.insert(Self.line(i, layer: nil), into: parents[2]) }
        let before = doc
        let removed = try doc.removeSymbol(symbolID)
        #expect(removed.content.map(\.rootID) == before.symbol(symbolID)?.rootNodeIDs)
        try doc.restoreSymbol(removed)
        #expect(doc == before)
    }

    /// `StageID.<` compares bytes; the saved-file order is defined by the upper-case UUID string.
    @Test func idOrderMatchesUUIDStringOrder() {
        var ids = (0..<2_000).map { _ in NodeID() }
        let edges: [String] = ["00000000-0000-0000-0000-000000000000", "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF",
                               "9FFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF", "A0000000-0000-0000-0000-000000000000",
                               "00000000-0000-0000-0000-00000000009F", "00000000-0000-0000-0000-0000000000A0",
                               "12345678-9ABC-DEF0-0FED-CBA987654321", "12345678-9ABC-DEF0-0FED-CBA987654322",
                               "12345678-9ABC-DEF1-0000-000000000000", "12345678-9ABC-DEF0-FFFF-FFFFFFFFFFFF"]
        ids += edges.compactMap(NodeID.init(uuidString:))
        // Neighbours differing in one byte, at every byte position.
        for byte in 0..<16 {
            var a = UUID().uuid, b = a
            withUnsafeMutableBytes(of: &a) { $0[byte] = 0x9A }
            withUnsafeMutableBytes(of: &b) { $0[byte] = 0xA9 }
            ids += [NodeID(UUID(uuid: a)), NodeID(UUID(uuid: b))]
        }
        let byBytes = ids.sorted()
        let byString = ids.sorted { $0.uuidString < $1.uuidString }
        #expect(byBytes == byString)
        for (a, b) in zip(ids, ids.shuffled()) { #expect((a < b) == (a.uuidString < b.uuidString)) }
    }

    /// Nested symbols: validation builds the symbol graph once and still finds a cycle.
    @Test func validateFindsCyclesInNestedSymbols() throws {
        var doc = StageDocument()
        let a = SymbolDefinition(name: "A"), b = SymbolDefinition(name: "B"), c = SymbolDefinition(name: "C")
        for s in [a, b, c] { try doc.addSymbol(s) }
        try doc.insert(StageNode(name: "B in A", kind: .symbolInstance(SymbolInstance(symbolID: b.id))), into: .symbol(a.id))
        try doc.insert(StageNode(name: "C in B", kind: .symbolInstance(SymbolInstance(symbolID: c.id))), into: .symbol(b.id))
        #expect(doc.validate().isEmpty)
        #expect(doc.allSymbolsReachable() == [a.id: [b.id, c.id], b.id: [c.id], c.id: []])
        for s in [a, b, c] { #expect(doc.allSymbolsReachable()[s.id] == doc.symbolsReachable(from: s.id)) }
        // Closing the loop through the structural methods is refused …
        #expect(throws: DocumentError.symbolCycle(c.id)) {
            try doc.insert(StageNode(name: "A in C", kind: .symbolInstance(SymbolInstance(symbolID: a.id))), into: .symbol(c.id))
        }
        // … and a decoded file that has one is reported, for each symbol on the loop.
        var broken = doc
        try broken.insert(StageNode(name: "Plain", kind: .group), into: .symbol(c.id))
        let json = try jsonString(broken)
        let withCycle = json.replacingOccurrences(of: #"{"type":"group"}"#,
                                                  with: #"{"type":"symbolInstance","value":{"symbolID":"\#(a.id.uuidString)"}}"#)
        #expect(withCycle != json)
        let decoded = try JSONDecoder().decode(StageDocument.self, from: Data(withCycle.utf8))
        #expect(decoded.validate() == [.symbolCycle(a.id), .symbolCycle(b.id), .symbolCycle(c.id)].sorted { $0.symbol < $1.symbol })
    }

    /// The symbol walk's fast path assumes a tree; a broken file with a child listed twice or a
    /// loop in child lists must still give the same answer and terminate.
    @Test func symbolWalkHandlesBrokenChildLists() throws {
        var doc = StageDocument()
        let a = SymbolDefinition(name: "A"), b = SymbolDefinition(name: "B")
        try doc.addSymbol(a); try doc.addSymbol(b)
        let g = StageNode(name: "G", kind: .group), x = StageNode(name: "X", kind: .symbolInstance(SymbolInstance(symbolID: b.id)))
        try doc.insert(g, into: .symbol(a.id))
        try doc.insert(x, into: .node(g.id))
        let json = try jsonString(doc)
        let xs = x.id.uuidString, gs = g.id.uuidString
        // X listed twice under G.
        let twice = json.replacingOccurrences(of: #""childIDs":["\#(xs)"]"#, with: #""childIDs":["\#(xs)","\#(xs)"]"#)
        #expect(twice != json)
        let dup = try JSONDecoder().decode(StageDocument.self, from: Data(twice.utf8))
        #expect(dup.symbolsReachable(from: a.id) == [b.id])
        #expect(dup.validate().contains(.duplicateChildEntry(parent: .node(g.id), child: x.id)))
        // G lists X twice and a root after G's subtree instances T: the fast walk runs out of
        // budget with that root still to visit, so it must fall back to the full walk.
        var doc2 = StageDocument()
        let s2 = SymbolDefinition(name: "S"), t2 = SymbolDefinition(name: "T")
        try doc2.addSymbol(s2); try doc2.addSymbol(t2)
        let y2 = StageNode(name: "Y", kind: .symbolInstance(SymbolInstance(symbolID: t2.id)))
        let g2 = StageNode(name: "G", kind: .group), x2 = StageNode(name: "X", kind: .group)
        try doc2.insert(y2, into: .symbol(s2.id))
        try doc2.insert(g2, into: .symbol(s2.id))
        try doc2.insert(x2, into: .node(g2.id))
        let json2 = try jsonString(doc2), x2s = x2.id.uuidString
        let twice2 = json2.replacingOccurrences(of: #""childIDs":["\#(x2s)"]"#, with: #""childIDs":["\#(x2s)","\#(x2s)"]"#)
        #expect(twice2 != json2)
        let dup2 = try JSONDecoder().decode(StageDocument.self, from: Data(twice2.utf8))
        #expect(dup2.nodeCount == 3)
        #expect(dup2.symbolsReachable(from: s2.id) == [t2.id])
        #expect(dup2.allSymbolsReachable()[s2.id] == [t2.id])

        // A loop: X lists G as its child.
        let loop = json.replacingOccurrences(of: #""childIDs":[],"classID""#, with: #""childIDs":["\#(gs)"],"classID""#)
        let looped = try JSONDecoder().decode(StageDocument.self, from: Data(loop.utf8))
        if looped.node(x.id)?.childIDs == [g.id] {
            #expect(looped.symbolsReachable(from: a.id) == [b.id])
            #expect(!looped.validate().isEmpty)
        } else {
            Issue.record("could not build the looped document")
        }
    }
}

private extension ValidationIssue {
    var symbol: SymbolID { if case .symbolCycle(let s) = self { s } else { SymbolID() } }
}
