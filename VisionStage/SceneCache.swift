//
//  SceneCache.swift
//  VisionStage
//

import Foundation
import RealityKit
import UIKit

// MARK: - Scene cache

/// Keeps one entity per stage element and only rebuilds an element's model
/// when something that changes its geometry changes (moving it just updates
/// the transform), so big rigs stay smooth while you edit them.
@MainActor
final class SceneCache {
    let root = Entity()
    private var entries: [UUID: Entry] = [:]

    private struct Entry {
        var signature: String
        var entity: Entity
        /// Box the selection highlight goes around, in the entity's space.
        var selectionBounds: BoundingBox
    }

    // Selection: one label and one highlight, moved onto the selected
    // element's container so they follow it (drags included).
    private let selectionAnchor = Entity()
    private let labelPivot = Entity()
    private var labelText: String?
    private weak var highlightedEntity: Entity?

    /// The element being dragged, if any. Kept here (not in SwiftUI state or
    /// the model) so a drag doesn't re-render the panel on every frame.
    struct Drag {
        let id: UUID
        /// The element's position when the drag started (root space).
        let startPosition: SIMD3<Float>
        /// Where the pinch started (root space).
        let startPinch: SIMD3<Float>
        /// Where the entity is now (root space).
        var position: SIMD3<Float>
    }
    private(set) var drag: Drag?

    /// Grid the drag snaps to, in meters.
    static let dragSnap: Float = 0.1

    func elementID(for entity: Entity) -> UUID? {
        var e: Entity? = entity
        while let current = e {
            if current.name.hasPrefix("stage_"), let id = UUID(uuidString: String(current.name.dropFirst(6))) {
                return id
            }
            e = current.parent
        }
        return nil
    }

    init() {
        selectionAnchor.name = "selection"
        labelPivot.components.set(BillboardComponent())
        selectionAnchor.addChild(labelPivot)
    }

    func sync(with elements: [StageElement], selectedID: UUID?) {
        let visible = elements.filter(\.isActive)
        let ids = Set(visible.map(\.id))
        for (id, entry) in entries where !ids.contains(id) {
            entry.entity.removeFromParent()
            entries[id] = nil
        }
        for element in visible {
            let sig = signature(of: element)
            let entity: Entity
            if let entry = entries[element.id], entry.signature == sig {
                entity = entry.entity
            } else {
                entries[element.id]?.entity.removeFromParent()
                entity = StageEntityBuilder.makeEntity(for: element)
                let bounds = StageEntityBuilder.selectionBounds(for: element, container: entity)
                root.addChild(entity)
                entries[element.id] = Entry(signature: sig, entity: entity, selectionBounds: bounds)
            }
            // The dragged entity is moved directly; don't snap it back to the
            // model's (stale) position if something else changes mid-drag.
            if let drag, drag.id == element.id {
                entity.position = drag.position
            } else {
                entity.position = element.position
            }
            entity.orientation = simd_quatf(angle: element.rotation * .pi / 180, axis: [0, 1, 0])
        }
        updateSelection(selectedID.flatMap { id in visible.first { $0.id == id } })
    }

    // MARK: Selection

    /// Label font size and highlight edge thickness, in meters.
    static let labelFontSize: CGFloat = 0.1
    static let highlightThickness: Float = 0.02
    private static let highlightMargin: Float = 0.04

    private func updateSelection(_ element: StageElement?) {
        guard let element, let entry = entries[element.id] else {
            selectionAnchor.removeFromParent()
            highlightedEntity = nil
            return
        }
        if highlightedEntity !== entry.entity {
            rebuildHighlight(around: entry.selectionBounds)
            labelPivot.position = [entry.selectionBounds.center.x, entry.selectionBounds.max.y + 0.15, entry.selectionBounds.center.z]
            entry.entity.addChild(selectionAnchor)
            highlightedEntity = entry.entity
        }
        let text = element.name.isEmpty ? element.type.displayName : element.name
        if text != labelText {
            rebuildLabel(text)
            labelText = text
        }
        // Keep the label a fixed real-world size even if the scene is scaled.
        labelPivot.setScale([1, 1, 1], relativeTo: nil)
    }

