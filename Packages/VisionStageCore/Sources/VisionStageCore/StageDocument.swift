import Foundation

/// The VisionStage document: a value type holding everything that is saved.
///
/// - Coordinates are metres, right-handed, Z up (``ModelSpace``); ``units`` is display only.
/// - Nodes are stored flat in ``nodes`` (O(1) by ID). The scene tree is ``sceneRootIDs`` plus each
///   node's `childIDs`; symbol content hangs under ``SymbolDefinition/rootNodeIDs``.
/// - The tree is changed only through the structural methods below, which keep `parent` and
///   `childIDs` consistent and return what is needed to invert the change (F-04).
/// - Other tables (layers, classes, materials …) are plain public properties; dangling references
///   are reported by ``validate()``.
/// - Meshes are a separate table so the file format can store them outside the JSON (F-03).
public struct StageDocument: Sendable, Equatable, Codable {
    public var info: DocumentInfo
    public var units: DocumentUnits
    /// Design layers in stacking order (first = bottom).
    public var layers: [DesignLayer]
    public var classes: IDTable<StageClass>
    public var materials: IDTable<StageMaterial>
    public var meshes: IDTable<StageMesh>
    public var recordFormats: IDTable<RecordFormat>
    public var hangingPositions: IDTable<HangingPosition>
    /// GDTF fixture types used by fixtures in this document.
    public var fixtureTypes: IDTable<GDTFFixtureType>
    /// Opaque document-level data from other formats (e.g. MVR scene `UserData`).
    public var foreignData: [String: String]
    /// Looks and the cue list (card L3-01); nil when the document has none, so documents without
    /// looks encode exactly as before. Read and write through ``lightingProgram``.
    public var lighting: LightingProgram?
    /// Saved views and option layouts for client presentations (P3-02); nil when there are none,
    /// so documents without them encode exactly as before. Read it through ``presentationSetup``.
    public var presentation: PresentationSetup?
    /// Sheets with viewports and title blocks, for PDF plots (D3-01); nil when there are none, so
    /// documents without them encode exactly as before. Read it through ``sheetSet``.
    public var sheets: SheetSet?

    public private(set) var nodes: IDTable<StageNode>
    public private(set) var sceneRootIDs: [NodeID]
    public private(set) var symbols: IDTable<SymbolDefinition>

    /// An empty document containing only the built-in "None" class.
    public init(info: DocumentInfo = DocumentInfo(), units: DocumentUnits = DocumentUnits()) {
        self.info = info
        self.units = units
        self.layers = []
        self.classes = IDTable([StageClass.none])
        self.materials = IDTable()
        self.meshes = IDTable()
        self.recordFormats = IDTable()
        self.hangingPositions = IDTable()
        self.fixtureTypes = IDTable()
        self.foreignData = [:]
        self.lighting = nil
        self.presentation = nil
        self.sheets = nil
        self.nodes = IDTable()
        self.sceneRootIDs = []
        self.symbols = IDTable()
    }

    // MARK: - Node access

    public func node(_ id: NodeID) -> StageNode? { nodes[id] }
    public func contains(_ id: NodeID) -> Bool { nodes.contains(id) }
    public var nodeCount: Int { nodes.count }

    /// The ordered children of a parent, or nil if the parent does not exist.
    public func childIDs(of parent: NodeParent) -> [NodeID]? {
        switch parent {
        case .scene: sceneRootIDs
        case .symbol(let id): symbols[id]?.rootNodeIDs
        case .node(let id): nodes[id]?.childIDs
        }
    }

    // MARK: - Structural edits

    /// Inserts a new node (without children) under `parent` at `index` (default: last).
    /// The node keeps its ID; inserting an ID that already exists throws, it never duplicates.
    public mutating func insert(_ node: StageNode, into parent: NodeParent = .scene, at index: Int? = nil) throws {
        guard !nodes.contains(node.id) else { throw DocumentError.duplicateNodeID(node.id) }
        // Only the count is read here: holding the sibling array across `modifyChildIDs` would
        // give it a second owner and make the insert copy the whole list.
        guard let count = childCount(of: parent) else { throw DocumentError.unknownParent(parent) }
        let index = index ?? count
        guard (0...count).contains(index) else { throw DocumentError.indexOutOfRange(index) }
        if case .symbol(let symbolID)? = rootContainer(of: parent) {
            try checkNoSymbolCycle(references: Self.symbolReferences(of: node.kind), into: symbolID)
        }
        var node = node
        node.parent = parent
        node.childIDs = []
        nodes.upsert(node)
        modifyChildIDs(of: parent) { $0.insert(node.id, at: index) }
    }

