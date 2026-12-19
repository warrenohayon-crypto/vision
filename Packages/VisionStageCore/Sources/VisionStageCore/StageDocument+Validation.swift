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
    ///
    /// Linear in the number of nodes (plus sorting the node IDs once): each node's container comes
    /// from the tree walk, and symbol nesting is checked on a graph of symbols built in one pass.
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
        // A reached node's parent links lead to the container it was reached from, so `reached`
        // also records each node's container (what `rootContainer(of:)` would return).
        var reached: [NodeID: NodeParent] = [:]
        reached.reserveCapacity(nodes.count)
        // Depth-first with an explicit stack (pre-order, as a recursive walk would report), so a
        // file with very deep nesting can't overflow the call stack (review-01).
        struct Frame { var list: [NodeID]; var index = 0; var parent: NodeParent; var seen = Set<NodeID>() }
        func checkChildren(_ list: [NodeID], of parent: NodeParent, container: NodeParent) {
            var stack = [Frame(list: list, parent: parent)]
            while !stack.isEmpty {
                let top = stack.count - 1
                guard stack[top].index < stack[top].list.count else { stack.removeLast(); continue }
                let child = stack[top].list[stack[top].index]
                stack[top].index += 1
                let parent = stack[top].parent
                guard stack[top].seen.insert(child).inserted else { issues.append(.duplicateChildEntry(parent: parent, child: child)); continue }
                guard let n = nodes[child] else { issues.append(.missingChild(parent: parent, child: child)); continue }
                guard n.parent == parent else { issues.append(.brokenParentLink(child)); continue }
                guard reached.updateValue(container, forKey: child) == nil else { continue }
                if !n.childIDs.isEmpty { stack.append(Frame(list: n.childIDs, parent: .node(child))) }
            }
        }
        checkChildren(sceneRootIDs, of: .scene, container: .scene)
        let sortedSymbols = symbols.sortedByID
        for symbol in sortedSymbols {
            checkChildren(symbol.rootNodeIDs, of: .symbol(symbol.id), container: .symbol(symbol.id))
        }
        // Node IDs in order (sorting the IDs, not the nodes, which are large to move).
        let sortedIDs = nodes.ids.sorted()
        for id in sortedIDs where reached[id] == nil { issues.append(.unreachableNode(id)) }

        // Symbols must not contain themselves.
        let reachableSymbols = allSymbolsReachable()
        for symbol in sortedSymbols where reachableSymbols[symbol.id]?.contains(symbol.id) == true {
            issues.append(.symbolCycle(symbol.id))
        }

        // Per-node references.
        let layerIDs = Set(layers.map(\.id))
        for id in sortedIDs {
            guard let node = nodes[id] else { continue }
            let inScene = (reached[id] ?? rootContainer(of: node.parent)) == .scene
            if let layerID = node.layerID {
                if !layerIDs.contains(layerID) { issues.append(.unknownLayer(id, layerID)) }
            } else if inScene {
                issues.append(.missingLayer(id))
            }
            if classes[node.classID] == nil { issues.append(.unknownClass(id, node.classID)) }
            for record in node.records where recordFormats[record.formatID] == nil {
                issues.append(.unknownRecordFormat(id, record.formatID))
            }
            for symbolID in Self.symbolReferences(of: node.kind) where symbols[symbolID] == nil {
                issues.append(.unknownSymbol(id, symbolID))
            }
            for item in node.kind.geometryItems { checkMesh(item, node: id, into: &issues) }
            // A solid's mesh operands (D4-01) must exist too, or it can't be regenerated.
            for ref in node.kind.solid?.meshReferences ?? [] { checkMesh(.mesh(ref), node: id, into: &issues) }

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
                if let t = p.gdtf?.fixtureTypeID, fixtureTypes[t] == nil { issues.append(.unknownFixtureType(id, t)) }
            default:
                break
            }
        }
        return issues
    }

    /// ``symbolsReachable(from:)`` for every symbol, from one walk over all symbol content.
    func allSymbolsReachable() -> [SymbolID: Set<SymbolID>] {
        // Direct references of each symbol's content (the walk `symbolsReachable` does).
        var direct: [SymbolID: Set<SymbolID>] = [:]
        var seen = Set<NodeID>(), stack: [NodeID] = []
        for def in symbols {
            var refs = Set<SymbolID>()
            forEachContentReference(of: def, seen: &seen, stack: &stack) { refs.insert($0) }
            direct[def.id] = refs
        }
        var result: [SymbolID: Set<SymbolID>] = [:]
        for def in symbols {
            var visited = Set<SymbolID>()
            var stack = [def.id]
            while let s = stack.popLast() {
                for ref in direct[s] ?? [] where visited.insert(ref).inserted { stack.append(ref) }
            }
            result[def.id] = visited
        }
        return result
    }

    private func checkMesh(_ item: GeometryItem, node: NodeID, into issues: inout [ValidationIssue]) {
        guard case .mesh(let ref) = item.source else { return }
        if meshes[ref.meshID] == nil { issues.append(.unknownMesh(node, ref.meshID)) }
        for case let m? in ref.materials where materials[m] == nil { issues.append(.unknownMaterial(node, m)) }
    }
}
