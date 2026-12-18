import Foundation

// Primitive node commands. Each one maps onto one F-02 editing method and builds its inverse from
// that method's return value (`removeNode` → `insertSubtree`, `moveNode` → old parent and index).

// MARK: - Insert and remove

/// Inserts a new node (without children) under `parent` at `index` (default: last).
public struct InsertNodeCommand: DocumentCommand {
    public var node: StageNode
    public var parent: NodeParent
    public var index: Int?
    public var actionName: String

    public init(_ node: StageNode, into parent: NodeParent = .scene, at index: Int? = nil, actionName: String = "Add") {
        self.node = node; self.parent = parent; self.index = index; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        try document.insert(node, into: parent, at: index)
        var change = DocumentChange(added: [node.id])
        change.noteChildListChanged(of: parent)
        return AppliedCommand(inverse: RemoveSubtreeCommand(node.id, actionName: actionName), change: change)
    }
}

/// Puts back a whole subtree (as returned by `StageDocument.removeNode`) at its recorded place.
/// Also usable for paste or duplicate, with a subtree built with fresh IDs.
public struct InsertSubtreeCommand: DocumentCommand {
    public var subtree: NodeSubtree
    public var actionName: String

    public init(_ subtree: NodeSubtree, actionName: String = "Add") {
        self.subtree = subtree; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        try document.insertSubtree(subtree)
        var change = DocumentChange(added: Set(subtree.nodes.map(\.id)))
        change.noteChildListChanged(of: subtree.parent)
        return AppliedCommand(inverse: RemoveSubtreeCommand(subtree.rootID, actionName: actionName), change: change)
    }
}

/// Removes a node and its descendants. Does not touch references to them from elsewhere; use
/// ``DeleteNodesCommand`` for a user-facing delete.
public struct RemoveSubtreeCommand: DocumentCommand {
    public var nodeID: NodeID
    public var actionName: String

    public init(_ nodeID: NodeID, actionName: String = "Delete") {
        self.nodeID = nodeID; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        let removed = try document.removeNode(nodeID)
        var change = DocumentChange(removed: Set(removed.nodes.map(\.id)))
        change.noteChildListChanged(of: removed.parent)
        return AppliedCommand(inverse: InsertSubtreeCommand(removed, actionName: actionName), change: change)
    }
}

// MARK: - Move

/// Moves a node (with its subtree) to `parent` at `index` (the position after the node has been
/// taken out; default: last). The local transform is kept; see ``MoveNodesCommand`` to keep the
/// world position instead.
public struct MoveNodeCommand: DocumentCommand {
    public var nodeID: NodeID
    public var parent: NodeParent
    public var index: Int?
    public var actionName: String

    public init(_ nodeID: NodeID, to parent: NodeParent, at index: Int? = nil, actionName: String = "Move") {
        self.nodeID = nodeID; self.parent = parent; self.index = index; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        let old = try document.moveNode(nodeID, to: parent, at: index)
        var change = DocumentChange(changed: [nodeID])
        change.noteChildListChanged(of: old.parent)
        change.noteChildListChanged(of: parent)
        return AppliedCommand(inverse: MoveNodeCommand(nodeID, to: old.parent, at: old.index, actionName: actionName), change: change)
    }
}

// MARK: - Node properties

/// A settable property of a node, used by ``SetNodeValuesCommand``. Getters and setters may throw
/// (for example, a parameter of a node that is not parametric).
public struct NodeProperty<Value: Sendable>: Sendable {
    /// Identifies the property; two commands coalesce only if their property names are equal.
    public let name: String
    public let get: @Sendable (StageNode) throws -> Value
    public let set: @Sendable (inout StageNode, Value) throws -> Void

    public init(name: String, get: @escaping @Sendable (StageNode) throws -> Value,
                set: @escaping @Sendable (inout StageNode, Value) throws -> Void) {
        self.name = name; self.get = get; self.set = set
    }
}

extension NodeProperty where Value == StageTransform {
    public static var transform: Self { Self(name: "transform", get: { $0.transform }, set: { $0.transform = $1 }) }
}

extension NodeProperty where Value == LayerID? {
    public static var layer: Self { Self(name: "layer", get: { $0.layerID }, set: { $0.layerID = $1 }) }
}

extension NodeProperty where Value == ClassID {
    public static var nodeClass: Self { Self(name: "class", get: { $0.classID }, set: { $0.classID = $1 }) }
}

extension NodeProperty where Value == String {
    public static var name: Self { Self(name: "name", get: { $0.name }, set: { $0.name = $1 }) }
}

extension NodeProperty where Value == Bool {
    public static var isVisible: Self { Self(name: "isVisible", get: { $0.isVisible }, set: { $0.isVisible = $1 }) }
    public static var isLocked: Self { Self(name: "isLocked", get: { $0.isLocked }, set: { $0.isLocked = $1 }) }
}

extension NodeProperty where Value == PropertyValue? {
    /// A parameter of a parametric object; nil removes it. Throws for other kinds of node.
    public static func parameter(_ key: String) -> Self {
        Self(name: "parameter.\(key)", get: { node in
            guard let p = node.kind.parametric else { throw CommandError.notParametric(node.id) }
            return p.parameters[key]
        }, set: { node, value in
            guard var p = node.kind.parametric else { throw CommandError.notParametric(node.id) }
            p.parameters[key] = value
            node.kind = .parametric(p)
        })
    }

    /// A record field value; nil clears it.
    public static func recordValue(format: RecordFormatID, field: String) -> Self {
        Self(name: "record.\(format).\(field)", get: { $0.recordValue(format: format, field: field) },
             set: { $0.setRecordValue($1, format: format, field: field) })
    }
}