    /// Inserts a node and returns its ID; convenience for building documents.
    @discardableResult
    public mutating func add(_ node: StageNode, under parent: NodeID? = nil) throws -> NodeID {
        try insert(node, into: parent.map(NodeParent.node) ?? .scene)
        return node.id
    }

    /// Removes a node and all its descendants. Returns them so ``insertSubtree(_:)`` can restore them.
    @discardableResult
    public mutating func removeNode(_ id: NodeID) throws -> NodeSubtree {
        guard let node = nodes[id] else { throw DocumentError.unknownNode(id) }
        let ids = subtreeIDs(of: id)
        let removed = ids.compactMap { nodes[$0] }
        for nodeID in ids { nodes.remove(nodeID) }
        let index = modifyChildIDs(of: node.parent) { Self.removeChild(id, from: &$0) } ?? nil
        return NodeSubtree(rootID: id, parent: node.parent, index: index ?? 0, nodes: removed)
    }

    /// Puts back a subtree returned by ``removeNode(_:)`` at its recorded parent and index.
    public mutating func insertSubtree(_ subtree: NodeSubtree) throws {
        for node in subtree.nodes where nodes.contains(node.id) { throw DocumentError.duplicateNodeID(node.id) }
        guard let count = childCount(of: subtree.parent) else { throw DocumentError.unknownParent(subtree.parent) }
        guard (0...count).contains(subtree.index) else { throw DocumentError.indexOutOfRange(subtree.index) }
        guard subtree.nodes.contains(where: { $0.id == subtree.rootID }) else { throw DocumentError.unknownNode(subtree.rootID) }
        if case .symbol(let symbolID)? = rootContainer(of: subtree.parent) {
            let refs = subtree.nodes.reduce(into: Set<SymbolID>()) { $0.formUnion(Self.symbolReferences(of: $1.kind)) }
            try checkNoSymbolCycle(references: refs, into: symbolID)
        }
        for var node in subtree.nodes {
            if node.id == subtree.rootID { node.parent = subtree.parent }
            nodes.upsert(node)
        }
        modifyChildIDs(of: subtree.parent) { $0.insert(subtree.rootID, at: subtree.index) }
    }

    /// Moves a node (with its subtree) to a new parent. `index` is the position in the destination's
    /// child list after the node has been taken out (default: last). Returns the old place for undo.
    /// The local transform is kept as is; callers that want to keep the world position must adjust it.
    @discardableResult
    public mutating func moveNode(_ id: NodeID, to parent: NodeParent, at index: Int? = nil) throws -> (parent: NodeParent, index: Int) {
        guard let node = nodes[id] else { throw DocumentError.unknownNode(id) }
        guard var count = childCount(of: parent) else { throw DocumentError.unknownParent(parent) }
        if case .node(let target) = parent {
            if target == id || isAncestor(id, of: target) { throw DocumentError.wouldCreateCycle(id) }
        }
        if case .symbol(let symbolID)? = rootContainer(of: parent) {
            let refs = subtreeIDs(of: id).reduce(into: Set<SymbolID>()) { set, nid in
                if let n = nodes[nid] { set.formUnion(Self.symbolReferences(of: n.kind)) }
            }
            try checkNoSymbolCycle(references: refs, into: symbolID)
        }
        let oldParent = node.parent
        // Moving within the same parent: the index counts positions after the node is taken out.
        if oldParent == parent, childIDs(of: parent)?.lastIndex(of: id) != nil { count -= 1 }
        let index = index ?? count
        guard (0...count).contains(index) else { throw DocumentError.indexOutOfRange(index) }

        let oldIndex = modifyChildIDs(of: oldParent) { Self.removeChild(id, from: &$0) } ?? nil
        modifyChildIDs(of: parent) { $0.insert(id, at: index) }
        nodes.modify(id) { $0.parent = parent }
        return (oldParent, oldIndex ?? 0)
    }

    /// Edits a node's own properties. `id`, `parent` and `childIDs` cannot be changed here
    /// (use the structural methods). Changing the ID throws; tree links are restored.
    public mutating func updateNode(_ id: NodeID, _ body: (inout StageNode) throws -> Void) throws {
        guard let original = nodes[id] else { throw DocumentError.unknownNode(id) }
        var node = original
        try body(&node)
        guard node.id == id else { throw DocumentError.cannotChangeNodeID(id) }
        node.parent = original.parent
        node.childIDs = original.childIDs
        if node.kind != original.kind, case .symbol(let symbolID)? = rootContainer(of: original.parent) {
            // Only references the edit adds can create a cycle; checking the kept ones would walk
            // their symbols' whole content on every edit.
            let added = Self.symbolReferences(of: node.kind).subtracting(Self.symbolReferences(of: original.kind))
            try checkNoSymbolCycle(references: added, into: symbolID)
        }
        nodes.upsert(node)
    }

