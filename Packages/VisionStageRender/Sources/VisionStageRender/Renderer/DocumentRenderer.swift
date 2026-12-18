import Foundation
import os
import RealityKit
import simd
import VisionStageCore

/// Builds a RealityKit entity tree from a ``StageDocument`` and keeps it in step with
/// `DocumentStore` changes (card F-07).
///
/// **Tree.** ``root`` is rotated −90° about X, so model space (metres, Z up) becomes RealityKit's Y up:
/// model (x, y, z) shows at (x, z, −y). Under it, every scene node has one entity (named
/// `node_<UUID>`, with a ``StageNodeComponent``) carrying its *local* transform, so moving a node moves
/// its descendants without touching them. A scene root's entity also carries its layer's elevation.
/// A node's own geometry, collision and input target live in a `content` child, so rebuilding the
/// geometry never touches child nodes; the selection outline is another child.
///
/// **Visibility.** Each node entity is enabled when the node, its layer and its class are visible;
/// RealityKit's hierarchy then gives the document's effective visibility (ancestors included).
///
/// **Sharing.** One `MeshResource` per document mesh (and version), one per product spec, and symbol
/// instances clone a per-symbol template, so all instances share meshes.
///
/// **Updates.** ``apply(_:to:origin:)`` takes a `DocumentChange` and the new document. It compares each
/// listed node with the last rendered one: a transform change writes the transform only, a geometry
/// change rebuilds that node's content only, and `.replace` rebuilds everything. Table changes
/// (layers, classes, materials, meshes, fixture types, symbols) re-check visibility, elevation and
/// geometry for the nodes they can affect.
@MainActor
public final class DocumentRenderer {
    /// Add this to the `RealityView` content (or a `RealityRenderer`).
    public let root: Entity
    public let options: RenderOptions
    public let catalog: ProductCatalog
    public private(set) var statistics = RenderStatistics()
    /// The document as last rendered.
    public private(set) var document: StageDocument?

    final class NodeRecord {
        let entity: Entity
        var content: Entity?
        var node: StageNode
        var key: GeometryKey
        var hit: HitShape?
        var selectionBounds: BoundingBox
        var beams: [BeamHint]
        var specs: Set<ModelSpec> = []
        init(entity: Entity, node: StageNode, key: GeometryKey) {
            self.entity = entity; self.node = node; self.key = key
            self.selectionBounds = BoundingBox(); self.beams = []
        }
    }

    var records: [NodeID: NodeRecord] = [:]
    let resources = RenderResources()
    var templates: [SymbolID: SymbolTemplate] = [:]
    private var meshVersionTable: [MeshID: Int] = [:]
    private var lastMeshes: [MeshID: StageMesh] = [:]
    private var symbolVersionTable: [SymbolID: Int] = [:]
    private var symbolSignatures: [SymbolID: SymbolSignature] = [:]
    private var versionCounter = 0
    private var pendingCollision: [NodeID: Task<Void, Never>] = [:]
    let beamLayer: BeamLayer
    var selection: Set<NodeID> = []
    var highlights: [NodeID: Entity] = [:]
    /// Real metres per model metre; see ``setDisplayScale(_:)``.
    public private(set) var displayScale: Float = 1

    private static let signposter = OSSignposter(subsystem: "WeProds.VisionStage", category: .pointsOfInterest)

    public init(options: RenderOptions = RenderOptions(), catalog: ProductCatalog = .bundled) {
        self.options = options
        self.catalog = catalog
        root = Entity()
        root.name = RenderEntityName.root
        root.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        beamLayer = BeamLayer()
        root.addChild(beamLayer.entity)
        StageNodeComponent.registerComponent()
        HighlightComponent.registerComponent()
    }

    // MARK: - Full build

