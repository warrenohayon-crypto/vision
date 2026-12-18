//
//  StageEntityBuilder.swift
//  VisionStage
//

import RealityKit
import UIKit

// MARK: - Entity builder

enum StageEntityBuilder {
    /// Elements placed above this height are treated as flown / hung.
    static let hangHeight: Float = 2.5

    static func spec(for element: StageElement) -> ModelSpec {
        let accent = element.color.uiColor
        var spec: ModelSpec
        if let p = element.product {
            spec = ModelSpec(shape: p.shape, width: p.width, height: p.height, depth: p.depth, accent: accent)
        } else {
            spec = ProductModelFactory.defaultSpec(for: element.type, accent: accent)
        }
        spec.quantity = element.quantity
        spec.elevated = element.position.y > hangHeight
        return spec
    }

    static func makeEntity(for element: StageElement) -> Entity {
        let spec = spec(for: element)
        let container = Entity()
        container.name = "stage_\(element.id.uuidString)"

        let model = ProductModelFactory.makeModel(spec)
        model.scale = SIMD3(repeating: element.scale)
        // Hang light fixtures upside-down under the rig.
        if spec.elevated && element.type == .lighting && spec.shape != .followspot {
            model.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
        }
        container.addChild(model)

        // Collision box around the visible geometry (beams excluded would be
        // nicer, but bounds keep the hit target generous and cheap).
        let bounds = model.visualBounds(relativeTo: container)
        let hasBeam = element.type == .lighting || element.type == .sfx
        let size = hasBeam
            ? SIMD3(spec.width, spec.height, spec.depth) * element.scale
            : bounds.extents
        let hitSize = simd_clamp(size, SIMD3(repeating: 0.15), SIMD3(30, 12, 30))
        container.components.set(CollisionComponent(shapes: [
            .generateBox(size: hitSize).offsetBy(translation: hitCenter(bounds, element: element, spec: spec))
        ]))
        container.components.set(InputTargetComponent())
        container.components.set(HoverEffectComponent())

        // Label above the element
        let label = ModelEntity(
            mesh: .generateText(element.name, extrusionDepth: 0.001,
                                font: .systemFont(ofSize: 0.07), alignment: .center),
            materials: [UnlitMaterial(color: .white)]
        )
        let lb = label.visualBounds(relativeTo: nil)
        let topY = spec.elevated && element.type == .lighting ? 0.15 : min(bounds.max.y, spec.height * element.scale + 0.3) + 0.12
        label.position = [-lb.center.x, topY, 0]
        container.addChild(label)
        return container
    }

    /// Keep the hit box on the physical object, not on long light beams.
    private static func hitCenter(_ bounds: BoundingBox, element: StageElement, spec: ModelSpec) -> SIMD3<Float> {
        if element.type == .lighting || element.type == .sfx {
            let h = spec.height * element.scale
            return spec.elevated ? [0, -h / 2, 0] : [0, h / 2, 0]
        }
        return bounds.center
    }
}