    /// Sets the layer of a node and, optionally, of all its descendants.
    public mutating func setLayer(_ layerID: LayerID?, of id: NodeID, includingDescendants: Bool = true) throws {
        guard nodes.contains(id) else { throw DocumentError.unknownNode(id) }
        for nid in includingDescendants ? subtreeIDs(of: id) : [id] { nodes.modify(nid) { $0.layerID = layerID } }
    }

    // MARK: - Symbols

    public mutating func addSymbol(_ definition: SymbolDefinition) throws {
        guard !symbols.contains(definition.id) else { throw DocumentError.duplicateSymbolID(definition.id) }
        var definition = definition
        definition.rootNodeIDs = []
        symbols.upsert(definition)
    }

    /// Edits a symbol's name and foreign data; its ID and content links are kept.
    public mutating func updateSymbol(_ id: SymbolID, _ body: (inout SymbolDefinition) throws -> Void) throws {
        guard let original = symbols[id] else { throw DocumentError.unknownSymbol(id) }
        var definition = original
        try body(&definition)
        definition.id = id
        definition.rootNodeIDs = original.rootNodeIDs
        symbols.upsert(definition)
    }

    /// Removes a symbol and its content. Throws ``DocumentError/symbolInUse(_:)`` while anything
    /// outside its own content still references it.
    @discardableResult
    public mutating func removeSymbol(_ id: SymbolID) throws -> RemovedSymbol {
        guard let definition = symbols[id] else { throw DocumentError.unknownSymbol(id) }
        let ownContent = Set(definition.rootNodeIDs.flatMap { subtreeIDs(of: $0) })
        for node in nodes where !ownContent.contains(node.id) && Self.symbolReferences(of: node.kind).contains(id) {
            throw DocumentError.symbolInUse(id)
        }
        var content: [NodeSubtree] = []
        for root in definition.rootNodeIDs.reversed() { content.append(try removeNode(root)) }
        content.reverse()
        symbols.remove(id)
        return RemovedSymbol(definition: definition, content: content)
    }

    /// Restores a symbol returned by ``removeSymbol(_:)``.
    public mutating func restoreSymbol(_ removed: RemovedSymbol) throws {
        try addSymbol(removed.definition)
        for subtree in removed.content { try insertSubtree(subtree) }
    }

    // MARK: - Internals

    /// The number of children of a parent, or nil if the parent does not exist.
    func childCount(of parent: NodeParent) -> Int? {
        switch parent {
        case .scene: sceneRootIDs.count
        case .symbol(let id): symbols[id]?.rootNodeIDs.count
        case .node(let id): nodes[id]?.childIDs.count
        }
    }

    /// Edits a child list **in place** (no copy of the list, so appending is O(1) amortised).
    /// Returns the body's result, or nil if the parent does not exist.
    @discardableResult
    private mutating func modifyChildIDs<R>(of parent: NodeParent, _ body: (inout [NodeID]) -> R) -> R? {
        switch parent {
        case .scene: body(&sceneRootIDs)
        case .symbol(let id): symbols.modify(id) { body(&$0.rootNodeIDs) }
        case .node(let id): nodes.modify(id) { body(&$0.childIDs) }
        }
    }

    /// Moves `id` to the end of `ancestor`'s children with a new local transform, without
    /// ``moveNode(_:to:at:)``'s checks: the caller (``flattenDeepNesting()``) guarantees `ancestor`
    /// is an ancestor of `id`, so no cycle or symbol loop can result. O(1) for a node that is the
    /// last child of its parent.
    mutating func reparentForRepair(_ id: NodeID, under ancestor: NodeID, transform: StageTransform) {
        guard let node = nodes[id], nodes.contains(ancestor) else { return }
        modifyChildIDs(of: node.parent) { _ = Self.removeChild(id, from: &$0) }
        modifyChildIDs(of: .node(ancestor)) { $0.append(id) }
        nodes.modify(id) { $0.parent = .node(ancestor); $0.transform = transform }
    }

