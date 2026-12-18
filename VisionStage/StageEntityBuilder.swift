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
        spec.elevated = isHung(element, shape: spec.shape)
        return spec
    }

    /// Light fixtures that are rigged upside-down when flown. Followspots,
    /// hazers and anything shaped like a console or a box stay upright.
    static let hangableShapes: Set<ProductShape> = [
        .movingHead, .movingHeadWash, .movingBar, .parCan, .ledPar, .ledBatten,
        .strobe, .blinder, .profileSpot, .fresnel, .laser, .tube, .panel,
    ]

    /// Whether the element hangs under the rig (vs stands on a floor, deck or riser).
    static func isHung(_ element: StageElement, shape: ProductShape) -> Bool {
        switch element.mounting {
        case .hung:     return true
        case .standing: return false
        case .auto:
            guard element.position.y > hangHeight else { return false }
            // Up high, light fixtures hang only if their shape can be hung;
            // other things (line arrays, hoists, trusses) keep today's rule.
            return element.type != .lighting || hangableShapes.contains(shape)
        }
    }

    /// Whether the model is turned upside-down: anything set to `.hung`
    /// (a ceiling-mounted projector, say), and light fixtures hung by `.auto`.
    /// Line arrays have their own hung layout and are never flipped.
    static func isFlipped(_ element: StageElement, spec: ModelSpec) -> Bool {
        spec.elevated && spec.shape != .lineArrayBox
            && (element.mounting == .hung || element.type == .lighting)
    }

    /// A built element: its container entity, plus the hit boxes its
    /// collision was made from, so the collision can be regrown when the
    /// display scale changes without rebuilding the model.
    struct Built {
        let entity: Entity
        let hit: HitShape
    }

    /// The boxes an element's collision is made from, and how they are
    /// padded so they stay tappable at every display scale.
    struct HitShape {
        /// Hit boxes in the container's space, before padding.
        let boxes: [BoundingBox]
        /// Smallest hit box side, in model metres.
        let minSize: Float
        /// Whether the boxes also grow to `StagePresentation.minRealHitSize`
        /// in the real world. False for structural parts: at 1:50 that is
        /// 1.5 model metres, which would swallow the fixtures under a roof
        /// beam or standing on a deck. Big structures are easy to hit anyway.
        let keepsRealMinimum: Bool

        /// Smallest hit box side, in model metres, at display `scale`.
        func minSize(at scale: Float) -> Float {
            keepsRealMinimum ? StagePresentation.minHitSize(builderMinimum: minSize, scale: scale) : minSize
        }

        /// The collision for display `scale`.
        func collision(at scale: Float) -> CollisionComponent {
            StageEntityBuilder.collision(boxes, minSize: minSize(at: scale))
        }
    }

    static func makeEntity(for element: StageElement) -> Entity {
        build(element).entity
    }

    static func build(_ element: StageElement) -> Built {
        let spec = spec(for: element)
        let container = Entity()
        container.name = "stage_\(element.id.uuidString)"

        let model = ProductModelFactory.makeModel(spec)
        model.scale = SIMD3(repeating: element.scale)
        // Hang light fixtures upside-down under the rig.
        if isFlipped(element, spec: spec) {
            model.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
        }
        container.addChild(model)

        // Collision. Structures you can stand under or inside (roofs, tents,
        // big decks) get one box per part so taps on fixtures inside reach
        // the fixture; everything else gets one box around the visible geometry.
        let bounds = model.visualBounds(relativeTo: container)
        let hasBeam = element.type == .lighting || element.type == .sfx
        let parts = !hasBeam && isStructural(spec, scale: element.scale)
            ? partBounds(of: model, in: container, scale: element.scale) : []
        let hit: HitShape
        if !parts.isEmpty {
            hit = HitShape(boxes: parts, minSize: minPartThickness * element.scale, keepsRealMinimum: false)
        } else {
            let size = hasBeam
                ? SIMD3(spec.width, spec.height, spec.depth) * element.scale
                : bounds.extents
            let capped = simd_min(size, SIMD3(30, 12, 30))
            let center = hitCenter(bounds, element: element, spec: spec)
            hit = HitShape(boxes: [BoundingBox(min: center - capped / 2, max: center + capped / 2)],
                           minSize: minHitSize, keepsRealMinimum: true)
        }
        container.components.set(hit.collision(at: 1))
        container.components.set(InputTargetComponent())
        container.components.set(HoverEffectComponent())

        return Built(entity: container, hit: hit)
    }

    /// One collision box per hit box, each grown to at least `minSize` per
    /// side around its own centre.
    static func collision(_ boxes: [BoundingBox], minSize: Float) -> CollisionComponent {
        let floor = SIMD3<Float>(repeating: minSize)
        return CollisionComponent(shapes: boxes.map { box in
            .generateBox(size: simd_max(box.extents, floor)).offsetBy(translation: box.center)
        })
    }

    /// The box the selection highlight is drawn around, in the container's
    /// space: the physical object, without light beams or projector cones.
    /// Call it on a freshly built container, before anything else is attached.
    static func selectionBounds(for element: StageElement, container: Entity) -> BoundingBox {
        let spec = spec(for: element)
        let bounds = container.visualBounds(relativeTo: container)
        guard element.type == .lighting || element.type == .sfx else { return bounds }
        let size = SIMD3(spec.width, spec.height, spec.depth) * element.scale
        let center = hitCenter(bounds, element: element, spec: spec)
        return BoundingBox(min: center - size / 2, max: center + size / 2)
    }

    // MARK: Structural hit boxes

    /// Shapes larger than this in two axes are treated as structures.
    static let structuralSpan: Float = 4
    /// A part (leg, tower, beam) is at most this thick in two of its axes.
    private static let maxPartThickness: Float = 1.0
    /// Thin parts (tent poles) are padded to at least this size so they stay tappable.
    private static let minPartThickness: Float = 0.15
    /// Smallest side of a whole-element hit box at 1:1, in metres.
    private static let minHitSize: Float = 0.15
    /// Gap allowed between child bounds that still count as touching.
    private static let touchTolerance: Float = 0.05

    /// Roof systems, mobile stages, tents, and anything over `structuralSpan`
    /// in two axes enclose other elements, so a single box would swallow taps.
    /// Uses the product's own size, not the visual bounds, so light beams and
    /// projector cones don't count.
    static func isStructural(_ spec: ModelSpec, scale: Float) -> Bool {
        switch spec.shape {
        case .roofSystem, .mobileStage, .tent:
            return true
        default:
            let e = SIMD3(spec.width, spec.height, spec.depth) * scale
            return [e.x, e.y, e.z].filter { $0 > structuralSpan }.count >= 2
        }
    }

    /// One bounding box per structural part, built from the model's child
    /// entities: touching children (a tower's chords and lacing, a leg and its
    /// base plate) merge as long as the result stays a leg- or beam-like part,
    /// so the space between legs and under the top grid stays empty.
    /// Covers and base plates (`ProductModelFactory.noHitName`) are left out.
    /// Thresholds are in model units, so they grow with `scale`.
    static func partBounds(of model: Entity, in container: Entity, scale: Float = 1) -> [BoundingBox] {
        var parts: [BoundingBox] = []
        for child in model.children where child.name != ProductModelFactory.noHitName {
            var current = child.visualBounds(relativeTo: container)
            guard !current.isEmpty else { continue }
            var i = 0
            while i < parts.count {
                if canMerge(parts[i], current, scale: scale) {
                    current = current.union(parts[i])
                    parts.remove(at: i)
                    i = 0   // the grown part may now touch earlier ones
                } else {
                    i += 1
                }
            }
            parts.append(current)
        }
        return parts
    }

    private static func canMerge(_ a: BoundingBox, _ b: BoundingBox, scale: Float) -> Bool {
        let t = SIMD3<Float>(repeating: touchTolerance * scale)
        // Details lying on a part (deck seams, LED nosing) are absorbed.
        if contains(a, b, tolerance: t) || contains(b, a, tolerance: t) { return true }
        let touching = all(a.min - t .<= b.max) && all(b.min - t .<= a.max)
        guard touching else { return false }
        let e = a.union(b).extents
        return [e.x, e.y, e.z].filter { $0 > maxPartThickness * scale }.count <= 1
    }

    private static func contains(_ outer: BoundingBox, _ inner: BoundingBox, tolerance t: SIMD3<Float>) -> Bool {
        all(outer.min - t .<= inner.min) && all(inner.max .<= outer.max + t)
    }

    /// Keep the hit box on the physical object, not on long light beams.
    private static func hitCenter(_ bounds: BoundingBox, element: StageElement, spec: ModelSpec) -> SIMD3<Float> {
        if element.type == .lighting || element.type == .sfx {
            let h = spec.height * element.scale
            return isFlipped(element, spec: spec) ? [0, -h / 2, 0] : [0, h / 2, 0]
        }
        return bounds.center
    }
}
