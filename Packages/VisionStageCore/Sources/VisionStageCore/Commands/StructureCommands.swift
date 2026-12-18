import Foundation

// User-facing structural commands, built from the primitives through `CommandRecorder`, so their
// inverse is the primitives' inverses in reverse order and restores the document exactly.

/// Adds one new node. (Alias of the primitive; kept as the name the UI uses.)
public typealias AddNodeCommand = InsertNodeCommand

/// Deletes nodes with their descendants.
///
/// References that would dangle are cleared first: a fixture's `focusPointID` pointing at a deleted
/// focus point, and a fixture's `multipatchParentID` pointing at a deleted fixture. Undo puts the
/// nodes back and restores those references exactly.
public struct DeleteNodesCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    public var actionName: String

    public init(_ nodeIDs: [NodeID], actionName: String = "Delete") {
        self.nodeIDs = nodeIDs; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard !nodeIDs.isEmpty else { throw CommandError.emptySelection }
        for id in nodeIDs where !document.contains(id) { throw DocumentError.unknownNode(id) }
        let roots = document.topmostNodes(nodeIDs)
        let deleted = Set(roots.flatMap { document.subtreeIDs(of: $0) })

        return try CommandRecorder.run(actionName, on: &document) { doc, recorder in
            // 1. Clear references into the deleted set from nodes that stay.
            let referencing = doc.nodes.filter { node in
                guard !deleted.contains(node.id), let f = node.kind.fixture else { return false }
                return f.focusPointID.map(deleted.contains) == true || f.multipatchParentID.map(deleted.contains) == true
            }
            for node in referencing.sorted(by: { $0.id < $1.id }) {
                guard var fixture = node.kind.fixture else { continue }
                var touched = false
                if let fp = fixture.focusPointID, deleted.contains(fp) { fixture.focusPointID = nil; touched = true }
                if let mp = fixture.multipatchParentID, deleted.contains(mp) { fixture.multipatchParentID = nil; touched = true }
                guard touched else { continue }
                var updated = node
                updated.kind = .fixture(fixture)
                try recorder.apply(ReplaceNodeCommand(updated, actionName: actionName), to: &doc)
            }
            // 2. Remove the subtrees (undo re-inserts them in reverse order, restoring every index).
            for root in roots { try recorder.apply(RemoveSubtreeCommand(root, actionName: actionName), to: &doc) }
        }
    }
}

/// Moves nodes to a new parent, in the given order, starting at `index` (default: append).
/// With `keepingWorldTransform` (the default) each node's local transform is adjusted so it does
/// not move in the world, including layer elevation; otherwise the local transform is kept.
public struct MoveNodesCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    public var parent: NodeParent
    public var index: Int?
    public var keepingWorldTransform: Bool
    public var actionName: String

    public init(_ nodeIDs: [NodeID], to parent: NodeParent, at index: Int? = nil, keepingWorldTransform: Bool = true,
                actionName: String = "Move") {
        self.nodeIDs = nodeIDs; self.parent = parent; self.index = index
        self.keepingWorldTransform = keepingWorldTransform; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard !nodeIDs.isEmpty else { throw CommandError.emptySelection }
        return try CommandRecorder.run(actionName, on: &document) { doc, recorder in
            for (i, id) in nodeIDs.enumerated() {
                try doc.move(id, to: parent, at: index.map { $0 + i }, keepingWorld: keepingWorldTransform,
                             actionName: actionName, recorder: &recorder)
            }
        }
    }
}

/// Puts nodes into a new group node.
///
/// The group goes under the nodes' nearest common parent, at the position of the first of them
/// (in document order), with an identity transform and the first node's layer. The nodes keep
/// their document order inside the group and do not move in the world.
public struct GroupCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    /// Chosen when the command is created, so redo recreates the same group.
    public var groupID: NodeID
    public var groupName: String
    public var actionName: String

    public init(_ nodeIDs: [NodeID], groupID: NodeID = NodeID(), groupName: String = "Group", actionName: String = "Group") {
        self.nodeIDs = nodeIDs; self.groupID = groupID; self.groupName = groupName; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard !nodeIDs.isEmpty else { throw CommandError.emptySelection }
        for id in nodeIDs where !document.contains(id) { throw DocumentError.unknownNode(id) }
        let members = document.topmostNodes(nodeIDs)
        let containers = Set(members.compactMap { document.container(of: $0) })
        guard containers.count == 1, let container = containers.first else { throw CommandError.mixedContainers }

        let ordered = document.inDocumentOrder(members, container: container)
        let first = ordered[0]
        let parent = document.nearestCommonParent(of: ordered, container: container)
        // Position: where the first member (or its ancestor directly under `parent`) is now.
        let anchor = ([first] + document.ancestorIDs(of: first)).first { document.node($0)?.parent == parent } ?? first
        let index = document.childIDs(of: parent)?.firstIndex(of: anchor) ?? 0
        let layer: LayerID? = container == .scene ? document.node(first)?.layerID : nil
        let group = StageNode(id: groupID, name: groupName, kind: .group, layerID: layer)

        return try CommandRecorder.run(actionName, on: &document) { doc, recorder in
            try recorder.apply(InsertNodeCommand(group, into: parent, at: index, actionName: actionName), to: &doc)
            for (i, id) in ordered.enumerated() {
                try doc.move(id, to: .node(groupID), at: i, keepingWorld: true, actionName: actionName, recorder: &recorder)
            }
        }
    }
}

