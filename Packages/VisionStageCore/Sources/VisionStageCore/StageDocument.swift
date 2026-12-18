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
        guard let siblings = childIDs(of: parent) else { throw DocumentError.unknownParent(parent) }
        let index = index ?? siblings.count
        guard (0...siblings.count).contains(index) else { throw DocumentError.indexOutOfRange(index) }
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
        let index = childIDs(of: node.parent)?.firstIndex(of: id) ?? 0
        let ids = subtreeIDs(of: id)
        let removed = ids.compactMap { nodes[$0] }
        for nodeID in ids { nodes.remove(nodeID) }
        modifyChildIDs(of: node.parent) { $0.removeAll { $0 == id } }
        return NodeSubtree(rootID: id, parent: node.parent, index: index, nodes: removed)
    }

    /// Puts back a subtree returned by ``removeNode(_:)`` at its recorded parent and index.
    public mutating func insertSubtree(_ subtree: NodeSubtree) throws {
        for node in subtree.nodes where nodes.contains(node.id) { throw DocumentError.duplicateNodeID(node.id) }
        guard let siblings = childIDs(of: subtree.parent) else { throw DocumentError.unknownParent(subtree.parent) }
        guard (0...siblings.count).contains(subtree.index) else { throw DocumentError.indexOutOfRange(subtree.index) }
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
        guard childIDs(of: parent) != nil else { throw DocumentError.unknownParent(parent) }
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
        let oldIndex = childIDs(of: oldParent)?.firstIndex(of: id) ?? 0
        var destination = childIDs(of: parent) ?? []
        if oldParent == parent { destination.removeAll { $0 == id } }
        let index = index ?? destination.count
        guard (0...destination.count).contains(index) else { throw DocumentError.indexOutOfRange(index) }

        modifyChildIDs(of: oldParent) { $0.removeAll { $0 == id } }
        modifyChildIDs(of: parent) { $0.insert(id, at: index) }
        nodes[id]?.parent = parent
        return (oldParent, oldIndex)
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
            try checkNoSymbolCycle(references: Self.symbolReferences(of: node.kind), into: symbolID)
        }
        nodes.upsert(node)
    }

    /// Sets the layer of a node and, optionally, of all its descendants.
    public mutating func setLayer(_ layerID: LayerID?, of id: NodeID, includingDescendants: Bool = true) throws {
        guard nodes.contains(id) else { throw DocumentError.unknownNode(id) }
        for nid in includingDescendants ? subtreeIDs(of: id) : [id] { nodes[nid]?.layerID = layerID }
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
        for root in definition.rootNodeIDs.reversed() { content.insert(try removeNode(root), at: 0) }
        symbols.remove(id)
        return RemovedSymbol(definition: definition, content: content)
    }

    /// Restores a symbol returned by ``removeSymbol(_:)``.
    public mutating func restoreSymbol(_ removed: RemovedSymbol) throws {
        try addSymbol(removed.definition)
        for subtree in removed.content { try insertSubtree(subtree) }
    }

    // MARK: - Internals

    private mutating func modifyChildIDs(of parent: NodeParent, _ body: (inout [NodeID]) -> Void) {
        switch parent {
        case .scene: body(&sceneRootIDs)
        case .symbol(let id): if var s = symbols[id] { body(&s.rootNodeIDs); symbols.upsert(s) }
        case .node(let id): if var n = nodes[id] { body(&n.childIDs); nodes.upsert(n) }
        }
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
        if case .symbolInstance(let s) = kind { refs.insert(s.symbolID) }
        for item in kind.geometryItems { if case .symbol(let s) = item.source { refs.insert(s) } }
        return refs
    }

    /// All symbols reachable from `symbol` through its content (excluding itself unless recursive).
    func symbolsReachable(from symbol: SymbolID) -> Set<SymbolID> {
        var visited = Set<SymbolID>()
        var stack = [symbol]
        while let s = stack.popLast() {
            guard let def = symbols[s] else { continue }
            for root in def.rootNodeIDs {
                for nid in subtreeIDs(of: root) {
                    guard let n = nodes[nid] else { continue }
                    for ref in Self.symbolReferences(of: n.kind) where visited.insert(ref).inserted { stack.append(ref) }
                }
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