/// Sets one property on several nodes, each to its own value. Its inverse is the same command
/// with the old values, so it restores nodes whose values differed. Coalesces with a later
/// command on the same property (the later value wins), which is how drags become one undo step.
public struct SetNodeValuesCommand<Value: Sendable>: CoalescibleCommand {
    public var property: NodeProperty<Value>
    public var values: [NodeID: Value]
    public var actionName: String

    public init(_ property: NodeProperty<Value>, values: [NodeID: Value], actionName: String) {
        self.property = property; self.values = values; self.actionName = actionName
    }

    public init(_ property: NodeProperty<Value>, _ value: Value, of nodeIDs: some Sequence<NodeID>, actionName: String) {
        self.init(property, values: Dictionary(nodeIDs.map { ($0, value) }, uniquingKeysWith: { a, _ in a }), actionName: actionName)
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        // Compute everything first, so a failure leaves the document untouched.
        var originals: [StageNode] = []
        var updated: [StageNode] = []
        var oldValues: [NodeID: Value] = [:]
        for (id, value) in values {
            guard let node = document.node(id) else { throw DocumentError.unknownNode(id) }
            oldValues[id] = try property.get(node)
            var copy = node
            try property.set(&copy, value)
            originals.append(node)
            updated.append(copy)
        }
        try document.replaceNodes(updated, rollingBackTo: originals)
        return AppliedCommand(inverse: SetNodeValuesCommand(property, values: oldValues, actionName: actionName),
                              change: DocumentChange(changed: Set(values.keys)))
    }

    public func coalesced(with next: any DocumentCommand) -> (any DocumentCommand)? {
        guard let next = next as? SetNodeValuesCommand<Value>, next.property.name == property.name else { return nil }
        return SetNodeValuesCommand(property, values: values.merging(next.values) { _, later in later }, actionName: actionName)
    }
}

public typealias SetTransformsCommand = SetNodeValuesCommand<StageTransform>

extension SetNodeValuesCommand where Value == StageTransform {
    public static func setTransforms(_ transforms: [NodeID: StageTransform], actionName: String = "Move") -> Self {
        Self(.transform, values: transforms, actionName: actionName)
    }
    public static func setTransform(_ transform: StageTransform, of id: NodeID, actionName: String = "Move") -> Self {
        Self(.transform, values: [id: transform], actionName: actionName)
    }
}

extension SetNodeValuesCommand where Value == ClassID {
    public static func setClass(_ classID: ClassID, of ids: some Sequence<NodeID>, actionName: String = "Set Class") -> Self {
        Self(.nodeClass, classID, of: ids, actionName: actionName)
    }
}

extension SetNodeValuesCommand where Value == PropertyValue? {
    public static func setParameter(_ key: String, to value: PropertyValue?, of ids: some Sequence<NodeID>,
                                    actionName: String? = nil) -> Self {
        Self(.parameter(key), value, of: ids, actionName: actionName ?? "Change \(key)")
    }
}

/// Puts nodes on a design layer, optionally with all their descendants (resolved when applied).
public struct SetLayerCommand: DocumentCommand {
    public var layerID: LayerID?
    public var nodeIDs: [NodeID]
    public var includingDescendants: Bool
    public var actionName: String

    public init(_ layerID: LayerID?, of nodeIDs: [NodeID], includingDescendants: Bool = true, actionName: String = "Set Layer") {
        self.layerID = layerID; self.nodeIDs = nodeIDs; self.includingDescendants = includingDescendants; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        var targets: [NodeID] = []
        for id in nodeIDs {
            guard document.contains(id) else { throw DocumentError.unknownNode(id) }
            targets += includingDescendants ? document.subtreeIDs(of: id) : [id]
        }
        return try SetNodeValuesCommand(.layer, layerID, of: targets, actionName: actionName).apply(to: &document)
    }
}

/// Replaces a node's own properties (everything except `id`, `parent` and `childIDs`).
public struct ReplaceNodeCommand: DocumentCommand {
    public var node: StageNode
    public var actionName: String

    public init(_ node: StageNode, actionName: String = "Edit") {
        self.node = node; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard let old = document.node(node.id) else { throw DocumentError.unknownNode(node.id) }
        try document.updateNode(node.id) { $0 = node }
        return AppliedCommand(inverse: ReplaceNodeCommand(old, actionName: actionName), change: DocumentChange(changed: [node.id]))
    }
}

/// Edits a node with a closure (inspector edits: name, fixture data, records …).
/// The closure runs once per apply; redo replays the closure, undo restores the old node.
public struct EditNodeCommand: DocumentCommand {
    public var nodeID: NodeID
    public var actionName: String
    public var body: @Sendable (inout StageNode) throws -> Void

    public init(_ nodeID: NodeID, actionName: String = "Edit", _ body: @escaping @Sendable (inout StageNode) throws -> Void) {
        self.nodeID = nodeID; self.actionName = actionName; self.body = body
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard let old = document.node(nodeID) else { throw DocumentError.unknownNode(nodeID) }
        try document.updateNode(nodeID, body)
        return AppliedCommand(inverse: ReplaceNodeCommand(old, actionName: actionName), change: DocumentChange(changed: [nodeID]))
    }
}

extension StageDocument {
    /// Writes several already-validated nodes; if one write fails, restores the ones already written.
    mutating func replaceNodes(_ nodes: [StageNode], rollingBackTo originals: [StageNode]) throws {
        for (i, node) in nodes.enumerated() {
            do {
                try updateNode(node.id) { $0 = node }
            } catch {
                for original in originals[..<i] { try? updateNode(original.id) { $0 = original } }
                throw error
            }
        }
    }
}