    /// Builds everything for `document`, discarding what was there.
    public func load(_ document: StageDocument) {
        let state = Self.signposter.beginInterval("DocumentBuild", id: Self.signposter.makeSignpostID(), "\(document.nodeCount) nodes")
        defer { Self.signposter.endInterval("DocumentBuild", state) }
        for task in pendingCollision.values { task.cancel() }
        pendingCollision.removeAll()
        for record in records.values { record.entity.removeFromParent() }
        records.removeAll()
        templates.removeAll()
        meshVersionTable.removeAll(); lastMeshes.removeAll()
        symbolVersionTable.removeAll(); symbolSignatures.removeAll()
        refreshMeshVersions(document)
        refreshSymbolVersions(document)
        resources.forgetDocumentMeshes(except: Set(document.meshes.ids))
        var visited = Set<NodeID>()
        for rootID in document.sceneRootIDs {
            createSubtree(rootID, under: root, in: document, visited: &visited)
        }
        self.document = document
        statistics.fullBuilds += 1
        statistics.nodeEntities = records.count
        sweepProductCache()
        rebuildBeams()
        refreshSelection()
    }

    // MARK: - Incremental updates

    /// Applies one change. `document` is the document after the change (`store.document`).
    public func apply(_ change: DocumentChange, to document: StageDocument, origin: DocumentStore.Origin = .apply) {
        guard origin != .replace, let old = self.document else { load(document); return }
        guard !change.isEmpty else { self.document = document; return }
        let state = Self.signposter.beginInterval("DocumentUpdate", id: Self.signposter.makeSignpostID(),
                                                  "\(change.allNodeIDs.count) nodes")
        defer { Self.signposter.endInterval("DocumentUpdate", state) }
        let contentBuildsBefore = statistics.contentBuilds
        statistics.lastUpdateTransformWrites = 0
        let new = document

        // Versions of meshes and symbols (both feed geometry keys).
        let meshesChanged = change.tables.contains(.meshes) ? refreshMeshVersions(new) : false
        let touchesSymbols = !change.tables.isDisjoint(with: [.symbols, .classes, .materials, .meshes, .fixtureTypes])
            || change.allNodeIDs.contains { id in
                if case .symbol? = old.container(of: id) { return true }
                if case .symbol? = new.container(of: id) { return true }
                return false
            }
        let symbolsChanged = touchesSymbols ? refreshSymbolVersions(new) : false
        if meshesChanged { resources.forgetDocumentMeshes(except: Set(new.meshes.ids)) }

        // 1. Removed nodes, and nodes that left the scene (moved into a symbol).
        for id in change.removed { dropRecord(id) }
        for id in change.changed where records[id] != nil && !new.isInScene(id) {
            for sub in old.subtreeIDs(of: id) { dropRecord(sub) }
        }

        // 2. Added and changed scene nodes: create, reparent, transform, visibility, geometry.
        var synced = Set<NodeID>()
        for id in change.added.union(change.changed) where new.isInScene(id) {
            sync(id, in: new, synced: &synced)
        }

        // 3. Table-wide effects on nodes that were not listed.
        if change.tables.contains(.layers) || change.tables.contains(.sceneRoots) {
            for id in new.sceneRootIDs where !synced.contains(id) { if let r = records[id] { writeTransform(r, in: new) } }
        }
        if !change.tables.isDisjoint(with: [.layers, .classes]) {
            for (id, r) in records where !synced.contains(id) { if let n = new.node(id) { r.entity.isEnabled = Self.isLocallyVisible(n, in: new) } }
        }
        if meshesChanged || symbolsChanged || !change.tables.isDisjoint(with: [.classes, .materials, .fixtureTypes]) {
            for (id, r) in records where !synced.contains(id) {
                guard let n = new.node(id) else { continue }
                let key = geometryKey(for: n, in: new)
                if key != r.key { rebuildContent(r, node: n, key: key, in: new) }
            }
        }

        // 4. Anything left over from moves that the change could not name (defensive).
        if !change.removed.isEmpty || change.tables.contains(.sceneRoots) || change.tables.contains(.symbols) {
            for id in Array(records.keys) where !new.isInScene(id) { dropRecord(id) }
        }

        self.document = new
        statistics.nodeEntities = records.count
        statistics.lastUpdateContentBuilds = statistics.contentBuilds - contentBuildsBefore
        if statistics.lastUpdateContentBuilds > 0 || !change.removed.isEmpty { sweepProductCache() }
        rebuildBeams()
        refreshSelection()
    }