    /// An outline box: 12 thin edges around `bounds`.
    private func rebuildHighlight(around bounds: BoundingBox) {
        selectionAnchor.children.filter { $0 !== labelPivot }.forEach { $0.removeFromParent() }
        let m = SIMD3<Float>(repeating: Self.highlightMargin)
        let lo = bounds.min - m, hi = bounds.max + m
        let size = hi - lo, center = (lo + hi) / 2
        let t = Self.highlightThickness
        let material = UnlitMaterial(color: .systemYellow)
        for axis in 0..<3 {
            var edge = SIMD3<Float>(repeating: t)
            edge[axis] = size[axis] + t
            let mesh = MeshResource.generateBox(size: edge)
            let (a, b) = ((axis + 1) % 3, (axis + 2) % 3)
            for sa: Float in [-0.5, 0.5] {
                for sb: Float in [-0.5, 0.5] {
                    var p = center
                    p[a] += sa * size[a]
                    p[b] += sb * size[b]
                    let e = ModelEntity(mesh: mesh, materials: [material])
                    e.position = p
                    selectionAnchor.addChild(e)
                }
            }
        }
    }

    /// Centred white text on a dark backing; the parent faces the viewer.
    private func rebuildLabel(_ text: String) {
        labelPivot.children.removeAll()
        let label = ModelEntity(
            mesh: .generateText(text, extrusionDepth: 0.001,
                                font: .systemFont(ofSize: Self.labelFontSize, weight: .semibold),
                                alignment: .center),
            materials: [UnlitMaterial(color: .white)]
        )
        let b = label.visualBounds(relativeTo: nil)
        label.position = [-b.center.x, -b.center.y, 0.002]
        let pad: Float = 0.04
        let backing = ModelEntity(
            mesh: .generatePlane(width: b.extents.x + 2 * pad, height: b.extents.y + 2 * pad,
                                 cornerRadius: (b.extents.y + 2 * pad) / 2),
            materials: [UnlitMaterial(color: UIColor(white: 0, alpha: 0.6))]
        )
        labelPivot.addChild(backing)
        labelPivot.addChild(label)
    }

    // MARK: Dragging

    /// True if a drag of `id` that started at `startPinch` is in progress.
    func isDragging(_ id: UUID, startPinch: SIMD3<Float>) -> Bool {
        drag?.id == id && drag?.startPinch == startPinch
    }

    /// Starts a drag of `id` from `startPinch`, discarding any earlier drag
    /// (SwiftUI doesn't call `onEnded` when a gesture is cancelled).
    func beginDrag(_ id: UUID, from position: SIMD3<Float>, startPinch: SIMD3<Float>) {
        cancelDrag()
        guard entries[id] != nil else { return }
        drag = Drag(id: id, startPosition: position, startPinch: startPinch, position: position)
    }

    /// Drops the current drag and puts its entity back where it started.
    func cancelDrag() {
        guard let d = drag else { return }
        drag = nil
        moveEntity(d.id, to: d.startPosition)
    }

    /// Moves the dragged entity to follow the pinch, without touching the model.
    func updateDrag(pinch: SIMD3<Float>) {
        guard var d = drag else { return }
        d.position = Self.dragTarget(start: d.startPosition, startPinch: d.startPinch, pinch: pinch)
        drag = d
        moveEntity(d.id, to: d.position)
    }

    /// Ends the drag and returns where the element ended up (root space).
    func endDrag() -> Drag? {
        defer { drag = nil }
        return drag
    }

    /// Moves an element's entity directly (root space), without a rebuild.
    func moveEntity(_ id: UUID, to position: SIMD3<Float>) {
        entries[id]?.entity.position = position
    }

    /// The element's start position moved by the pinch's X/Z offset, snapped
    /// to `dragSnap`. The offset is snapped (not the result) so an element
    /// that sits off the grid doesn't hop when the drag starts. Height is kept.
    static func dragTarget(start: SIMD3<Float>, startPinch: SIMD3<Float>, pinch: SIMD3<Float>) -> SIMD3<Float> {
        let snap = { (v: Float) in (v / dragSnap).rounded() * dragSnap }
        return [start.x + snap(pinch.x - startPinch.x), start.y, start.z + snap(pinch.z - startPinch.z)]
    }

    private func signature(of e: StageElement) -> String {
        // Everything the builder reads except position/rotation (set on the
        // transform) and name (shown by the selection label). Type counts even
        // for catalog products: the builder branches on it. `spec` gives the
        // resolved hung state, which depends on height for `.auto`.
        let spec = StageEntityBuilder.spec(for: e)
        return "\(e.productID ?? "-")|\(e.type.rawValue)|\(e.mounting.rawValue)|\(spec.elevated)|\(e.scale)|\(e.color.rawValue)|\(e.quantity)"
    }
}
