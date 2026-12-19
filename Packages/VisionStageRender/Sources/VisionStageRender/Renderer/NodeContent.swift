import Foundation
import RealityKit
import simd
import VisionStageCore

/// What a node's content was built from. If it is unchanged after an edit, the content is kept and
/// only the transform or visibility is updated ("compare against the last rendered node", F-04 notes).
struct GeometryKey: Equatable {
    var kind: NodeKind
    var classLook: ClassLook
    /// Document materials the node's mesh references use, by value.
    var materials: [MaterialID: DocumentMaterialLook]
    var meshVersions: [MeshID: Int]
    var symbolVersions: [SymbolID: Int]
    var fixtureType: GDTFFixtureType?
}

/// The class properties geometry depends on.
struct ClassLook: Equatable {
    var color: StageColor?
    var material: DocumentMaterialLook?
}

/// A node's built content, before it is attached.
struct BuiltContent {
    var entity: Entity?
    var hit: HitShape?
    /// The box the selection outline goes around, in the node's frame.
    var selectionBounds: BoundingBox
    var beams: [BeamHint]
    /// Mesh entities whose triangles become their collision (``HitShape/Kind/staticMesh``). The
    /// collision goes on each mesh entity, so its item transform (scale included) applies.
    var staticMeshSources: [(entity: Entity, mesh: MeshResource)] = []
    /// Product specs whose cached meshes this content uses (so unused ones can be dropped).
    var specs: Set<ModelSpec> = []
    /// Set when the product is drawn as an instance (``RenderOptions/instancing``); `entity` then
    /// carries no model.
    var instanceSpec: ModelSpec?
}

/// A built symbol definition, cloned (sharing meshes) for every instance.
struct SymbolTemplate {
    var version: Int
    var entity: Entity
    var bounds: BoundingBox
    /// Bounds of each top-level content node, for large instances.
    var partBounds: [BoundingBox]
    var specs: Set<ModelSpec>
}

extension DocumentRenderer {
    static let defaultAccent = RenderColor(red: 0.25, green: 0.55, blue: 1.0)
    static let defaultFixtureColor = RenderColor(red: 1, green: 0.95, blue: 0.85)
    static let defaultMeshLook = DocumentMaterialLook(color: RenderColor(white: 0.6))

    // MARK: Keys

    func classLook(_ classID: ClassID, in doc: StageDocument) -> ClassLook {
        guard let cls = doc.classes[classID] else { return ClassLook(color: nil, material: nil) }
        return ClassLook(color: cls.color, material: cls.materialID.flatMap { doc.materials[$0] }.map(DocumentMaterialLook.init))
    }

    func geometryKey(for node: StageNode, in doc: StageDocument) -> GeometryKey {
        var materials: [MaterialID: DocumentMaterialLook] = [:]
        var meshes: [MeshID: Int] = [:]
        var symbols: [SymbolID: Int] = [:]
        for item in node.kind.geometryItems {
            switch item.source {
            case .mesh(let ref):
                meshes[ref.meshID] = meshVersions(ref.meshID)
                for id in ref.materials.compactMap({ $0 }) { materials[id] = doc.materials[id].map(DocumentMaterialLook.init) }
            case .symbol(let s):
                symbols[s] = symbolVersion(s)
            }
        }
        if case .symbolInstance(let s) = node.kind { symbols[s.symbolID] = symbolVersion(s.symbolID) }
        let type = node.kind.fixture?.gdtf.flatMap { doc.fixtureTypes[$0.fixtureTypeID] }
        return GeometryKey(kind: node.kind, classLook: classLook(node.classID, in: doc), materials: materials,
                           meshVersions: meshes, symbolVersions: symbols, fixtureType: type)
    }

    // MARK: Content

