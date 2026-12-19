import Foundation
import RealityKit
import simd
import VisionStageCore

// PERF-02: plain 2D curve nodes are drawn merged by ``CurveBatchLayer`` instead of one entity each.
// A batched node has no record and no entity; the renderer keeps the node as last drawn
// (`curveNodes`) to diff later changes, and its model-space segments live in the layer.

extension DocumentRenderer {
    // MARK: Public queries

    /// True when the node is drawn merged with other curves (``RenderOptions/batchCurves``): it has
    /// no entity, so ``entity(for:)`` and ``selectionBounds(for:)`` are nil for it.
    public func isBatchedCurve(_ id: NodeID) -> Bool { curves.contains(id) }

    /// A batched curve node's model-space bounds (the renderer's ``root`` space, metres, Z up).
    public func curveBounds(of id: NodeID) -> BoundingBox? { curves.bounds(of: id) }

    /// Model-space bounds of every visible batched curve, or nil.
    public var batchedCurveBounds: BoundingBox? { curves.visibleBounds }

    /// Number of batched curve nodes and of merged chunk entities.
    public var batchedCurveCount: Int { curves.count }
    public var curveChunkCount: Int { curves.chunkCount }

    /// The visible batched curve a model-space ray points at: within `tolerance` metres, plus
    /// `angularTolerance` radians of the distance along the ray (a few screen points of slack at any
    /// distance). Returns the node and the distance along the ray in metres. Picking runs on the CPU
    /// against the curves' segments; batched curves have no per-node collision.
    public func pickCurve(rayOrigin: SIMD3<Float>, direction: SIMD3<Float>, tolerance: Float = 0.02,
                          angularTolerance: Float = 0.005) -> (id: NodeID, distance: Float)? {
        curves.pick(origin: rayOrigin, direction: direction, tolerance: tolerance, angularTolerance: angularTolerance)
            .map { (id: $0.0, distance: $0.1) }
    }

    /// The visible batched curve nearest a model-space point within `tolerance` metres (a tap or
    /// pinch location on visionOS, where chunk entities are the tap targets).
    public func pickCurve(near point: SIMD3<Float>, tolerance: Float) -> NodeID? {
        curves.pick(near: point, tolerance: tolerance)
    }

    /// True for a merged curve chunk entity (a tap on it is resolved with ``pickCurve(near:tolerance:)``).
    public func isCurveChunk(_ entity: Entity) -> Bool { curves.isChunk(entity) }

    // MARK: Internals

    /// The curve set of a node drawn merged, or nil when it gets its own entity.
    func batchedCurveSet(_ node: StageNode) -> CurveSet? {
        guard options.batchCurves, node.childIDs.isEmpty, case .geometry(let g) = node.kind, g.items.isEmpty,
              let set = g.curves, !set.curves.isEmpty else { return nil }
        return set
    }

    func curveKey(_ node: StageNode, _ set: CurveSet, in doc: StageDocument) -> CurveBucketKey {
        let color = set.strokeColor ?? doc.classes[node.classID]?.color ?? node.layerID.flatMap { doc.layer($0)?.color }
        return CurveBucketKey(layer: node.layerID, color: color.map(RenderColor.init(linear:)) ?? RenderColor(white: 0.85),
                              weight: set.lineWeight ?? doc.classes[node.classID]?.lineWeight ?? 0)
    }

    /// Draws (or redraws) a batched node under `parent` (its parent's entity, or ``root``).
    func updateCurve(_ node: StageNode, _ set: CurveSet, parent: Entity, in doc: StageDocument) {
        statistics.lastUpdateCurveNodes += 1
        curveNodes[node.id] = node
        let parentMatrix = parent === root ? matrix_identity_float4x4 : parent.transformMatrix(relativeTo: root)
        let m = parentMatrix * Self.localMatrix(node, in: doc)
        let visible = (parent === root || parent.isEnabledInHierarchy) && Self.isLocallyVisible(node, in: doc)
        var points: [SIMD3<Float>] = []
        for curve in set.curves {
            let line = curve.polyline()
            guard line.count > 1 else { continue }
            var prev = (m * SIMD4(line[0].x, line[0].y, 0, 1)).xyz
            for p in line.dropFirst() {
                let q = (m * SIMD4(p.x, p.y, 0, 1)).xyz
                points.append(prev); points.append(q)
                prev = q
            }
        }
        curves.set(node.id, key: curveKey(node, set, in: doc), points: points, visible: visible)
    }

    /// Redraws a batched node from the document (its parent's entity gives the world transform).
    func refreshCurve(_ id: NodeID, in doc: StageDocument) {
        guard let node = doc.node(id), let set = batchedCurveSet(node) else { return }
        let parent: Entity?
        switch node.parent {
        case .scene: parent = root
        case .node(let pid): parent = records[pid]?.entity
        case .symbol: parent = nil
        }
        guard let parent else { return }
        updateCurve(node, set, parent: parent, in: doc)
    }

    func removeCurve(_ id: NodeID) {
        guard curveNodes.removeValue(forKey: id) != nil else { return }
        curves.remove(id)
        highlights.removeValue(forKey: id)?.removeFromParent()
    }

    /// Batched curves below the synced (moved, re-shown …) nodes follow them.
    func refreshCurvesBelow(_ synced: Set<NodeID>, in doc: StageDocument) {
        guard !curveNodes.isEmpty else { return }
        for id in synced where records[id] != nil {
            guard let node = doc.node(id), !node.childIDs.isEmpty else { continue }
            for sub in doc.subtreeIDs(of: id) where sub != id && curveNodes[sub] != nil && !synced.contains(sub) {
                refreshCurve(sub, in: doc)
            }
        }
    }

    /// After a layer or class table edit: redraw the batched curves it can affect (their layer's
    /// visibility, colour or elevation, or their class's visibility, colour or line weight changed),
    /// and every nested one (an ancestor's visibility may have changed).
    func refreshCurves(afterLayers layersChanged: Bool, classes classDiff: Set<ClassID>, synced: Set<NodeID>, in doc: StageDocument) {
        guard !curveNodes.isEmpty, layersChanged || !classDiff.isEmpty else {
            if layersChanged { lastCurveLayers = Self.layerTable(doc) }
            return
        }
        var changedLayers = Set<LayerID>()
        if layersChanged {
            let now = Self.layerTable(doc)
            for (id, l) in now where lastCurveLayers[id] != l { changedLayers.insert(id) }
            for id in lastCurveLayers.keys where now[id] == nil { changedLayers.insert(id) }
            lastCurveLayers = now
        }
        guard !changedLayers.isEmpty || !classDiff.isEmpty else { return }
        for (id, node) in curveNodes where !synced.contains(id) {
            let nested = node.parent != .scene
            let onLayer = node.layerID.map(changedLayers.contains) ?? false
            if nested || onLayer || classDiff.contains(node.classID) { refreshCurve(id, in: doc) }
        }
    }

    static func layerTable(_ doc: StageDocument) -> [LayerID: DesignLayer] {
        Dictionary(doc.layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Rebuilds the dirty chunks and records the work.
    func commitCurves() {
        curves.commit()
        statistics.curveChunkBuilds = curves.chunkBuilds
        statistics.lastUpdateCurveChunkBuilds = curves.lastCommitChunkBuilds
        statistics.lastUpdateCurveSegments = curves.lastCommitSegments
        statistics.batchedCurves = curves.count
    }
}