    /// Follows a store: builds its document now and applies every later change.
    @discardableResult
    public func attach(to store: DocumentStore) -> DocumentStore.ObserverToken {
        load(store.document)
        return store.addChangeObserver { [weak self, weak store] event in
            guard let self, let store else { return }
            self.apply(event.change, to: store.document, origin: event.origin)
        }
    }

    // MARK: - Queries

    /// The scene node an entity belongs to (walks up from content, symbol content or highlight).
    public func nodeID(for entity: Entity) -> NodeID? {
        var e: Entity? = entity
        while let current = e {
            if let c = current.components[StageNodeComponent.self] { return c.nodeID }
            e = current.parent
        }
        return nil
    }

    /// The entity of a scene node (carries the local transform).
    public func entity(for id: NodeID) -> Entity? { records[id]?.entity }

    /// The node's geometry entity, if it has geometry.
    public func contentEntity(for id: NodeID) -> Entity? { records[id]?.content }

    /// The node's hit shape (before display-scale padding).
    public func hitShape(for id: NodeID) -> HitShape? { records[id]?.hit }

    /// The box the selection outline goes around, in the node's frame (no beams).
    public func selectionBounds(for id: NodeID) -> BoundingBox? { records[id].map(\.selectionBounds) }

    /// Beam hints of a node, in its frame.
    public func beamHints(for id: NodeID) -> [BeamHint] { records[id]?.beams ?? [] }

    /// The node's matrix relative to ``root``, i.e. in model space (compare with `worldTransforms()`).
    public func modelTransform(of id: NodeID) -> simd_float4x4? {
        records[id]?.entity.transformMatrix(relativeTo: root)
    }

    /// Waits for collision shapes that are generated asynchronously (large imported meshes).
    public func waitForPendingWork() async {
        while let (id, task) = pendingCollision.first {
            await task.value
            if pendingCollision[id] == task { pendingCollision[id] = nil }
        }
    }

    // MARK: - Display scale

    /// Regrows hit boxes (and the selection outline) for a model shown at `scale` real metres per model
    /// metre, so small objects stay tappable. Structural parts are never grown (see ``HitShape``).
    public func setDisplayScale(_ scale: Float) {
        guard scale > 0, scale != displayScale else { return }
        displayScale = scale
        for r in records.values { applyCollision(r) }
        refreshSelection(forceLayout: true)
    }

    // MARK: - Internals: records

    static func isLocallyVisible(_ node: StageNode, in doc: StageDocument) -> Bool {
        guard node.isVisible else { return false }
        if let layerID = node.layerID, let layer = doc.layer(layerID), !layer.isVisible { return false }
        if let cls = doc.classes[node.classID], !cls.isVisible { return false }
        return true
    }

    /// Local transform; a scene root also gets its layer's elevation (the MVR layer matrix).
    static func localMatrix(_ node: StageNode, in doc: StageDocument) -> simd_float4x4 {
        var t = node.transform
        if node.parent == .scene, let layerID = node.layerID, let layer = doc.layer(layerID), layer.elevation != 0 {
            t = StageTransform(translation: SIMD3(0, 0, layer.elevation)) * t
        }
        return simd_float4x4(t)
    }

    private func writeTransform(_ r: NodeRecord, in doc: StageDocument) {
        let m = Self.localMatrix(r.node, in: doc)
        if r.entity.transform.matrix != m {
            r.entity.transform = Transform(matrix: m)
            statistics.lastUpdateTransformWrites += 1
        }
    }

    private func createSubtree(_ id: NodeID, under parent: Entity, in doc: StageDocument, visited: inout Set<NodeID>) {
        guard visited.insert(id).inserted, let node = doc.node(id) else { return }
        let entity = Entity()
        entity.name = RenderEntityName.node(id)
        entity.components.set(StageNodeComponent(nodeID: id))
        let record = NodeRecord(entity: entity, node: node, key: geometryKey(for: node, in: doc))
        entity.transform = Transform(matrix: Self.localMatrix(node, in: doc))
        entity.isEnabled = Self.isLocallyVisible(node, in: doc)
        records[id]?.entity.removeFromParent()
        records[id] = record
        buildContent(record, in: doc)
        parent.addChild(entity)
        for child in node.childIDs where records[child] == nil {
            createSubtree(child, under: entity, in: doc, visited: &visited)
        }
    }

