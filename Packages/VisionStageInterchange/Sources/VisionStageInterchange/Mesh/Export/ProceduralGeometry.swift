import Foundation
import simd
import VisionStageCore

/// Geometry for objects the document stores as parameters, not meshes: catalog products,
/// parametric decks, truss, roofs, and fixtures without their own geometry.
///
/// The renderer's procedural models live in `VisionStageRender` (RealityKit), which this package
/// must not depend on, so the exporters take them through this protocol.
/// `VisionStageMeshImport` provides the renderer-backed source (`RenderedProductGeometry`), which
/// gives exports the same truss, decks and fixtures as the 3D view. Without it,
/// ``BoxProductGeometry`` writes a box of each object's size.
public protocol ProceduralGeometrySource: Sendable {
    /// A key equal for every node whose geometry is identical (same product, size and colour),
    /// so the exporters build it once and share the mesh. Nil = the node has no procedural geometry.
    func geometryKey(for node: StageNode, in document: StageDocument) -> String?

    /// The node's geometry in its own frame (model space: metres, Z up). Called once per key.
    func geometry(for node: StageNode, in document: StageDocument) -> ProceduralGeometry?
}

/// One procedural model: parts in the node's frame, one material each.
public struct ProceduralGeometry: Sendable {
    public struct Part: Sendable {
        public var material: ExportScene.Material
        public var positions: [SIMD3<Float>]
        /// Empty, or one per position.
        public var normals: [SIMD3<Float>]
        public var indices: [UInt32]

        public init(material: ExportScene.Material, positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) {
            self.material = material; self.positions = positions; self.normals = normals; self.indices = indices
        }
    }

    public var name: String
    public var parts: [Part]
    /// True when this is a stand-in (a box of the object's size), reported as approximated.
    public var isApproximation: Bool

    public init(name: String, parts: [Part], isApproximation: Bool = false) {
        self.name = name; self.parts = parts; self.isApproximation = isApproximation
    }
}

/// The fallback ``ProceduralGeometrySource``: a grey box of the object's size, sized as the MVR
/// exporter sizes it (parameters, then the catalog product, then the type's default), base on the
/// node's origin. Used when the renderer-backed source is not available.
public struct BoxProductGeometry: ProceduralGeometrySource {
    public var catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    /// X width, Y depth, Z height in metres, or nil.
    func size(for node: StageNode) -> SIMD3<Double>? {
        switch node.kind {
        case .parametric(let p) where p.importedGeometry.isEmpty:
            var size: SIMD3<Double>? = MVRSceneWriter.defaultSize(p.typeID)
            if let product = p.catalogProductID.flatMap({ catalog.product(id: $0) }) { size = product.size }
            func length(_ key: String) -> Double? { p.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
            guard var s = size ?? (length("width") != nil ? SIMD3(1, 1, 1) : nil) else { return nil }
            if let w = length("width") { s.x = w }
            if let d = length("depth") { s.y = d }
            if let h = length("height") { s.z = h }
            if let c = length("clearance") { s.z = c }
            if p.typeID == .truss {
                if let l = length("length") { s.x = l }
                if let profile = p.parameters["profile"]?.stringValue, let t = MVRSceneWriter.trussProfileSize(profile) { s.y = t; s.z = t }
                if let t = length("size") { s.y = t; s.z = t }
            }
            return s
        case .fixture(let f) where f.geometry.isEmpty:
            return f.catalogProductID.flatMap { catalog.product(id: $0) }?.size ?? SIMD3(0.4, 0.25, 0.6)
        default:
            return nil
        }
    }

    /// A parametric deck (D1-01), drawn from its layout rather than as a box.
    func deck(of node: StageNode) -> DeckParameters? {
        guard case .parametric(let p) = node.kind, p.importedGeometry.isEmpty else { return nil }
        return DeckParameters(p)
    }

    /// A parametric LED wall or line array (D1-02), drawn from its model rather than as a box.
    func parametricModel(of node: StageNode) -> ParametricModel? {
        guard case .parametric(let p) = node.kind, ParametricModel.isD1_02Object(p) else { return nil }
        return ParametricModel.model(for: p, catalog: catalog)
    }

    public func geometryKey(for node: StageNode, in document: StageDocument) -> String? {
        if let deck = deck(of: node) { return "deck \(deck)" }
        if case .parametric(let p) = node.kind, ParametricModel.isD1_02Object(p), p.importedGeometry.isEmpty {
            var params = p.parameters
            params[LEDWallParameters.Key.content] = nil
            return "parametric \(p.typeID) \(params.sorted { $0.key < $1.key })"
        }
        return size(for: node).map { "box \($0.x) \($0.y) \($0.z)" }
    }

    public func geometry(for node: StageNode, in document: StageDocument) -> ProceduralGeometry? {
        if let deck = deck(of: node) {
            let layout = DeckLayout(deck)
            let mesh = layout.mesh()
            let parts = mesh.parts.compactMap { part -> ProceduralGeometry.Part? in
                guard part.materialSlot < layout.surfaces.count else { return nil }
                let surface = layout.surfaces[part.materialSlot]
                let m = layout.material(for: surface)
                let material = ExportScene.Material(name: "Deck \(surface.rawValue)", baseColor: m.color, metallic: m.metallic,
                                                    roughness: m.roughness)
                // Each part keeps only its own vertices.
                var map: [UInt32: UInt32] = [:]
                var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
                let indices = part.indices.map { i -> UInt32 in
                    if let j = map[i] { return j }
                    let j = UInt32(positions.count)
                    positions.append(mesh.positions[Int(i)]); normals.append(mesh.normals[Int(i)])
                    map[i] = j
                    return j
                }
                return .init(material: material, positions: positions, normals: normals, indices: indices)
            }
            return ProceduralGeometry(name: node.name, parts: parts)
        }
        if let model = parametricModel(of: node) {
            return ProceduralGeometry(name: node.name, parts: Self.parts(of: model))
        }
        guard let size = size(for: node) else { return nil }
        let box = SampleDocuments.boxMesh(name: "Box", size: SIMD3<Float>(size))
        let material = ExportScene.Material(name: "Product", baseColor: StageColor(red: 0.35, green: 0.35, blue: 0.35), roughness: 0.6)
        return ProceduralGeometry(name: "\(node.name) box", parts: [
            .init(material: material, positions: box.positions, normals: box.normals, indices: box.parts.flatMap(\.indices)),
        ], isApproximation: true)
    }
}

extension BoxProductGeometry {
    /// A parametric model's solid parts, one per material (overlays are left out).
    static func parts(of model: ParametricModel) -> [ProceduralGeometry.Part] {
        let mesh = model.mesh(name: "Parametric")
        let materials = model.solidMaterials
        return mesh.parts.compactMap { part -> ProceduralGeometry.Part? in
            guard part.materialSlot < materials.count, !part.indices.isEmpty else { return nil }
            let m = model.materials[materials[part.materialSlot]]
            var map: [UInt32: UInt32] = [:]
            var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
            let indices = part.indices.map { i -> UInt32 in
                if let j = map[i] { return j }
                let j = UInt32(positions.count)
                positions.append(mesh.positions[Int(i)]); normals.append(mesh.normals[Int(i)])
                map[i] = j
                return j
            }
            return .init(material: ExportScene.Material(name: m.name, baseColor: m.color, metallic: m.metallic, roughness: m.roughness),
                         positions: positions, normals: normals, indices: indices)
        }
    }
}
