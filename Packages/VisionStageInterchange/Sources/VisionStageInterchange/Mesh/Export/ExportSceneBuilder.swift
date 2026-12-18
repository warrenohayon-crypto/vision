import Foundation
import simd
import VisionStageCore

/// Turns a document (or a selection) into an ``ExportScene`` in model space (metres, Z up).
///
/// - **Which nodes:** the scope's scene nodes, without hidden ones unless `includeHidden`. A node
///   whose parent is not exported becomes a root at its world placement (layer elevation included).
/// - **Geometry:** document meshes (free geometry, imported geometry of parametric objects,
///   fixtures and focus points) with their materials resolved as the renderer does (slot material,
///   then class material, then class colour, then grey); symbol instances expanded (content
///   visibility as in the renderer, recursion guarded); catalog products and parametric objects
///   through a ``ProceduralGeometrySource``. Meshes and procedural models are shared between nodes.
/// - **Not exported, and reported:** light beams and effects, helper glyphs (focus points, lights,
///   cameras), annotations and 2D curves. Lights, cameras and annotations stay as empty nodes only
///   when they have exported children.
public struct ExportSceneBuilder {
    public var document: StageDocument
    public var scope: ExportScope
    public var includeHidden: Bool
    /// Nil = no procedural geometry (catalog products are left out).
    public var products: (any ProceduralGeometrySource)?

    public init(document: StageDocument, scope: ExportScope = .document, includeHidden: Bool = false,
                products: (any ProceduralGeometrySource)?) {
        self.document = document; self.scope = scope; self.includeHidden = includeHidden; self.products = products
    }

    private struct State {
        var scene = ExportScene()
        var report: ExportReport
        var materialIndex: [ExportScene.Material: Int] = [:]
        struct MeshKey: Hashable { var mesh: MeshID; var materials: [Int] }
        var meshIndex: [MeshKey: Int] = [:]
        var productIndex: [String: (mesh: Int, approximate: Bool)?] = [:]
        var approximatedProducts = 0
        var exportedProducts = 0
    }

    /// Builds the scene and records what was converted, approximated or left out in `report`.
    public func build(report: inout ExportReport, progress: ProgressReporter = .none) throws -> ExportScene {
        var state = State(report: report)
        defer { report = state.report }

        var candidates = scope.sceneNodeIDs(in: document)
        if !includeHidden {
            let visible = Set(document.visibleSceneNodeIDs())
            let before = candidates.count
            candidates = candidates.filter(visible.contains)
            if before > candidates.count {
                state.report.note("\(before - candidates.count) hidden object(s) were not exported (hidden objects, layers or classes).")
            }
        }
        let selected = Set(candidates)
        var roots: [NodeID] = []
        for id in candidates {
            guard let node = document.node(id) else { continue }
            if case .node(let parent) = node.parent, selected.contains(parent) { continue }
            roots.append(id)
        }

        var done = 0
        for id in roots {
            let world = document.worldTransform(of: id) ?? .identity
            if let index = try addSceneNode(id, transform: world.matrix, selected: selected, state: &state,
                                            progress: progress, done: &done, total: candidates.count) {
                state.scene.roots.append(index)
            }
        }
        if state.approximatedProducts > 0 {
            state.report.note("\(state.approximatedProducts) catalog or parametric object(s) were exported as boxes of their size.",
                              severity: .warning)
        }
        return state.scene
    }

    // MARK: Nodes

    /// Adds a scene node and its exported descendants; nil when it ends up empty.
    private func addSceneNode(_ id: NodeID, transform: simd_double4x4, selected: Set<NodeID>, state: inout State,
                              progress: ProgressReporter, done: inout Int, total: Int) throws -> Int? {
        guard let node = document.node(id) else { return nil }
        done += 1
        if done % 500 == 0 { try progress.report(Double(done) / Double(max(total, 1)), phase: "Collecting geometry") }

        var children: [Int] = []
        let content = addContent(of: node, symbolStack: [], state: &state)
        for child in node.childIDs where selected.contains(child) {
            guard let c = document.node(child) else { continue }
            if let index = try addSceneNode(child, transform: c.transform.matrix, selected: selected, state: &state,
                                            progress: progress, done: &done, total: total) {
                children.append(index)
            }
        }
        return finish(node, transform: transform, content: content, children: children, state: &state)
    }

    /// Symbol content (nodes under a symbol definition), relative to its parent.
    private func addSymbolContentNode(_ id: NodeID, symbolStack: Set<SymbolID>, depth: Int, state: inout State) -> Int? {
        guard depth < 64, let node = document.node(id) else { return nil }
        guard node.isVisible, document.classes[node.classID]?.isVisible ?? true else { return nil }
        let content = addContent(of: node, symbolStack: symbolStack, state: &state)
        var children: [Int] = []
        for child in node.childIDs {
            if let index = addSymbolContentNode(child, symbolStack: symbolStack, depth: depth + 1, state: &state) { children.append(index) }
        }
        return finish(node, transform: node.transform.matrix, content: content, children: children, state: &state)
    }