    private func dropRecord(_ id: NodeID) {
        guard let r = records.removeValue(forKey: id) else { return }
        r.entity.removeFromParent()
        pendingCollision.removeValue(forKey: id)?.cancel()
        highlights.removeValue(forKey: id)?.removeFromParent()
    }

    private func parentEntity(of node: StageNode, in doc: StageDocument, synced: inout Set<NodeID>) -> Entity? {
        switch node.parent {
        case .scene: return root
        case .symbol: return nil
        case .node(let pid):
            if records[pid] == nil { sync(pid, in: doc, synced: &synced) }
            return records[pid]?.entity
        }
    }

    /// Brings one scene node's entity in line with the document (ancestors first).
    private func sync(_ id: NodeID, in doc: StageDocument, synced: inout Set<NodeID>) {
        guard !synced.contains(id), let node = doc.node(id), doc.isInScene(id) else { return }
        synced.insert(id)
        guard let parent = parentEntity(of: node, in: doc, synced: &synced) else { return }
        guard let r = records[id] else {
            var visited = Set<NodeID>()
            createSubtree(id, under: parent, in: doc, visited: &visited)
            return
        }
        if r.entity.parent !== parent { parent.addChild(r.entity) }
        r.node = node
        writeTransform(r, in: doc)
        r.entity.isEnabled = Self.isLocallyVisible(node, in: doc)
        let key = geometryKey(for: node, in: doc)
        if key != r.key { rebuildContent(r, node: node, key: key, in: doc) }
        // Children the change did not list but that have no entity yet (moved in from a symbol).
        for child in node.childIDs where records[child] == nil {
            var visited: Set<NodeID> = [id]
            createSubtree(child, under: r.entity, in: doc, visited: &visited)
        }
    }

    private func rebuildContent(_ r: NodeRecord, node: StageNode, key: GeometryKey, in doc: StageDocument) {
        r.node = node
        r.key = key
        buildContent(r, in: doc)
    }

    private func buildContent(_ r: NodeRecord, in doc: StageDocument) {
        statistics.contentBuilds += 1
        r.content?.removeFromParent()
        pendingCollision.removeValue(forKey: r.node.id)?.cancel()
        let built = makeContent(for: r.node, in: doc)
        r.content = built.entity
        r.hit = built.hit
        r.selectionBounds = built.selectionBounds
        r.beams = built.beams
        r.specs = built.specs
        if let content = built.entity {
            content.name = RenderEntityName.content
            if built.hit != nil {
                content.components.set(InputTargetComponent())
                content.components.set(HoverEffectComponent())
            }
            r.entity.addChild(content)
            applyCollision(r)
            if built.hit?.kind == .staticMesh { generateStaticCollision(r, sources: built.staticMeshSources) }
        }
    }

    func applyCollision(_ r: NodeRecord) {
        guard let content = r.content, let hit = r.hit, hit.kind == .boxes else { return }
        let minSize = hit.minSize(atDisplayScale: displayScale, minRealHitSize: options.minRealHitSize)
        if let c = hit.collision(minSize: minSize) { content.components.set(c) } else { content.components.remove(CollisionComponent.self) }
    }

    private func generateStaticCollision(_ r: NodeRecord, sources: [(entity: Entity, mesh: MeshResource)]) {
        let id = r.node.id
        let targets = sources.map { (entity: WeakEntity($0.entity), mesh: $0.mesh) }
        pendingCollision[id] = Task { @MainActor in
            for (target, mesh) in targets {
                guard let shape = try? await ShapeResource.generateStaticMesh(from: mesh) else { continue }
                guard !Task.isCancelled else { return }
                target.entity?.components.set(CollisionComponent(shapes: [shape], isStatic: true))
                target.entity?.components.set(InputTargetComponent())
            }
        }
    }

    /// Drops cached product meshes no node or symbol template uses any more (a width drag would
    /// otherwise keep one mesh per intermediate size).
    private func sweepProductCache() {
        var used = Set<ModelSpec>()
        for r in records.values { used.formUnion(r.specs) }
        for t in templates.values { used.formUnion(t.specs) }
        resources.keepProducts(used)
    }

