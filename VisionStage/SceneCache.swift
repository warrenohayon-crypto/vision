//
//  SceneCache.swift
//  VisionStage
//

import Foundation
import RealityKit

// MARK: - Scene cache

/// Keeps one entity per stage element and only rebuilds an element's model
/// when something that changes its geometry changes (moving it just updates
/// the transform), so big rigs stay smooth while you edit them.
@MainActor
final class SceneCache {
    let root = Entity()
    private var entries: [UUID: (signature: String, entity: Entity)] = [:]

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

    func sync(with elements: [StageElement]) {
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
                root.addChild(entity)
                entries[element.id] = (sig, entity)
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
        "\(e.productID ?? e.type.rawValue)|\(e.name)|\(e.scale)|\(e.color.rawValue)|\(e.quantity)|\(e.position.y > StageEntityBuilder.hangHeight)"
    }
}
