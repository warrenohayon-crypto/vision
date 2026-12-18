import Foundation
import simd
import VisionStageCore

/// Keeps mesh vertices near their local origin, because ``StageMesh`` stores them as `Float`.
///
/// A float has 24 bits of mantissa: about 8 µm of resolution at 100 m, but 1 mm at 10 km and
/// 6 cm at 500 km (survey coordinates in venue DWGs). The offset goes into the (double)
/// transform of whatever places the mesh, so nothing moves.
public enum MeshRecentring {
    /// Packs double-precision positions into floats around their bounds centre.
    ///
    /// Use this in importers **before** converting to float. Returns the local positions and the
    /// offset to add to the placing transform (`item.transform * StageTransform(translation: offset)`).
    /// If the centre is within `threshold` metres of the origin, nothing is moved and the offset is zero.
    public static func pack(_ positions: [SIMD3<Double>], threshold: Double = 0) -> (positions: [SIMD3<Float>], offset: SIMD3<Double>) {
        guard let bounds = ModelBounds(points: positions) else { return ([], .zero) }
        let centre = bounds.centre
        guard simd_length(centre) > threshold else { return (positions.map { SIMD3<Float>($0) }, .zero) }
        return (positions.map { SIMD3<Float>($0 - centre) }, centre)
    }

    /// Recentres float meshes already in a document and compensates every geometry item that
    /// uses them (in the scene and in symbols), so the world positions are unchanged.
    ///
    /// This cannot recover precision already lost in float; it keeps meshes renderable and
    /// editable near their origin. Returns the offset applied to each moved mesh.
    @discardableResult
    public static func recentreMeshes(in document: inout StageDocument, threshold: Double) throws -> [MeshID: SIMD3<Double>] {
        var offsets: [MeshID: SIMD3<Double>] = [:]
        for mesh in document.meshes.sortedByID {
            guard let b = mesh.bounds else { continue }
            let centre = (SIMD3<Double>(b.min) + SIMD3<Double>(b.max)) / 2
            guard simd_length(centre) > threshold else { continue }
            var moved = mesh
            moved.positions = mesh.positions.map { SIMD3<Float>(SIMD3<Double>($0) - centre) }
            document.meshes.upsert(moved)
            offsets[mesh.id] = centre
        }
        guard !offsets.isEmpty else { return [:] }
        for id in document.allNodeIDsInOrder() {
            guard let node = document.node(id) else { continue }
            var touched = false
            let kind = node.kind.mappingGeometryItems { item in
                guard case .mesh(let ref) = item.source, let offset = offsets[ref.meshID] else { return item }
                touched = true
                var moved = item
                moved.transform = item.transform * StageTransform(translation: offset)
                return moved
            }
            if touched { try document.updateNode(id) { $0.kind = kind } }
        }
        return offsets
    }
}

/// Converts a whole fragment built in a source space into model space.
///
/// For importers whose content is transforms and meshes (generic 3D, I-06): build the fragment
/// with source coordinates, then call ``convert(_:using:)`` once. Importers that build richer
/// content (curves, parametric parameters, annotations) should convert while parsing instead,
/// with ``CoordinateConversion``; this function does not touch those payloads and counts them.
public enum FragmentNormalizer {
    public struct Summary: Sendable, Equatable {
        public var nodes = 0
        public var geometryItems = 0
        public var meshes = 0
        public var layers = 0
        /// Nodes with length-valued payloads that were left as they were (curves, parametric
        /// parameters, annotations, light ranges, cameras). Non-zero means the importer must
        /// convert those itself.
        public var untouchedPayloads = 0
    }

    /// Converts node transforms (`C·T·C⁻¹`), geometry-item transforms, mesh positions and
    /// normals, and layer elevations (scaled; elevation is along Z in both spaces only when the
    /// source is Z-up, so a Y-up source should not have layer elevations).
    @discardableResult
    public static func convert(_ document: inout StageDocument, using conversion: CoordinateConversion) throws -> Summary {
        var summary = Summary()
        guard !conversion.isIdentity else { return summary }
        for mesh in document.meshes.sortedByID {
            document.meshes.upsert(conversion.mesh(mesh))
            summary.meshes += 1
        }
        for i in document.layers.indices where document.layers[i].elevation != 0 {
            document.layers[i].elevation = conversion.length(document.layers[i].elevation)
            summary.layers += 1
        }
        for id in document.allNodeIDsInOrder() {
            guard let node = document.node(id) else { continue }
            var items = 0
            let kind = node.kind.mappingGeometryItems { item in
                items += 1
                var converted = item
                converted.transform = conversion.transform(item.transform)
                return converted
            }
            try document.updateNode(id) {
                $0.transform = conversion.transform(node.transform)
                $0.kind = kind
            }
            summary.nodes += 1
            summary.geometryItems += items
            if hasLengthPayload(node.kind) { summary.untouchedPayloads += 1 }
        }
        return summary
    }

    static func hasLengthPayload(_ kind: NodeKind) -> Bool {
        switch kind {
        case .geometry(let g): g.curves != nil
        case .parametric(let p): !p.parameters.isEmpty
        case .annotation, .camera: true
        case .lightSource(let l): l.range != nil
        case .group, .symbolInstance, .fixture, .focusPoint: false
        }
    }
}