    // MARK: - Internals: versions

    func meshVersions(_ id: MeshID) -> Int { meshVersionTable[id] ?? 0 }
    func symbolVersion(_ id: SymbolID) -> Int { symbolVersionTable[id] ?? 0 }

    /// Bumps the version of every mesh whose data changed. Returns true if any did.
    @discardableResult
    private func refreshMeshVersions(_ doc: StageDocument) -> Bool {
        var changed = false
        var seen = Set<MeshID>()
        for mesh in doc.meshes {
            seen.insert(mesh.id)
            if lastMeshes[mesh.id] != mesh {
                versionCounter += 1
                meshVersionTable[mesh.id] = versionCounter
                lastMeshes[mesh.id] = mesh
                changed = true
            }
        }
        for id in Array(lastMeshes.keys) where !seen.contains(id) {
            lastMeshes[id] = nil; meshVersionTable[id] = nil; changed = true
        }
        return changed
    }

    /// Bumps the version of every symbol whose look changed (nested symbols first). Returns true if any did.
    @discardableResult
    private func refreshSymbolVersions(_ doc: StageDocument) -> Bool {
        var changed = false
        var done = Set<SymbolID>()
        func visit(_ id: SymbolID, stack: Set<SymbolID>) {
            guard !done.contains(id), !stack.contains(id), let def = doc.symbol(id) else { return }
            // Nested symbols first, so this symbol's keys see their new versions.
            for rootID in def.rootNodeIDs {
                for nid in doc.subtreeIDs(of: rootID) {
                    guard let n = doc.node(nid) else { continue }
                    if case .symbolInstance(let s) = n.kind { visit(s.symbolID, stack: stack.union([id])) }
                    for item in n.kind.geometryItems { if case .symbol(let s) = item.source { visit(s, stack: stack.union([id])) } }
                }
            }
            done.insert(id)
            let sig = symbolSignature(id, in: doc)
            if sig != symbolSignatures[id] {
                versionCounter += 1
                symbolVersionTable[id] = versionCounter
                symbolSignatures[id] = sig
                templates[id] = nil
                changed = true
            }
        }
        for s in doc.symbols { visit(s.id, stack: []) }
        for id in Array(symbolSignatures.keys) where doc.symbol(id) == nil {
            symbolSignatures[id] = nil; symbolVersionTable[id] = nil; templates[id] = nil; changed = true
        }
        return changed
    }

    // MARK: - Beams

    /// Prepares the additive beam material (R-06: `UnlitMaterial.Program` with `blendMode = .add`)
    /// and redraws the beams with it. Until then beams are alpha-blended.
    public func prepareBeamMaterials() async {
        await beamLayer.prepareAdditive()
        rebuildBeams()
    }

    func rebuildBeams() {
        guard options.beams == .simple, let doc = document else { beamLayer.clear(); return }
        statistics.beamBuilds += 1
        let world = doc.worldTransforms()
        let visible = Set(doc.visibleSceneNodeIDs())
        var beams: [BeamLayer.Beam] = []
        for (id, r) in records where !r.beams.isEmpty && visible.contains(id) {
            guard let m = world[id] else { continue }
            let mf = simd_float4x4(m)
            var target: SIMD3<Float>?
            if let focusID = r.node.kind.fixture?.focusPointID, let fm = world[focusID] {
                target = SIMD3<Float>(fm.translation)
            }
            for hint in r.beams {
                var b = hint.transformed(by: mf)
                if let target {
                    let v = target - b.apex
                    if simd_length(v) > 0.05 { b.direction = simd_normalize(v) }
                }
                beams.append(BeamLayer.Beam(hint: b))
            }
        }
        beamLayer.update(beams, resources: resources)
    }

    /// Number of colour buckets (mesh parts) in the beam layer.
    public var beamBucketCount: Int { beamLayer.bucketCount }
    /// Number of beams drawn.
    public var beamCount: Int { beamLayer.beamCount }
}

/// A weak reference to an entity, for work that finishes after the entity may have been replaced.
private struct WeakEntity {
    weak var entity: Entity?
    init(_ entity: Entity) { self.entity = entity }
}