    /// Takes `id` out of a child list and returns its index, or nil if it is not listed.
    ///
    /// The structural methods list each child exactly once, so the search runs from the end and
    /// stops at the entry: removing the last child (as undoing an append does) costs O(1), not a
    /// scan of the whole list. A list read from a broken file that names a child twice
    /// (``ValidationIssue/duplicateChildEntry(parent:child:)``) loses only the last entry.
    static func removeChild(_ id: NodeID, from list: inout [NodeID]) -> Int? {
        var index = list.endIndex
        var examined = 0
        defer { WorkProbe.count(examined) }
        while index > list.startIndex {
            index -= 1
            examined += 1
            if list[index] == id {
                list.remove(at: index)
                return index
            }
        }
        return nil
    }

    /// The top-level container (`.scene` or `.symbol`) of a parent position, or nil if unknown.
    func rootContainer(of parent: NodeParent) -> NodeParent? {
        var current = parent
        var guardCount = nodes.count + 1
        while case .node(let id) = current {
            guard let n = nodes[id], guardCount > 0 else { return nil }
            current = n.parent
            guardCount -= 1
        }
        return current
    }

    /// Symbols a node kind references directly (instances and inline symbol items).
    static func symbolReferences(of kind: NodeKind) -> Set<SymbolID> {
        var refs = Set<SymbolID>()
        forEachSymbolReference(of: kind) { refs.insert($0) }
        return refs
    }

    /// Calls `body` for each symbol a node kind references directly (possibly more than once),
    /// without building a set.
    static func forEachSymbolReference(of kind: NodeKind, _ body: (SymbolID) -> Void) {
        if case .symbolInstance(let s) = kind { body(s.symbolID) }
        for item in kind.geometryItems { if case .symbol(let s) = item.source { body(s) } }
    }

    /// Calls `body` for the symbols referenced by a symbol's content (each node visited once;
    /// `body` may see a symbol more than once). `seen` and `stack` are scratch storage, passed in
    /// so repeated calls reuse their buffers.
    func forEachContentReference(of definition: SymbolDefinition, seen: inout Set<NodeID>, stack: inout [NodeID],
                                 _ body: (SymbolID) -> Void) {
        // Fast path without a visited set: content built by the structural methods is a tree, so
        // the walk visits at most `nodes.count` nodes. Only a broken file (a child listed twice or
        // a loop in child lists) can exceed that; then walk again with the visited set.
        var budget = nodes.count
        var found: [SymbolID] = []
        stack.removeAll(keepingCapacity: true)
        stack.append(contentsOf: definition.rootNodeIDs)
        while budget > 0, let id = stack.popLast() {
            budget -= 1
            guard let node = nodes[id] else { continue }
            Self.forEachSymbolReference(of: node.kind) { found.append($0) }
            stack.append(contentsOf: node.childIDs)
        }
        if stack.isEmpty {
            found.forEach(body)
            return
        }
        seen.removeAll(keepingCapacity: true)
        stack.removeAll(keepingCapacity: true)
        stack.append(contentsOf: definition.rootNodeIDs)
        while let id = stack.popLast() {
            guard seen.insert(id).inserted, let node = nodes[id] else { continue }
            Self.forEachSymbolReference(of: node.kind, body)
            stack.append(contentsOf: node.childIDs)
        }
    }

    /// All symbols reachable from `symbol` through its content (excluding itself unless recursive).
    func symbolsReachable(from symbol: SymbolID) -> Set<SymbolID> {
        var visited = Set<SymbolID>()
        var symbolStack = [symbol]
        var seen = Set<NodeID>(), stack: [NodeID] = []
        while let s = symbolStack.popLast() {
            guard let def = symbols[s] else { continue }
            forEachContentReference(of: def, seen: &seen, stack: &stack) { ref in
                if visited.insert(ref).inserted { symbolStack.append(ref) }
            }
        }
        return visited
    }

    private func checkNoSymbolCycle(references: Set<SymbolID>, into symbol: SymbolID) throws {
        for ref in references where ref == symbol || symbolsReachable(from: ref).contains(symbol) {
            throw DocumentError.symbolCycle(symbol)
        }
    }
}

/// Counts work in structural edits for complexity tests, per task, so parallel tests do not mix.
/// Off (nil) outside tests; reading it costs one task-local lookup.
enum WorkProbe {
    final class Counter: @unchecked Sendable { var childEntriesExamined = 0 }
    @TaskLocal static var counter: Counter?

    /// Records child-list entries examined while looking for a child to remove.
    static func count(_ examined: Int) { counter?.childEntriesExamined += examined }
}