    /// Builds a node's own geometry (not its children) in the node's frame.
    func makeContent(for node: StageNode, in doc: StageDocument, symbolStack: Set<SymbolID> = []) -> BuiltContent {
        let look = classLook(node.classID, in: doc)
        let accent = look.color.map(RenderColor.init(linear:)) ?? Self.defaultAccent
        switch node.kind {
        case .group:
            return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: [])

        case .parametric(let p):
            if !p.importedGeometry.isEmpty {
                return itemsContent(p.importedGeometry, curves: nil, node: node, look: look, doc: doc, symbolStack: symbolStack)
            }
            let built = productContent(ProductModels.spec(for: p, accent: accent, catalog: catalog), instanced: symbolStack.isEmpty)
            // A parametric LED wall's content (D1-02) on its face.
            if let wall = LEDWallParameters(p, catalog: catalog), wall.content != nil,
               let face = ledContentEntity(wall, nodeID: symbolStack.isEmpty ? node.id : nil) {
                built.entity?.addChild(face)
            }
            return built

        case .fixture(let f):
            let color = f.color.map(RenderColor.init(cie:)) ?? look.color.map(RenderColor.init(linear:)) ?? Self.defaultFixtureColor
            if !f.geometry.isEmpty {
                var c = itemsContent(f.geometry, curves: nil, node: node, look: look, doc: doc, symbolStack: symbolStack)
                c.beams = [BeamHint(apex: .zero, direction: [0, 0, -1], length: 6, radius: 0.6, color: color, opacity: 0.15)]
                return c
            }
            let type = f.gdtf.flatMap { doc.fixtureTypes[$0.fixtureTypeID] }
            return productContent(ProductModels.spec(for: f, type: type, accent: color, catalog: catalog), instanced: symbolStack.isEmpty)

        case .geometry(let g):
            return itemsContent(g.items, curves: g.curves, node: node, look: look, doc: doc, symbolStack: symbolStack)

        case .symbolInstance(let s):
            return instanceContent(s.symbolID, doc: doc, symbolStack: symbolStack)

        case .focusPoint(let fp):
            if !fp.geometry.isEmpty {
                return itemsContent(fp.geometry, curves: nil, node: node, look: look, doc: doc, symbolStack: symbolStack)
            }
            return helperContent(.focusPoint, color: RenderColor(red: 1, green: 0.55, blue: 0.1))

        case .lightSource(let l):
            return helperContent(.lightSource, color: RenderColor(linear: l.color))

        case .camera:
            return helperContent(.camera, color: RenderColor(red: 0.55, green: 0.75, blue: 1))

        case .annotation(let a):
            return annotationContent(a, color: look.color.map(RenderColor.init(linear:)) ?? .white)
        }
    }

    /// A product's content. Scene nodes (not symbol content, which is cloned) are drawn as instances
    /// when ``RenderOptions/instancing`` is on.
    private func productContent(_ spec: ModelSpec, instanced: Bool) -> BuiltContent {
        let cached = resources.product(spec)
        let entity = Entity()
        let asInstance = instanced && options.instancing && cached.mesh != nil
        if let mesh = cached.mesh, !asInstance {
            entity.components.set(ModelComponent(mesh: mesh, materials: cached.materials.map(resources.material)))
        }
        return BuiltContent(entity: entity, hit: cached.hit, selectionBounds: cached.selectionBounds, beams: cached.beams,
                            specs: [spec], instanceSpec: asInstance ? spec : nil)
    }

    /// The shared model of an instanced product spec.
    func instanceModel(_ spec: ModelSpec) -> ModelComponent? {
        let cached = resources.product(spec)
        return cached.mesh.map { ModelComponent(mesh: $0, materials: cached.materials.map(resources.material)) }
    }

    /// Document meshes, inline symbols and 2D curves.
    private func itemsContent(_ items: [GeometryItem], curves: CurveSet?, node: StageNode, look: ClassLook,
                              doc: StageDocument, symbolStack: Set<SymbolID>) -> BuiltContent {
        let entity = Entity()
        var staticSources: [(entity: Entity, mesh: MeshResource)] = []
        var specs: Set<ModelSpec> = []
        for item in items {
            let m = simd_float4x4(item.transform)
            switch item.source {
            case .mesh(let ref):
                guard let mesh = doc.meshes[ref.meshID],
                      let resource = resources.documentMesh(mesh, version: meshVersions(ref.meshID)) else { continue }
                let slots = max(1, mesh.materialSlotCount)
                let materials: [any RealityKit.Material] = (0..<slots).map { slot in
                    let id = slot < ref.materials.count ? ref.materials[slot] : nil
                    let lookValue = id.flatMap { doc.materials[$0] }.map(DocumentMaterialLook.init)
                        ?? look.material
                        ?? look.color.map { DocumentMaterialLook(color: RenderColor(linear: $0)) }
                        ?? Self.defaultMeshLook
                    return resources.material(.document(lookValue))
                }
                let child = ModelEntity(mesh: resource, materials: materials)
                child.transform = Transform(matrix: m)
                entity.addChild(child)
                staticSources.append((child, resource))
            case .symbol(let id):
                guard !symbolStack.contains(id), let template = symbolTemplate(id, doc: doc, symbolStack: symbolStack) else { continue }
                let clone = template.entity.clone(recursive: true)
                clone.transform = Transform(matrix: m)
                entity.addChild(clone)
                specs.formUnion(template.specs)
            }
        }
        if let curves, !curves.curves.isEmpty,
           let mesh = resources.lineMesh(polylines: curves.curves.map { $0.polyline() }, leader: []) {
            let color = curves.strokeColor.map(RenderColor.init(linear:)) ?? look.color.map(RenderColor.init(linear:))
                ?? RenderColor(white: 0.85)
            entity.addChild(ModelEntity(mesh: mesh, materials: [resources.material(.glow(color))]))
        }
        guard !entity.children.isEmpty else {
            return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: [])
        }
        let bounds = entity.visualBounds(relativeTo: entity)
        if HitRules.isLarge(bounds.extents) && !staticSources.isEmpty {
            // A venue shell or other big imported mesh: any box would enclose the stage, so hit the
            // triangles themselves (built asynchronously, see `generateStaticCollision`).
            return BuiltContent(entity: entity, hit: HitShape(kind: .staticMesh, boxes: [], minSize: 0, keepsRealMinimum: false),
                                selectionBounds: bounds, beams: [], staticMeshSources: staticSources, specs: specs)
        }
        if HitRules.isLarge(bounds.extents) {
            let parts = entity.children.map { $0.visualBounds(relativeTo: entity) }.filter { !$0.isEmpty && !HitRules.isLarge($0.extents) }
            return BuiltContent(entity: entity, hit: HitShape(boxes: parts, minSize: HitRules.minPartThickness, keepsRealMinimum: false),
                                selectionBounds: bounds, beams: [], specs: specs)
        }
        return BuiltContent(entity: entity, hit: HitShape(boxes: [bounds], minSize: HitRules.minHitSize, keepsRealMinimum: true),
                            selectionBounds: bounds, beams: [], specs: specs)
    }

    private func instanceContent(_ symbolID: SymbolID, doc: StageDocument, symbolStack: Set<SymbolID>) -> BuiltContent {
        guard !symbolStack.contains(symbolID), let template = symbolTemplate(symbolID, doc: doc, symbolStack: symbolStack),
              !template.bounds.isEmpty else {
            return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: [])
        }
        let entity = Entity()
        entity.addChild(template.entity.clone(recursive: true))
        let hit = HitRules.isLarge(template.bounds.extents)
            ? HitShape(boxes: template.partBounds, minSize: HitRules.minPartThickness, keepsRealMinimum: false)
            : HitShape(boxes: [template.bounds], minSize: HitRules.minHitSize, keepsRealMinimum: true)
        return BuiltContent(entity: entity, hit: hit, selectionBounds: template.bounds, beams: [], specs: template.specs)
    }

    enum HelperKind { case focusPoint, lightSource, camera }

    private func helperContent(_ kind: HelperKind, color: RenderColor) -> BuiltContent {
        guard options.showHelpers else { return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: []) }
        let b = ModelBuilder()
        let glow = MaterialKey.glow(color)
        switch kind {
        case .focusPoint:
            b.sphere(0.06, glow, at: .zero)
            for axis: SIMD3<Float> in [[1, 0, 0], [0, 1, 0], [0, 0, 1]] { b.member(-axis * 0.2, axis * 0.2, r: 0.008, glow) }
        case .lightSource:
            b.sphere(0.08, glow, at: .zero)
        case .camera:
            // Looks along local −Z with +Y up (CameraSettings).
            b.box(0.12, 0.1, 0.18, ProductShapes.bodyGrey, at: [0, 0, 0.09])
            b.cyl(0.08, 0.035, glow, at: [0, 0, -0.04], axis: [0, 0, -1])
        }
        var merged: [MaterialKey: MeshData] = [:]
        for p in b.primitives { merged[p.material, default: MeshData()].append(p.mesh) }
        let keys = Array(merged.keys)
        let descriptors = keys.enumerated().map { merged[$1]!.descriptor(name: "helper\($0)", materialIndex: UInt32($0)) }
        guard let mesh = try? MeshResource.generate(from: descriptors) else {
            return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: [])
        }
        let entity = ModelEntity(mesh: mesh, materials: keys.map(resources.material))
        let bounds = entity.visualBounds(relativeTo: entity)
        return BuiltContent(entity: entity, hit: HitShape(boxes: [bounds], minSize: HitRules.minHitSize, keepsRealMinimum: true),
                            selectionBounds: bounds, beams: [])
    }

    private func annotationContent(_ a: Annotation, color: RenderColor) -> BuiltContent {
        let entity = Entity()
        if let mesh = resources.textMesh(a.text, height: Float(a.textHeight)) {
            let text = ModelEntity(mesh: mesh, materials: [resources.material(.glow(color))])
            let b = text.visualBounds(relativeTo: text)
            text.position = [-b.center.x, -b.center.y, 0]
            let pivot = Entity()
            pivot.addChild(text)
            if a.isBillboard { pivot.components.set(BillboardComponent()) }
            entity.addChild(pivot)
        }
        let leader = a.leader.map { SIMD3<Float>($0) }
        if leader.count > 1, let mesh = resources.lineMesh(polylines: [], leader: leader, width: 0.01) {
            entity.addChild(ModelEntity(mesh: mesh, materials: [resources.material(.glow(color))]))
        }
        guard !entity.children.isEmpty else { return BuiltContent(entity: nil, hit: nil, selectionBounds: BoundingBox(), beams: []) }
        let bounds = entity.visualBounds(relativeTo: entity)
        return BuiltContent(entity: entity, hit: HitShape(boxes: [bounds], minSize: HitRules.minHitSize, keepsRealMinimum: true),
                            selectionBounds: bounds, beams: [])
    }

    // MARK: Symbols

    /// The template for a symbol at its current version, built once and cloned for every instance.
    func symbolTemplate(_ id: SymbolID, doc: StageDocument, symbolStack: Set<SymbolID>) -> SymbolTemplate? {
        let version = symbolVersion(id)
        if let t = templates[id], t.version == version { return t }
        guard let definition = doc.symbol(id) else { return nil }
        let stack = symbolStack.union([id])
        let root = Entity()
        root.name = "symbol_\(id.uuidString)"
        var visited = Set<NodeID>()
        var specs = Set<ModelSpec>()
        var merged = SymbolCurves()
        for rootID in definition.rootNodeIDs {
            if let e = makeSymbolContentEntity(rootID, doc: doc, stack: stack, visited: &visited, specs: &specs,
                                               matrix: matrix_identity_float4x4, visible: true, curves: &merged) { root.addChild(e) }
        }
        for e in merged.entities(curves) { root.addChild(e) }
        let parts = root.children.filter(\.isEnabled).map { $0.visualBounds(relativeTo: root) }.filter { !$0.isEmpty }
        let t = SymbolTemplate(version: version, entity: root, bounds: root.visualBounds(relativeTo: root), partBounds: parts,
                               specs: specs)
        templates[id] = t
        return t
    }

    /// Symbol content: transforms, class and own visibility, geometry; no collision or node component
    /// (taps on an instance select the instance).
    /// Plain curve nodes are not given entities here: their curves are merged into a few meshes per
    /// colour and line weight (`curves`, in symbol space; PERF-02), so a block of 150,000 DXF lines is
    /// a handful of entities, not 150,000 cloned for every instance.
    private func makeSymbolContentEntity(_ id: NodeID, doc: StageDocument, stack: Set<SymbolID>, visited: inout Set<NodeID>,
                                         specs: inout Set<ModelSpec>, matrix parent: simd_float4x4, visible parentVisible: Bool,
                                         curves merged: inout SymbolCurves) -> Entity? {
        guard visited.insert(id).inserted, let node = doc.node(id) else { return nil }
        let matrix = parent * simd_float4x4(node.transform)
        let visible = parentVisible && node.isVisible && (doc.classes[node.classID]?.isVisible ?? true)
        if let set = batchedCurveSet(node) {
            if visible { merged.add(set, key: curveKey(node, set, in: doc), matrix: matrix) }
            return nil
        }
        let e = Entity()
        e.name = RenderEntityName.node(id)
        e.transform = Transform(matrix: simd_float4x4(node.transform))
        e.isEnabled = node.isVisible && (doc.classes[node.classID]?.isVisible ?? true)
        let built = makeContent(for: node, in: doc, symbolStack: stack)
        specs.formUnion(built.specs)
        if let content = built.entity {
            content.name = RenderEntityName.content
            e.addChild(content)
        }
        for child in node.childIDs {
            if let c = makeSymbolContentEntity(child, doc: doc, stack: stack, visited: &visited, specs: &specs,
                                               matrix: matrix, visible: visible, curves: &merged) { e.addChild(c) }
        }
        return e
    }

    /// Curves of a symbol's plain curve nodes, merged by colour and line weight (symbol space).
    struct SymbolCurves {
        var points: [CurveBucketKey: [SIMD3<Float>]] = [:]

        mutating func add(_ set: CurveSet, key: CurveBucketKey, matrix m: simd_float4x4) {
            var key = key
            key.layer = nil
            var out = points[key] ?? []
            for curve in set.curves {
                let line = curve.polyline()
                guard line.count > 1 else { continue }
                var prev = (m * SIMD4(line[0].x, line[0].y, 0, 1)).xyz
                for p in line.dropFirst() {
                    let q = (m * SIMD4(p.x, p.y, 0, 1)).xyz
                    out.append(prev); out.append(q)
                    prev = q
                }
            }
            points[key] = out
        }

        /// One entity per chunk of at most ``CurveBatchLayer/maxSegmentsPerChunk`` segments.
        @MainActor func entities(_ layer: CurveBatchLayer) -> [Entity] {
            var out: [Entity] = []
            let chunk = CurveBatchLayer.maxSegmentsPerChunk * 2
            for key in points.keys.sorted(by: { ($0.weight, $0.color.red, $0.color.green, $0.color.blue) < ($1.weight, $1.color.red, $1.color.green, $1.color.blue) }) {
                let all = points[key]!
                var start = 0
                while start < all.count {
                    let slice = Array(all[start..<min(start + chunk, all.count)])
                    start += chunk
                    var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                    for p in slice { lo = simd_min(lo, p); hi = simd_max(hi, p) }
                    guard let mesh = CurveBatchLayer.tubeMesh([slice], segments: slice.count / 2, weight: key.weight, lo: lo, hi: hi) else { continue }
                    let e = ModelEntity(mesh: mesh, materials: [layer.material(key.color)])
                    e.name = "symbol_curves"
                    out.append(e)
                }
            }
            return out
        }
    }

    /// What a symbol's look depends on: its content nodes and everything their geometry keys use.
    struct SymbolSignature: Equatable {
        var nodes: [StageNode]
        var keys: [GeometryKey]
        var classVisible: [Bool]
    }

    func symbolSignature(_ id: SymbolID, in doc: StageDocument) -> SymbolSignature? {
        guard let def = doc.symbol(id) else { return nil }
        var seen = Set<NodeID>()
        let ids = def.rootNodeIDs.flatMap { doc.subtreeIDs(of: $0) }.filter { seen.insert($0).inserted }
        let nodes = ids.compactMap { doc.node($0) }
        return SymbolSignature(nodes: nodes, keys: nodes.map { geometryKey(for: $0, in: doc) },
                               classVisible: nodes.map { doc.classes[$0.classID]?.isVisible ?? true })
    }
}
