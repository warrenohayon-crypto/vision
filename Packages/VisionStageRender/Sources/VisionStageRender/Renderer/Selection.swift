import Foundation
import RealityKit
import simd
import VisionStageCore

extension DocumentRenderer {
    /// The selected scene nodes.
    public var selectedNodeIDs: Set<NodeID> { selection }

    /// Shows an outline around each selected node. The outline is a child of the node's entity, so it
    /// follows drags and transform edits; it is redrawn when the node's geometry is rebuilt and removed
    /// with the node. It has no collision.
    public func setSelection(_ ids: some Sequence<NodeID>) {
        selection = Set(ids)
        refreshSelection()
    }

    func refreshSelection(forceLayout: Bool = false) {
        for (id, h) in highlights where !selection.contains(id) || (records[id] == nil && !curves.contains(id)) {
            h.removeFromParent()
            highlights[id] = nil
        }
        for id in selection {
            // A batched curve (PERF-02) has no entity: its outline goes in the curve layer, in model space.
            if records[id] == nil, curves.contains(id) {
                guard let bounds = curves.bounds(of: id), curves.members[id]?.visible == true else {
                    highlights.removeValue(forKey: id)?.removeFromParent()
                    continue
                }
                let existing = highlights[id]
                if let existing, existing.parent === curves.entity, !forceLayout,
                   existing.components[HighlightComponent.self]?.bounds == bounds { continue }
                existing?.removeFromParent()
                let h = makeHighlight(around: bounds)
                curves.entity.addChild(h)
                highlights[id] = h
                continue
            }
            guard let r = records[id], !r.selectionBounds.isEmpty else {
                highlights.removeValue(forKey: id)?.removeFromParent()
                continue
            }
            let existing = highlights[id]
            let bounds = r.selectionBounds
            if let existing, existing.parent === r.entity, !forceLayout,
               existing.components[HighlightComponent.self]?.bounds == bounds { continue }
            existing?.removeFromParent()
            let h = makeHighlight(around: bounds)
            r.entity.addChild(h)
            highlights[id] = h
        }
    }

    /// An outline box: 12 thin edges around `bounds`, at least `minRealHighlightThickness` thick in the
    /// real world at the current display scale.
    private func makeHighlight(around bounds: BoundingBox) -> Entity {
        let e = Entity()
        e.name = RenderEntityName.selection
        e.components.set(HighlightComponent(bounds: bounds))
        let t = max(options.highlightThickness, options.minRealHighlightThickness / max(displayScale, 1e-6))
        let margin = SIMD3<Float>(repeating: 2 * t)
        let lo = bounds.min - margin, hi = bounds.max + margin
        let size = hi - lo, center = (lo + hi) / 2
        var data = MeshData()
        for axis in 0..<3 {
            var edge = SIMD3<Float>(repeating: t)
            edge[axis] = size[axis] + t
            let box = MeshData.box(edge)
            let (a, b) = ((axis + 1) % 3, (axis + 2) % 3)
            for sa: Float in [-0.5, 0.5] {
                for sb: Float in [-0.5, 0.5] {
                    var p = center
                    p[a] += sa * size[a]
                    p[b] += sb * size[b]
                    data.append(box, transform: .translation(p))
                }
            }
        }
        if let mesh = try? MeshResource.generate(from: [data.descriptor(name: "selection", materialIndex: 0)]) {
            e.components.set(ModelComponent(mesh: mesh, materials: [UnlitMaterial(color: options.highlightColor.materialColor)]))
        }
        return e
    }
}

/// Remembers what an outline was drawn around.
struct HighlightComponent: Component {
    var bounds: BoundingBox
}