    private struct Content {
        var mesh: Int?
        /// Extra child nodes (geometry items with their own transforms, expanded symbols).
        var children: [Int] = []
    }

    private func finish(_ node: StageNode, transform: simd_double4x4, content: Content, children: [Int], state: inout State) -> Int? {
        let all = content.children + children
        guard content.mesh != nil || !all.isEmpty else { return nil }
        state.scene.nodes.append(ExportScene.Node(name: node.name.isEmpty ? Self.kindName(node.kind) : node.name,
                                                  transform: transform, mesh: content.mesh, children: all, sourceID: node.id))
        return state.scene.nodes.count - 1
    }

    // MARK: Content

    private func addContent(of node: StageNode, symbolStack: Set<SymbolID>, state: inout State) -> Content {
        let category = "object.\(node.kind.tag.rawValue)"
        switch node.kind {
        case .group:
            return Content()
        case .geometry(let g):
            if let curves = g.curves, !curves.curves.isEmpty {
                state.report.lost("curve", count: curves.curves.count,
                                  message: "“\(node.name)”: 2D curves are not exported to 3D mesh formats.", source: node.id.uuidString)
            }
            let c = itemsContent(g.items, node: node, symbolStack: symbolStack, state: &state)
            if c.mesh != nil || !c.children.isEmpty { state.report.converted(category) }
            return c
        case .parametric(let p):
            if !p.importedGeometry.isEmpty {
                state.report.converted(category)
                return itemsContent(p.importedGeometry, node: node, symbolStack: symbolStack, state: &state)
            }
            return productContent(node, state: &state)
        case .fixture(let f):
            if !f.geometry.isEmpty {
                state.report.converted(category)
                state.report.lost("beam", message: "“\(node.name)”: light beams are not exported.", source: node.id.uuidString)
                return itemsContent(f.geometry, node: node, symbolStack: symbolStack, state: &state)
            }
            return productContent(node, state: &state)
        case .focusPoint(let fp):
            if !fp.geometry.isEmpty {
                state.report.converted(category)
                return itemsContent(fp.geometry, node: node, symbolStack: symbolStack, state: &state)
            }
            state.report.lost(category, message: "“\(node.name)”: focus point markers are not exported.", source: node.id.uuidString)
            return Content()
        case .symbolInstance(let s):
            var c = Content()
            if let child = symbolNode(s.symbolID, transform: matrix_identity_double4x4, symbolStack: symbolStack, state: &state) {
                c.children.append(child)
                state.report.converted(category)
            }
            return c
        case .lightSource, .camera, .annotation:
            state.report.lost(category, message: "“\(node.name)”: \(Self.kindName(node.kind))s are not exported to 3D mesh formats.",
                              source: node.id.uuidString)
            return Content()
        }
    }

    /// A node holding a symbol's content, or nil if it is empty, unknown or recursive.
    private func symbolNode(_ id: SymbolID, transform: simd_double4x4, symbolStack: Set<SymbolID>, state: inout State) -> Int? {
        guard !symbolStack.contains(id), let definition = document.symbol(id) else {
            if symbolStack.contains(id) {
                state.report.lost("symbol", message: "Symbol \(id.uuidString) contains itself; the inner copy was not exported.")
            }
            return nil
        }
        let stack = symbolStack.union([id])
        var children: [Int] = []
        for root in definition.rootNodeIDs {
            if let index = addSymbolContentNode(root, symbolStack: stack, depth: 0, state: &state) { children.append(index) }
        }
        guard !children.isEmpty else { return nil }
        state.scene.nodes.append(ExportScene.Node(name: definition.name, transform: transform, children: children))
        return state.scene.nodes.count - 1
    }

    private func itemsContent(_ items: [GeometryItem], node: StageNode, symbolStack: Set<SymbolID>, state: inout State) -> Content {
        var c = Content()
        let classMaterial = classFallbackMaterial(node.classID, state: &state)
        for (i, item) in items.enumerated() {
            let m = item.transform.matrix
            switch item.source {
            case .mesh(let ref):
                guard let mesh = document.meshes[ref.meshID] else {
                    state.report.lost("mesh", message: "“\(node.name)”: mesh \(ref.meshID.uuidString) is missing.", source: node.id.uuidString)
                    continue
                }
                guard let index = meshIndex(mesh, ref: ref, fallback: classMaterial, state: &state) else { continue }
                if items.count == 1 && m == matrix_identity_double4x4 {
                    c.mesh = index
                } else {
                    state.scene.nodes.append(ExportScene.Node(name: mesh.name.isEmpty ? "\(node.name) \(i + 1)" : mesh.name,
                                                              transform: m, mesh: index))
                    c.children.append(state.scene.nodes.count - 1)
                }
            case .symbol(let id):
                if let child = symbolNode(id, transform: m, symbolStack: symbolStack, state: &state) { c.children.append(child) }
            }
        }
        return c
    }