/// Dissolves group nodes: their children move to the group's parent, at the group's position and
/// in order, without moving in the world; then the empty group is removed.
public struct UngroupCommand: DocumentCommand {
    public var groupIDs: [NodeID]
    public var actionName: String

    public init(_ groupIDs: [NodeID], actionName: String = "Ungroup") {
        var seen = Set<NodeID>()
        self.groupIDs = groupIDs.filter { seen.insert($0).inserted }; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard !groupIDs.isEmpty else { throw CommandError.emptySelection }
        for id in groupIDs {
            guard let node = document.node(id) else { throw DocumentError.unknownNode(id) }
            guard node.kind == .group else { throw CommandError.notAGroup(id) }
        }
        return try CommandRecorder.run(actionName, on: &document) { doc, recorder in
            for groupID in groupIDs {
                guard let group = doc.node(groupID) else { throw DocumentError.unknownNode(groupID) }
                let parent = group.parent
                let groupIndex = doc.childIDs(of: parent)?.firstIndex(of: groupID) ?? 0
                for (i, child) in group.childIDs.enumerated() {
                    try doc.move(child, to: parent, at: groupIndex + 1 + i, keepingWorld: true, actionName: actionName, recorder: &recorder)
                }
                try recorder.apply(RemoveSubtreeCommand(groupID, actionName: actionName), to: &doc)
            }
        }
    }
}

// MARK: - Helpers

extension StageDocument {
    /// The given nodes without duplicates and without nodes whose ancestor is also given, in input order.
    func topmostNodes(_ ids: [NodeID]) -> [NodeID] {
        let set = Set(ids)
        var seen = Set<NodeID>()
        return ids.filter { id in
            seen.insert(id).inserted && !ancestorIDs(of: id).contains(where: set.contains)
        }
    }

    /// Sorts nodes of one container by pre-order position.
    func inDocumentOrder(_ ids: [NodeID], container: NodeParent) -> [NodeID] {
        let roots: [NodeID] = childIDs(of: container) ?? []
        var rank: [NodeID: Int] = [:]
        var counter = 0
        for root in roots {
            for id in subtreeIDs(of: root) { rank[id] = counter; counter += 1 }
        }
        return ids.sorted { (rank[$0] ?? .max, $0) < (rank[$1] ?? .max, $1) }
    }

    /// The deepest parent position (a node, or the container) that contains all the given nodes.
    func nearestCommonParent(of ids: [NodeID], container: NodeParent) -> NodeParent {
        guard let first = ids.first, let firstNode = node(first) else { return container }
        var candidates: [NodeParent] = [firstNode.parent]
        candidates += ancestorIDs(of: first).dropFirst().map(NodeParent.node)
        if candidates.last != container { candidates.append(container) }
        let others = ids.dropFirst().map { Set(ancestorIDs(of: $0)) }
        for candidate in candidates {
            guard case .node(let p) = candidate else { return candidate }
            if others.allSatisfy({ $0.contains(p) }) { return candidate }
        }
        return container
    }

    /// The frame a node's local transform is relative to when it sits under `parent`
    /// (for a scene root: its own layer's elevation).
    func parentFrame(_ parent: NodeParent, nodeLayer: LayerID?) -> StageTransform {
        switch parent {
        case .node(let id): return worldTransform(of: id) ?? .identity
        case .symbol: return .identity
        case .scene:
            let elevation = nodeLayer.flatMap { layer($0) }?.elevation ?? 0
            return elevation == 0 ? .identity : StageTransform(translation: SIMD3(0, 0, elevation))
        }
    }

    /// Moves a node through the recorder and, if asked, adjusts its local transform so its world
    /// transform is unchanged. When the old and new frames are equal the transform is left as is
    /// (no rounding).
    mutating func move(_ id: NodeID, to parent: NodeParent, at index: Int?, keepingWorld: Bool, actionName: String,
                       recorder: inout CommandRecorder) throws {
        guard let node = node(id) else { throw DocumentError.unknownNode(id) }
        let oldFrame = parentFrame(node.parent, nodeLayer: node.layerID)
        try recorder.apply(MoveNodeCommand(id, to: parent, at: index, actionName: actionName), to: &self)
        guard keepingWorld else { return }
        let newFrame = parentFrame(parent, nodeLayer: node.layerID)
        guard newFrame != oldFrame else { return }
        let local = newFrame.inverse * (oldFrame * node.transform)
        try recorder.apply(SetTransformsCommand.setTransform(local, of: id, actionName: actionName), to: &self)
    }
}
