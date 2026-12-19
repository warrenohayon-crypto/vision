import Foundation

/// Sets one node's kind and, in the same step, adds or replaces some document meshes and removes
/// others (card D4-01). The modeling tools use it to store a solid's new recipe together with its
/// newly evaluated mesh, and to drop the mesh it replaces. The meshes are computed when the command
/// is created (VisionStageGeometry evaluates them), so redo reproduces them exactly.
///
/// Meshes are removed first, then inserted, then the kind is set. The inverse puts back the old
/// kind, re-inserts every removed or overwritten mesh and removes the ones that were new.
/// Coalescible with a later command on the same node, so dragging a height is one undo step that
/// keeps neither the intermediate meshes nor their recipes.
public struct SetSolidCommand: CoalescibleCommand {
    public var nodeID: NodeID
    public var kind: NodeKind
    public var insertMeshes: [StageMesh]
    public var removeMeshIDs: [MeshID]
    public var actionName: String

    public init(_ nodeID: NodeID, kind: NodeKind, insertMeshes: [StageMesh] = [], removeMeshIDs: [MeshID] = [],
                actionName: String = "Edit Solid") {
        self.nodeID = nodeID; self.kind = kind; self.insertMeshes = insertMeshes
        self.removeMeshIDs = removeMeshIDs; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard let node = document.node(nodeID) else { throw DocumentError.unknownNode(nodeID) }
        let oldKind = node.kind
        var restore: [StageMesh] = []
        var restoreIDs = Set<MeshID>()
        var meshes = document.meshes
        for id in removeMeshIDs {
            if let old = meshes.remove(id), restoreIDs.insert(id).inserted { restore.append(old) }
        }
        var added: [MeshID] = []
        for mesh in insertMeshes {
            if let old = meshes.upsert(mesh) {
                if restoreIDs.insert(mesh.id).inserted { restore.append(old) }
            } else if !restoreIDs.contains(mesh.id) {
                added.append(mesh.id)
            }
        }
        try document.updateNode(nodeID) { $0.kind = kind }
        document.meshes = meshes
        let inverse = SetSolidCommand(nodeID, kind: oldKind, insertMeshes: restore, removeMeshIDs: added, actionName: actionName)
        let tables: DocumentTables = insertMeshes.isEmpty && removeMeshIDs.isEmpty ? [] : .meshes
        return AppliedCommand(inverse: inverse, change: DocumentChange(changed: [nodeID], tables: tables))
    }

    public func coalesced(with next: any DocumentCommand) -> (any DocumentCommand)? {
        guard let next = next as? SetSolidCommand, next.nodeID == nodeID else { return nil }
        // A mesh this command added and the next one removes was never there for the merged step.
        let nextRemoves = Set(next.removeMeshIDs)
        let ownInserts = Set(insertMeshes.map(\.id))
        let inserts = insertMeshes.filter { !nextRemoves.contains($0.id) } + next.insertMeshes
        let removes = removeMeshIDs + next.removeMeshIDs.filter { !ownInserts.contains($0) }
        return SetSolidCommand(nodeID, kind: next.kind, insertMeshes: inserts, removeMeshIDs: removes, actionName: actionName)
    }
}

/// Adds and removes document meshes (no node changes). Used in a ``CompositeCommand`` when a
/// modeling step creates or deletes nodes and their meshes together.
public struct UpdateMeshesCommand: DocumentCommand {
    public var insertMeshes: [StageMesh]
    public var removeMeshIDs: [MeshID]
    public var actionName: String

    public init(insert: [StageMesh] = [], remove: [MeshID] = [], actionName: String = "Edit") {
        insertMeshes = insert; removeMeshIDs = remove; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        var restore: [StageMesh] = []
        var restoreIDs = Set<MeshID>()
        var added: [MeshID] = []
        var meshes = document.meshes
        for id in removeMeshIDs {
            if let old = meshes.remove(id), restoreIDs.insert(id).inserted { restore.append(old) }
        }
        for mesh in insertMeshes {
            if let old = meshes.upsert(mesh) {
                if restoreIDs.insert(mesh.id).inserted { restore.append(old) }
            } else if !restoreIDs.contains(mesh.id) {
                added.append(mesh.id)
            }
        }
        document.meshes = meshes
        return AppliedCommand(inverse: UpdateMeshesCommand(insert: restore, remove: added, actionName: actionName),
                              change: DocumentChange(tables: .meshes))
    }
}

extension StageDocument {
    /// Every mesh some node or solid recipe uses (scene and symbol content). The modeling tools
    /// check it before removing a mesh a solid no longer needs, since meshes can be shared.
    public func referencedMeshIDs(excludingNode excluded: NodeID? = nil) -> Set<MeshID> {
        var ids = Set<MeshID>()
        for node in nodes where node.id != excluded {
            for item in node.kind.geometryItems { if case .mesh(let ref) = item.source { ids.insert(ref.meshID) } }
            for ref in node.kind.solid?.meshReferences ?? [] { ids.insert(ref.meshID) }
        }
        return ids
    }
}
