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
            entity.position = element.position
            entity.orientation = simd_quatf(angle: element.rotation * .pi / 180, axis: [0, 1, 0])
        }
    }

    private func signature(of e: StageElement) -> String {
        "\(e.productID ?? e.type.rawValue)|\(e.name)|\(e.scale)|\(e.color.rawValue)|\(e.quantity)|\(e.position.y > StageEntityBuilder.hangHeight)"
    }
}
