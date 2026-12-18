import Foundation

/// A problem found by ``StageDocument/validate()``. Importers and the file reader (F-03) use this
/// to report broken input; a document built only through the structural methods has no
/// tree issues, but may still have dangling references after table edits.
public enum ValidationIssue: Sendable, Equatable, Hashable {
    // Tree
    case brokenParentLink(NodeID)
    case missingChild(parent: NodeParent, child: NodeID)
    case duplicateChildEntry(parent: NodeParent, child: NodeID)
    case unreachableNode(NodeID)
    // References
    case missingLayer(NodeID)
    case unknownLayer(NodeID, LayerID)
    case layerDiffersFromParent(NodeID)
    case unknownClass(NodeID, ClassID)
    case unknownSymbol(NodeID, SymbolID)
    case unknownMesh(NodeID, MeshID)
    case unknownMaterial(NodeID, MaterialID)
    case unknownFixtureType(NodeID, FixtureTypeID)
    case unknownHangingPosition(NodeID, HangingPositionID)
    case invalidFocusPoint(NodeID, NodeID)
    case invalidMultipatchParent(NodeID, NodeID)
    case invalidDMXAddress(NodeID, DMXAddress)
    case unknownRecordFormat(NodeID, RecordFormatID)
    case unknownClassMaterial(ClassID, MaterialID)
    // Tables
    case symbolCycle(SymbolID)
    case duplicateLayerID(LayerID)
    case missingNoneClass
    case invalidMesh(MeshID, String)
}

extension StageDocument {
    /// Checks tree consistency and every cross-reference. Empty means valid.
    public func validate() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        // Tables
        if classes[StageClass.noneID] == nil { issues.append(.missingNoneClass) }
        var seenLayers = Set<LayerID>()
        for layer in layers where !seenLayers.insert(layer.id).inserted { issues.append(.duplicateLayerID(layer.id)) }
        for mesh in meshes.sortedByID { for problem in mesh.dataIssues { issues.append(.invalidMesh(mesh.id, problem)) } }
        for cls in classes.sortedByID {
            if let m = cls.materialID, materials[m] == nil { issues.append(.unknownClassMaterial(cls.id, m)) }
        }

        // Tree: every listed child exists and points back; every node is reachable exactly once.
        var reached = Set<NodeID>()
        func checkChildren(_ list: [NodeID], of parent: NodeParent) {
            var seen = Set<NodeID>()
            for child in list {
                guard seen.insert(child).inserted else { issues.append(.duplicateChildEntry(parent: parent, child: child)); continue }
                guard let n = nodes[child] else { issues.append(.missingChild(parent: parent, child: child)); continue }
                guard n.parent == parent else { issues.append(.brokenParentLink(child)); continue }
                guard reached.insert(child).inserted else { continue }
                checkChildren(n.childIDs, of: .node(child))
            }
        }
        checkChildren(sceneRootIDs, of: .scene)
        for symbol in symbols.sortedByID { checkChildren(symbol.rootNodeIDs, of: .symbol(symbol.id)) }
        let sortedNodes = nodes.sortedByID
        for node in sortedNodes where !reached.contains(node.id) { issues.append(.unreachableNode(node.id)) }

        // Symbols must not contain themselves.
        for symbol in symbols.sortedByID where symbolsReachable(from: symbol.id).contains(symbol.id) {
            issues.append(.symbolCycle(symbol.id))
        }

        // Per-node references.
        let layerIDs = Set(layers.map(\.id))
        for node in sortedNodes {
            let id = node.id
            let inScene = rootContainer(of: node.parent) == .scene
            if let layerID = node.layerID {
                if !layerIDs.contains(layerID) { issues.append(.unknownLayer(id, layerID)) }
            } else if inScene {
                issues.append(.missingLayer(id))
            }
            if inScene, case .node(let pid) = node.parent, let p = nodes[pid], p.layerID != node.layerID {
                issues.append(.layerDiffersFromParent(id))
            }
            if classes[node.classID] == nil { issues.append(.unknownClass(id, node.classID)) }
            for record in node.records where recordFormats[record.formatID] == nil {
                issues.append(.unknownRecordFormat(id, record.formatID))
            }
            for symbolID in Self.symbolReferences(of: node.kind) where symbols[symbolID] == nil {
                issues.append(.unknownSymbol(id, symbolID))
            }
            for item in node.kind.geometryItems { checkMesh(item, node: id, into: &issues) }

            switch node.kind {
            case .fixture(let f):
                if let t = f.gdtf?.fixtureTypeID, fixtureTypes[t] == nil { issues.append(.unknownFixtureType(id, t)) }
                if let p = f.hangingPositionID, hangingPositions[p] == nil { issues.append(.unknownHangingPosition(id, p)) }
                if let fp = f.focusPointID, nodes[fp]?.kind.tag != .focusPoint { issues.append(.invalidFocusPoint(id, fp)) }
                if let mp = f.multipatchParentID, mp == id || nodes[mp]?.kind.tag != .fixture {
                    issues.append(.invalidMultipatchParent(id, mp))
                }
                for address in f.patch?.addresses ?? [] where !address.isValid { issues.append(.invalidDMXAddress(id, address)) }
            case .parametric(let p):
                if let pos = p.hangingPositionID, hangingPositions[pos] == nil { issues.append(.unknownHangingPosition(id, pos)) }
            default:
                break
            }
        }
        return issues
    }

    private func checkMesh(_ item: GeometryItem, node: NodeID, into issues: inout [ValidationIssue]) {
        guard case .mesh(let ref) = item.source else { return }
        if meshes[ref.meshID] == nil { issues.append(.unknownMesh(node, ref.meshID)) }
        for case let m? in ref.materials where materials[m] == nil { issues.append(.unknownMaterial(node, m)) }
    }
}
