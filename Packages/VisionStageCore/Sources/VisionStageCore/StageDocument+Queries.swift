import Foundation

extension StageDocument {
    // MARK: - Tree

    /// The node and all its descendants, in pre-order. Each node appears once, so a corrupt
    /// (cyclic) child list read from a file cannot make this loop forever.
    public func subtreeIDs(of id: NodeID) -> [NodeID] {
        guard nodes.contains(id) else { return [] }
        var result: [NodeID] = []
        var visited = Set<NodeID>()
        var stack = [id]
        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            result.append(current)
            if let children = nodes[current]?.childIDs { stack.append(contentsOf: children.reversed()) }
        }
        return result
    }

    /// Descendants in pre-order, without the node itself.
    public func descendantIDs(of id: NodeID) -> [NodeID] { Array(subtreeIDs(of: id).dropFirst()) }

    /// Ancestor node IDs, nearest first.
    public func ancestorIDs(of id: NodeID) -> [NodeID] {
        var result: [NodeID] = []
        var current = nodes[id]?.parent
        while case .node(let pid)? = current, result.count <= nodes.count {
            result.append(pid)
            current = nodes[pid]?.parent
        }
        return result
    }

    public func isAncestor(_ ancestor: NodeID, of id: NodeID) -> Bool { ancestorIDs(of: id).contains(ancestor) }

    public func children(of id: NodeID) -> [StageNode] { (nodes[id]?.childIDs ?? []).compactMap { nodes[$0] } }

    /// `.scene` or `.symbol(id)` for the node's top-level container, or nil if unknown.
    public func container(of id: NodeID) -> NodeParent? {
        guard let node = nodes[id] else { return nil }
        return rootContainer(of: node.parent)
    }

    public func isInScene(_ id: NodeID) -> Bool { container(of: id) == .scene }

    /// All scene nodes in pre-order (symbol content excluded).
    public func sceneNodeIDs() -> [NodeID] { sceneRootIDs.flatMap { subtreeIDs(of: $0) } }

    /// The top-most scene ancestor (or the node itself if it is a scene root).
    public func sceneRootID(of id: NodeID) -> NodeID? {
        guard isInScene(id) else { return nil }
        return ancestorIDs(of: id).last ?? id
    }

    // MARK: - Filters

    public func nodeIDs(onLayer layerID: LayerID) -> [NodeID] { sceneNodeIDs().filter { nodes[$0]?.layerID == layerID } }
    public func nodeIDs(inClass classID: ClassID) -> [NodeID] { sceneNodeIDs().filter { nodes[$0]?.classID == classID } }
    public func nodeIDs(ofKind tag: NodeKind.Tag) -> [NodeID] { sceneNodeIDs().filter { nodes[$0]?.kind.tag == tag } }
    public func nodeIDs(where predicate: (StageNode) -> Bool) -> [NodeID] {
        sceneNodeIDs().filter { nodes[$0].map(predicate) ?? false }
    }

    /// Scene fixtures in pre-order with their fixture data.
    public func fixtures() -> [(node: StageNode, fixture: FixtureData)] {
        sceneNodeIDs().compactMap { id in
            guard let n = nodes[id], let f = n.kind.fixture else { return nil }
            return (n, f)
        }
    }

    /// Every node (scene or symbol content) that places the symbol, as an instance or an inline item.
    public func instanceIDs(of symbolID: SymbolID) -> [NodeID] {
        nodes.filter { Self.symbolReferences(of: $0.kind).contains(symbolID) }.map(\.id).sorted()
    }

    public func layer(_ id: LayerID) -> DesignLayer? { layers.first { $0.id == id } }
    public func layer(named name: String) -> DesignLayer? { layers.first { $0.name == name } }
    public func stageClass(named name: String) -> StageClass? { classes.first { $0.name == name } }
    public func symbol(_ id: SymbolID) -> SymbolDefinition? { symbols[id] }
    public func symbol(named name: String) -> SymbolDefinition? { symbols.first { $0.name == name } }

    /// The library entry for a GDTF type, matched by GDTF GUID and (if given) revision.
    public func fixtureType(gdtfFixtureTypeID: UUID, revision: String? = nil) -> GDTFFixtureType? {
        fixtureTypes.first { $0.gdtfFixtureTypeID == gdtfFixtureTypeID && (revision == nil || $0.revision == revision) }
    }

    /// The node's value for a record field, falling back to the format's default.
    public func recordValue(of id: NodeID, format formatID: RecordFormatID, field: String) -> PropertyValue? {
        nodes[id]?.recordValue(format: formatID, field: field) ?? recordFormats[formatID]?.field(named: field)?.defaultValue
    }

    // MARK: - Transforms

    /// Elevation applied to a scene node: that of its scene root's layer (MVR layer matrix).
    func layerElevation(forSceneRoot rootID: NodeID) -> Double {
        guard let layerID = nodes[rootID]?.layerID, let layer = layer(layerID) else { return 0 }
        return layer.elevation
    }

    /// World transform = layer elevation × ancestors' transforms × local transform.
    /// For symbol content it is relative to the symbol origin (no elevation). Nil if the ID is unknown.
    public func worldTransform(of id: NodeID) -> StageTransform? {
        guard let node = nodes[id] else { return nil }
        var result = node.transform
        let ancestors = ancestorIDs(of: id)
        for a in ancestors { if let n = nodes[a] { result = n.transform * result } }
        if rootContainer(of: node.parent) == .scene {
            let elevation = layerElevation(forSceneRoot: ancestors.last ?? id)
            if elevation != 0 { result = StageTransform(translation: SIMD3(0, 0, elevation)) * result }
        }
        return result
    }

    /// World transforms of all scene nodes, computed in one pass (O(n)). Each node is visited once,
    /// so a corrupt (cyclic) child list read from a file cannot make this recurse forever.
    public func worldTransforms() -> [NodeID: StageTransform] {
        var result: [NodeID: StageTransform] = [:]
        result.reserveCapacity(nodes.count)
        func visit(_ id: NodeID, parentWorld: StageTransform) {
            guard result[id] == nil, let n = nodes[id] else { return }
            let world = parentWorld * n.transform
            result[id] = world
            for child in n.childIDs { visit(child, parentWorld: world) }
        }
        for root in sceneRootIDs {
            visit(root, parentWorld: StageTransform(translation: SIMD3(0, 0, layerElevation(forSceneRoot: root))))
        }
        return result
    }

    // MARK: - Visibility

    /// A node is shown when it, every ancestor, their layers and their classes are visible.
    public func isEffectivelyVisible(_ id: NodeID) -> Bool {
        guard let node = nodes[id] else { return false }
        guard isLocallyVisible(node) else { return false }
        return ancestorIDs(of: id).allSatisfy { nodes[$0].map(isLocallyVisible) ?? false }
    }

    /// All effectively visible scene nodes, in one pass. Each node is visited once (cycle guard, as above).
    public func visibleSceneNodeIDs() -> [NodeID] {
        var result: [NodeID] = []
        var visited = Set<NodeID>()
        func visit(_ id: NodeID) {
            guard visited.insert(id).inserted, let n = nodes[id], isLocallyVisible(n) else { return }
            result.append(id)
            for child in n.childIDs { visit(child) }
        }
        sceneRootIDs.forEach(visit)
        return result
    }

    private func isLocallyVisible(_ node: StageNode) -> Bool {
        guard node.isVisible else { return false }
        if let layerID = node.layerID, let layer = layer(layerID), !layer.isVisible { return false }
        if let cls = classes[node.classID], !cls.isVisible { return false }
        return true
    }
}
