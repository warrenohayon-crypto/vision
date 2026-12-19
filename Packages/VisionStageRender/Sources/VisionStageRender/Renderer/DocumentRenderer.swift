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
/// **Visibility.** Each node entity is enabled when the node, its layer and its class are visible
/// (with the presentation's overrides on top, P3-02); RealityKit's hierarchy then gives the
/// document's effective visibility (ancestors included).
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
    public internal(set) var statistics = RenderStatistics()
    /// Whether a document has been built (``load(_:)`` or ``attach(to:)``).
    ///
    /// The renderer does not keep the document itself (F-10): holding a second reference to the
    /// store's `StageDocument` made every edit copy the whole node table (copy-on-write) in the store
    /// and free the old copy here, about 1.4 ms per drag sample at 10,000 objects. It keeps only the
    /// small tables it diffs.
    public private(set) var isLoaded = false
    /// The document on screen, when the renderer follows a store (``attach(to:)``): that store's
    /// current document, which every change has already been applied to. `nil` before `attach`, or
    /// when the renderer is driven with ``load(_:)`` and ``apply(_:to:origin:)`` directly (keep the
    /// document yourself then). The store is held weakly, so this never adds a reference to the
    /// document between edits.
    public var document: StageDocument? { attachedStore?.document }
    private weak var attachedStore: DocumentStore?
    /// The class, material and fixture-type tables as last rendered (diffed by table edits).
    private var lastTables = RenderedTables()
    struct RenderedTables {
        var classes = IDTable<StageClass>()
        var materials = IDTable<StageMaterial>()
        var fixtureTypes = IDTable<GDTFFixtureType>()
        init() {}
        init(_ doc: StageDocument) { classes = doc.classes; materials = doc.materials; fixtureTypes = doc.fixtureTypes }
    }

    final class NodeRecord {
        let entity: Entity
        var content: Entity?
        var node: StageNode
        var key: GeometryKey
        var hit: HitShape?
        var selectionBounds: BoundingBox
        var beams: [BeamHint]
        var specs: Set<ModelSpec> = []
        var instanceSpec: ModelSpec?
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
    let instancer = ProductInstancer()
    /// Plain 2D curve nodes drawn merged (PERF-02, ``RenderOptions/batchCurves``), and each one as
    /// last drawn; such nodes have no record.
    let curves = CurveBatchLayer()
    var curveNodes: [NodeID: StageNode] = [:]
    /// Layers as last seen by the curves (a layer edit redraws only the curves on changed layers).
    var lastCurveLayers: [LayerID: DesignLayer] = [:]
    /// Nodes whose beams (and product instances) are recomputed at the end of the current update (see ``flushBeams()``).
    var beamDirty = Set<NodeID>()
    var beamsAllDirty = true
    /// Fixture → the focus point its beams aim at, and the reverse (a moved focus point re-aims them).
    private var beamFocus: [NodeID: NodeID] = [:]
    private var fixturesByFocus: [NodeID: Set<NodeID>] = [:]
    /// Live DMX states drawn over the designed beams (L2-01; see `LiveOverlay.swift`).
    var liveStates: [NodeID: FixtureLiveState] = [:]
    /// The clock strobes are drawn at (seconds), from the last ``setLiveStates(_:time:)``.
    var liveTime: Double = 0
    /// Presentation visibility over the document's flags (P3-02; see `VisibilityOverlay.swift`).
    var visibilityOverrides = VisibilityOverrides.none
    var selection: Set<NodeID> = []
    var highlights: [NodeID: Entity] = [:]
    /// Real metres per model metre; see ``setDisplayScale(_:)``.
    public private(set) var displayScale: Float = 1
    /// Where LED wall content files come from (D1-02; see `LEDContent.swift`).
    var resourceURL: ((String) -> URL?)?
    /// Loaded content images by resource name, and the looping video of each wall showing one.
    var contentTextures: [String: TextureResource] = [:]
    var contentVideos: [NodeID: LEDVideoPlayback] = [:]

    private static let signposter = OSSignposter(subsystem: "WeProds.VisionStage", category: .pointsOfInterest)

    public init(options: RenderOptions = RenderOptions(), catalog: ProductCatalog = .bundled) {
        self.options = options
        self.catalog = catalog
        root = Entity()
        root.name = RenderEntityName.root
        root.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        beamLayer = BeamLayer()
        root.addChild(beamLayer.entity)
        root.addChild(instancer.entity)
        root.addChild(curves.entity)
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
        curves.clear(); curveNodes.removeAll()
        lastCurveLayers = Self.layerTable(document)
        statistics.lastUpdateCurveNodes = 0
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
        isLoaded = true
        lastTables = RenderedTables(document)
        statistics.fullBuilds += 1
        statistics.nodeEntities = records.count
        commitCurves()
        sweepProductCache()
        resources.clearPreparedMeshes()
        beamLayer.clear()
        instancer.clear()
        beamFocus.removeAll(); fixturesByFocus.removeAll()
        beamsAllDirty = true
        flushBeams()
        refreshSelection()
    }

    /// Builds `document`'s imported meshes off the main actor, concurrently (F-10). Await it before
    /// ``load(_:)`` or ``attach(to:)`` (or before applying an import) and the build finds them cached:
    /// a large venue mesh then no longer stalls the main thread. Optional; without it the meshes are
    /// built synchronously on first use, as before.
    public func prepare(_ document: StageDocument) async {
        let state = Self.signposter.beginInterval("DocumentPrepare", id: Self.signposter.makeSignpostID(), "\(document.meshes.count) meshes")
        defer { Self.signposter.endInterval("DocumentPrepare", state) }
        // Only meshes the renderer does not already show at this content need building.
        let needed = document.meshes.filter { lastMeshes[$0.id] != $0 }
        await resources.prepareDocumentMeshes(Array(needed))
    }

    // MARK: - Incremental updates

    /// Applies one change. `document` is the document after the change (`store.document`).
    public func apply(_ change: DocumentChange, to document: StageDocument, origin: DocumentStore.Origin = .apply) {
        guard origin != .replace, isLoaded else { load(document); return }
        guard !change.isEmpty else { lastTables = RenderedTables(document); return }
        let old = lastTables
        let state = Self.signposter.beginInterval("DocumentUpdate", id: Self.signposter.makeSignpostID(),
                                                  "\(change.allNodeIDs.count) nodes")
        defer { Self.signposter.endInterval("DocumentUpdate", state) }
        let contentBuildsBefore = statistics.contentBuilds
        statistics.lastUpdateTransformWrites = 0
        statistics.lastUpdateKeyChecks = 0
        statistics.lastUpdateCurveNodes = 0
        let new = document

        // Versions of meshes and symbols (both feed geometry keys).
        let meshesChanged: Set<MeshID> = change.tables.contains(.meshes) ? refreshMeshVersions(new) : []
        let touchesSymbols = !change.tables.isDisjoint(with: [.symbols, .classes, .materials, .meshes, .fixtureTypes])
            || change.allNodeIDs.contains { id in
                // Not rendered before (symbol content, or new) or symbol content now.
                if records[id] == nil && curveNodes[id] == nil { return true }
                if case .symbol? = new.container(of: id) { return true }
                return false
            }
        let symbolsChanged: Set<SymbolID> = touchesSymbols ? refreshSymbolVersions(new) : []
        if !meshesChanged.isEmpty { resources.forgetDocumentMeshes(except: Set(new.meshes.ids)) }

        // 1. Removed nodes, and nodes that left the scene (moved into a symbol).
        for id in change.removed { dropRecord(id); removeCurve(id) }
        for id in change.changed where records[id] != nil && !new.isInScene(id) {
            for sub in renderedSubtree(of: id) { dropRecord(sub) }
        }
        for id in change.changed where curveNodes[id] != nil && !new.isInScene(id) { removeCurve(id) }

        // 2. Added and changed scene nodes: create, reparent, transform, visibility, geometry.
        var synced = Set<NodeID>()
        for id in change.added.union(change.changed) where new.isInScene(id) {
            sync(id, in: new, synced: &synced)
        }
        // Beams of everything under a synced node may have moved (descendants follow their parent).
        for id in synced { beamDirty.formUnion(new.subtreeIDs(of: id)) }
        refreshCurvesBelow(synced, in: new)

        // 3. Table-wide effects on nodes that were not listed. Only nodes that use a table entry that
        //    actually changed get their geometry key recomputed (F-10).
        if change.tables.contains(.layers) || change.tables.contains(.sceneRoots) {
            for id in new.sceneRootIDs where !synced.contains(id) { if let r = records[id] { writeTransform(r, in: new) } }
            beamsAllDirty = true
        }
        let classDiff = change.tables.contains(.classes) ? Self.changedIDs(old.classes, new.classes) : []
        let visibilityClasses = classDiff.filter { old.classes[$0]?.isVisible != new.classes[$0]?.isVisible }
        if change.tables.contains(.layers) || !visibilityClasses.isEmpty {
            let all = change.tables.contains(.layers)
            for (id, r) in records where !synced.contains(id) && (all || visibilityClasses.contains(r.node.classID)) {
                if let n = new.node(id) { r.entity.isEnabled = isLocallyVisible(n, in: new) }
            }
            beamsAllDirty = true
        }
        // After the entities above: a nested curve's visibility reads its parent entity's.
        refreshCurves(afterLayers: change.tables.contains(.layers), classes: classDiff, synced: synced, in: new)
        let materialDiff = change.tables.contains(.materials) ? Self.changedIDs(old.materials, new.materials) : []
        let typeDiff = change.tables.contains(.fixtureTypes) ? Self.changedIDs(old.fixtureTypes, new.fixtureTypes) : []
        var lookClasses = classDiff
        if !materialDiff.isEmpty {
            for c in new.classes where c.materialID.map(materialDiff.contains) == true { lookClasses.insert(c.id) }
        }
        if !(lookClasses.isEmpty && materialDiff.isEmpty && typeDiff.isEmpty && meshesChanged.isEmpty && symbolsChanged.isEmpty) {
            func uses(_ n: StageNode) -> Bool {
                if lookClasses.contains(n.classID) { return true }
                if let t = n.kind.fixture?.gdtf?.fixtureTypeID, typeDiff.contains(t) { return true }
                if case .symbolInstance(let s) = n.kind, symbolsChanged.contains(s.symbolID) { return true }
                for item in n.kind.geometryItems {
                    switch item.source {
                    case .mesh(let ref):
                        if meshesChanged.contains(ref.meshID) { return true }
                        if ref.materials.contains(where: { $0.map(materialDiff.contains) ?? false }) { return true }
                    case .symbol(let s):
                        if symbolsChanged.contains(s) { return true }
                    }
                }
                return false
            }
            for (id, r) in records where !synced.contains(id) && uses(r.node) {
                guard let n = new.node(id) else { continue }
                statistics.lastUpdateKeyChecks += 1
                let key = geometryKey(for: n, in: new)
                if key != r.key { rebuildContent(r, node: n, key: key, in: new) }
            }
        }

        // 4. Anything left over from moves that the change could not name (defensive).
        if !change.removed.isEmpty || change.tables.contains(.sceneRoots) || change.tables.contains(.symbols) {
            for id in Array(records.keys) where !new.isInScene(id) { dropRecord(id) }
            if !change.removed.isEmpty || change.tables.contains(.symbols) {
                for id in Array(curveNodes.keys) where !new.isInScene(id) { removeCurve(id) }
            }
        }

        lastTables = RenderedTables(new)
        statistics.nodeEntities = records.count
        commitCurves()
        statistics.lastUpdateContentBuilds = statistics.contentBuilds - contentBuildsBefore
        if statistics.lastUpdateContentBuilds > 0 || !change.removed.isEmpty { sweepProductCache() }
        if !meshesChanged.isEmpty { resources.clearPreparedMeshes() }
        flushBeams()
        refreshSelection()
    }

    /// Follows a store: builds its document now and applies every later change.
    @discardableResult
    public func attach(to store: DocumentStore) -> DocumentStore.ObserverToken {
        load(store.document)
        attachedStore = store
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

    /// The node, its layer and its class are shown (the document's flags, under the presentation's
    /// ``visibilityOverrides``).
    func isLocallyVisible(_ node: StageNode, in doc: StageDocument) -> Bool {
        visibilityOverrides.isLocallyVisible(node, in: doc)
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
        if let set = batchedCurveSet(node) {
            records[id]?.entity.removeFromParent()
            records[id] = nil
            updateCurve(node, set, parent: parent, in: doc)
            return
        }
        removeCurve(id)
        let entity = Entity()
        entity.name = RenderEntityName.node(id)
        entity.components.set(StageNodeComponent(nodeID: id))
        let record = NodeRecord(entity: entity, node: node, key: geometryKey(for: node, in: doc))
        entity.transform = Transform(matrix: Self.localMatrix(node, in: doc))
        entity.isEnabled = isLocallyVisible(node, in: doc)
        records[id]?.entity.removeFromParent()
        records[id] = record
        buildContent(record, in: doc)
        parent.addChild(entity)
        for child in node.childIDs where records[child] == nil && curveNodes[child] == nil {
            createSubtree(child, under: entity, in: doc, visited: &visited)
        }
    }

    /// The scene nodes rendered under `id` (itself first), from the entity tree.
    private func renderedSubtree(of id: NodeID) -> [NodeID] {
        guard let r = records[id] else { return [] }
        var out: [NodeID] = []
        func visit(_ e: Entity) {
            if let c = e.components[StageNodeComponent.self] { out.append(c.nodeID) }
            for child in e.children where child.name != RenderEntityName.content { visit(child) }
        }
        visit(r.entity)
        return out
    }

    private func dropRecord(_ id: NodeID) {
        guard let r = records.removeValue(forKey: id) else { return }
        beamDirty.insert(id)
        r.entity.removeFromParent()
        pendingCollision.removeValue(forKey: id)?.cancel()
        highlights.removeValue(forKey: id)?.removeFromParent()
        contentVideos.removeValue(forKey: id)?.stop()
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
        if let set = batchedCurveSet(node) {
            if records[id] != nil { dropRecord(id) }
            updateCurve(node, set, parent: parent, in: doc)
            return
        }
        removeCurve(id)
        guard let r = records[id] else {
            var visited = Set<NodeID>()
            createSubtree(id, under: parent, in: doc, visited: &visited)
            return
        }
        if r.entity.parent !== parent { parent.addChild(r.entity) }
        r.node = node
        writeTransform(r, in: doc)
        r.entity.isEnabled = isLocallyVisible(node, in: doc)
        let key = geometryKey(for: node, in: doc)
        if key != r.key { rebuildContent(r, node: node, key: key, in: doc) }
        // Children the change did not list but that have no entity yet (moved in from a symbol).
        for child in node.childIDs where records[child] == nil && curveNodes[child] == nil {
            var visited: Set<NodeID> = [id]
            createSubtree(child, under: r.entity, in: doc, visited: &visited)
        }
    }

    private func rebuildContent(_ r: NodeRecord, node: StageNode, key: GeometryKey, in doc: StageDocument) {
        r.node = node
        r.key = key
        buildContent(r, in: doc)
    }

    func buildContent(_ r: NodeRecord, in doc: StageDocument) {
        statistics.contentBuilds += 1
        beamDirty.insert(r.node.id)
        r.content?.removeFromParent()
        pendingCollision.removeValue(forKey: r.node.id)?.cancel()
        let built = makeContent(for: r.node, in: doc)
        r.content = built.entity
        r.hit = built.hit
        r.selectionBounds = built.selectionBounds
        r.beams = built.beams
        r.specs = built.specs
        r.instanceSpec = built.instanceSpec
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

    /// Bumps the version of every mesh whose data changed. Returns the meshes that changed.
    @discardableResult
    private func refreshMeshVersions(_ doc: StageDocument) -> Set<MeshID> {
        var changed = Set<MeshID>()
        var seen = Set<MeshID>()
        for mesh in doc.meshes {
            seen.insert(mesh.id)
            if lastMeshes[mesh.id] != mesh {
                versionCounter += 1
                meshVersionTable[mesh.id] = versionCounter
                lastMeshes[mesh.id] = mesh
                changed.insert(mesh.id)
            }
        }
        for id in Array(lastMeshes.keys) where !seen.contains(id) {
            lastMeshes[id] = nil; meshVersionTable[id] = nil; changed.insert(id)
        }
        return changed
    }

    /// Bumps the version of every symbol whose look changed (nested symbols first). Returns those symbols.
    @discardableResult
    private func refreshSymbolVersions(_ doc: StageDocument) -> Set<SymbolID> {
        var changed = Set<SymbolID>()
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
                changed.insert(id)
            }
        }
        for s in doc.symbols { visit(s.id, stack: []) }
        for id in Array(symbolSignatures.keys) where doc.symbol(id) == nil {
            symbolSignatures[id] = nil; symbolVersionTable[id] = nil; templates[id] = nil; changed.insert(id)
        }
        return changed
    }

    // MARK: - Beams

    /// Prepares the additive beam material (R-06: `UnlitMaterial.Program` with `blendMode = .add`)
    /// and redraws the beams with it. Until then beams are alpha-blended.
    public func prepareBeamMaterials() async {
        await beamLayer.prepareAdditive()
    }

    /// Recomputes the beams of the nodes marked dirty during this update (moved subtrees, rebuilt
    /// content, dropped nodes, fixtures aiming at a moved focus point; everything after a layer or
    /// class-visibility change) and writes only their instance slots (F-10). F-07 recomputed every
    /// world transform and regenerated one merged mesh of all beams after every change.
    func flushBeams() {
        let beamsOn = options.beams == .simple && isLoaded
        var ids = beamDirty
        if beamsAllDirty {
            ids.formUnion(beamLayer.nodesWithBeams)
            for (id, r) in records where !r.beams.isEmpty || r.instanceSpec != nil { ids.insert(id) }
        }
        if beamsOn {
            for id in Array(ids) { if let fixtures = fixturesByFocus[id] { ids.formUnion(fixtures) } }
        } else {
            beamLayer.clear()
        }
        beamDirty.removeAll(); beamsAllDirty = false
        statistics.lastUpdateBeamNodes = ids.count
        guard !ids.isEmpty else { return }
        if beamsOn {
            statistics.beamBuilds += 1
            var focusPositions: [NodeID: SIMD3<Float>] = [:]
            for id in ids { updateBeams(id, focusPositions: &focusPositions) }
            beamLayer.commit()
        }
        if options.instancing {
            for id in ids { updateInstance(id) }
            instancer.commit()
        }
    }

    /// Places (or removes) a node's product instance at its current model-space transform.
    private func updateInstance(_ id: NodeID) {
        guard let r = records[id], let spec = r.instanceSpec, let content = r.content, r.entity.isEnabledInHierarchy else {
            instancer.remove(id)
            return
        }
        instancer.set(id, spec: spec, matrix: content.transformMatrix(relativeTo: root)) { instanceModel(spec) }
    }

    /// Nodes drawn as product instances (``RenderOptions/instancing``).
    public var instancedNodeCount: Int { instancer.instanceCount }

    func updateBeams(_ id: NodeID, focusPositions: inout [NodeID: SIMD3<Float>]) {
        guard let r = records[id], !r.beams.isEmpty, r.entity.isEnabledInHierarchy else {
            setBeamFocus(of: id, to: nil)
            beamLayer.set(id, beams: [])
            return
        }
        let focusID = r.node.kind.fixture?.focusPointID
        setBeamFocus(of: id, to: focusID)
        let m = r.entity.transformMatrix(relativeTo: root)
        let live = liveStates[id]
        var target: SIMD3<Float>?
        // Live pan and tilt aim the beam from the fixture's own frame instead of the focus point.
        if let focusID, live?.pan == nil && live?.tilt == nil {
            if let p = focusPositions[focusID] { target = p } else if let f = records[focusID] {
                target = f.entity.transformMatrix(relativeTo: root).columns.3.xyz
                focusPositions[focusID] = target
            }
        }
        beamLayer.set(id, beams: r.beams.compactMap { hint in
            var hint = hint
            if let live {
                guard let lit = Self.applyLive(live, to: hint, fixture: r.node.kind.fixture, time: liveTime) else { return nil }
                hint = lit
            }
            var b = hint.transformed(by: m)
            if let target {
                let v = target - b.apex
                if simd_length(v) > 0.05 { b.direction = simd_normalize(v) }
            }
            return b
        })
    }

    private func setBeamFocus(of id: NodeID, to focus: NodeID?) {
        let old = beamFocus[id]
        guard old != focus else { return }
        if let old {
            fixturesByFocus[old]?.remove(id)
            if fixturesByFocus[old]?.isEmpty == true { fixturesByFocus[old] = nil }
        }
        beamFocus[id] = focus
        if let focus { fixturesByFocus[focus, default: []].insert(id) }
    }

    /// IDs whose entry differs between two tables (added, removed or edited).
    static func changedIDs<T: Identifiable & Equatable>(_ a: IDTable<T>, _ b: IDTable<T>) -> Set<T.ID> where T.ID: Hashable {
        var out = Set<T.ID>()
        for x in a where b[x.id] != x { out.insert(x.id) }
        for x in b where a[x.id] == nil { out.insert(x.id) }
        return out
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