    private func productContent(_ node: StageNode, state: inout State) -> Content {
        let category = "object.\(node.kind.tag.rawValue)"
        guard let products else {
            state.report.lost(category, message: "“\(node.name)”: catalog products were left out of this export.", source: node.id.uuidString)
            return Content()
        }
        guard let key = products.geometryKey(for: node, in: document) else {
            state.report.lost(category, message: "“\(node.name)”: no geometry is known for this object.", source: node.id.uuidString)
            return Content()
        }
        let entry: (mesh: Int, approximate: Bool)?
        if let cached = state.productIndex[key] {
            entry = cached
        } else {
            let g = products.geometry(for: node, in: document)
            entry = g.flatMap { g in addProcedural(g, state: &state).map { ($0, g.isApproximation) } }
            state.productIndex[key] = .some(entry)
        }
        guard let (index, approximate) = entry else {
            state.report.lost(category, message: "“\(node.name)”: no geometry is known for this object.", source: node.id.uuidString)
            return Content()
        }
        if approximate {
            state.approximatedProducts += 1
            state.report.approximated(category, message: "“\(node.name)” was exported as a box of its size.", source: node.id.uuidString)
        } else {
            state.report.converted(category)
        }
        if case .fixture = node.kind {
            state.report.lost("beam", message: "“\(node.name)”: light beams are not exported.", source: node.id.uuidString)
        }
        return Content(mesh: index)
    }

    // MARK: Meshes and materials

    private func materialIndex(_ m: ExportScene.Material, state: inout State) -> Int {
        if let i = state.materialIndex[m] { return i }
        state.scene.materials.append(m)
        state.materialIndex[m] = state.scene.materials.count - 1
        return state.scene.materials.count - 1
    }

    /// The material for slots without their own: class material, class colour, or grey.
    private func classFallbackMaterial(_ classID: ClassID, state: inout State) -> ExportScene.Material {
        guard let cls = document.classes[classID] else { return .fallback }
        if let m = cls.materialID.flatMap({ document.materials[$0] }) { return ExportScene.Material(m) }
        if let c = cls.color { return ExportScene.Material(name: cls.name, baseColor: c, roughness: 0.6, doubleSided: c.alpha < 1) }
        return .fallback
    }

    private func meshIndex(_ mesh: StageMesh, ref: MeshReference, fallback: ExportScene.Material, state: inout State) -> Int? {
        let parts = mesh.parts.filter { $0.indices.count >= 3 }
        guard !mesh.positions.isEmpty, !parts.isEmpty else { return nil }
        let slots = max(1, mesh.materialSlotCount)
        let materials = (0..<slots).map { slot -> Int in
            let id = slot < ref.materials.count ? ref.materials[slot] : nil
            let m = id.flatMap { document.materials[$0] }.map(ExportScene.Material.init) ?? fallback
            return materialIndex(m, state: &state)
        }
        let key = State.MeshKey(mesh: mesh.id, materials: materials)
        if let i = state.meshIndex[key] { return i }
        let normals = mesh.normals.count == mesh.positions.count ? mesh.normals : []
        let exportMesh = ExportScene.Mesh(name: mesh.name.isEmpty ? "Mesh" : mesh.name, positions: mesh.positions, normals: normals,
                                          parts: parts.map { .init(material: materials[min($0.materialSlot, slots - 1)], indices: $0.indices) })
        state.scene.meshes.append(exportMesh)
        state.meshIndex[key] = state.scene.meshes.count - 1
        state.report.converted("mesh")
        if ref.materials.compactMap({ $0.flatMap { document.materials[$0] } }).contains(where: { $0.baseColorTexture != nil || $0.normalTexture != nil }) {
            state.report.lost("texture", message: "Mesh “\(mesh.name)”: textures are not exported.")
        }
        return state.scene.meshes.count - 1
    }

    private func addProcedural(_ g: ProceduralGeometry, state: inout State) -> Int? {
        var mesh = ExportScene.Mesh(name: g.name, positions: [], normals: [], parts: [])
        var hasNormals = true
        for part in g.parts where part.indices.count >= 3 && !part.positions.isEmpty {
            let base = UInt32(mesh.positions.count)
            mesh.positions += part.positions
            if part.normals.count == part.positions.count { mesh.normals += part.normals } else { hasNormals = false }
            mesh.parts.append(.init(material: materialIndex(part.material, state: &state), indices: part.indices.map { $0 + base }))
        }
        guard !mesh.parts.isEmpty else { return nil }
        if !hasNormals { mesh.normals = [] }
        state.scene.meshes.append(mesh)
        return state.scene.meshes.count - 1
    }

    static func kindName(_ kind: NodeKind) -> String {
        switch kind {
        case .lightSource: "light source"
        case .camera: "camera"
        case .annotation: "annotation"
        case .focusPoint: "focus point"
        case .symbolInstance: "symbol instance"
        default: kind.tag.rawValue
        }
    }
}
