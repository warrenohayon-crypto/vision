import Foundation
import VisionStageCore
import VisionStageInterchange
import VisionStageRender

/// The generic 3D exporters (I-07), for the app to register at launch:
///
/// ```swift
/// var registry = FormatRegistry()
/// MeshImportLoaders.register(in: &registry)   // also registers these exporters
/// registry.exportableFormats                   // … GLB, glTF, USDZ, OBJ, STL (plus MVR when registered)
/// ```
///
/// They export catalog products and parametric objects with the renderer's own procedural models
/// (``RenderedProductGeometry``), so an export looks like the 3D view.
public enum MeshExporters {
    public static func exporter(catalog: ProductCatalog = .bundled) -> MeshExporter {
        MeshExporter(products: RenderedProductGeometry(catalog: catalog), catalog: catalog)
    }

    /// Registers ``exporter(catalog:)`` for GLB, glTF, USDZ, OBJ and STL.
    public static func register(in registry: inout FormatRegistry, catalog: ProductCatalog = .bundled) {
        registry.register(exporter(catalog: catalog))
    }
}

/// ``ProceduralGeometrySource`` backed by the renderer's product models (`ProductGeometry` in
/// `VisionStageRender`): the same truss, decks, roofs and fixtures as the 3D view, without beams
/// and effects.
public struct RenderedProductGeometry: ProceduralGeometrySource {
    public var geometry: ProductGeometry

    public init(catalog: ProductCatalog = .bundled) { geometry = ProductGeometry(catalog: catalog) }

    public func geometryKey(for node: StageNode, in document: StageDocument) -> String? {
        geometry.modelKey(for: node, in: document)
    }

    public func geometry(for node: StageNode, in document: StageDocument) -> ProceduralGeometry? {
        guard let parts = geometry.parts(for: node, in: document), !parts.isEmpty else { return nil }
        let name = productName(node) ?? node.name
        return ProceduralGeometry(name: name.isEmpty ? "Product" : name, parts: parts.map { part in
            var material = ExportScene.Material(part.material)
            material.doubleSided = part.doubleSided || material.doubleSided
            return .init(material: material, positions: part.positions, normals: part.normals, indices: part.indices)
        })
    }

    private func productName(_ node: StageNode) -> String? {
        let id = node.kind.parametric?.catalogProductID ?? node.kind.fixture?.catalogProductID
        return id.flatMap { geometry.catalog.product(id: $0) }.map { "\($0.brand) \($0.model)" }
    }
}
