import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

/// A canonical, build-independent description of what the renderer shows for one scene node.
struct RenderedNode: Equatable, CustomStringConvertible {
    var parent: NodeID?
    var local: simd_float4x4
    var isEnabled: Bool
    var hasContent: Bool
    var contentBounds: BoundingBox
    var hitBoxes: [BoundingBox]
    var hitKind: HitShape.Kind?
    var collisionShapes: Int
    var materialCount: Int
    var selectionBounds: BoundingBox
    var beams: Int

    static func approx(_ a: simd_float4x4, _ b: simd_float4x4, _ tol: Float = 1e-4) -> Bool {
        (0..<4).allSatisfy { c in simd_reduce_max(simd_abs(a[c] - b[c])) <= tol * max(1, simd_reduce_max(simd_abs(b[c]))) }
    }

    static func approx(_ a: BoundingBox, _ b: BoundingBox, _ tol: Float = 1e-3) -> Bool {
        if a.isEmpty || b.isEmpty { return a.isEmpty == b.isEmpty }
        return simd_reduce_max(simd_abs(a.min - b.min)) <= tol && simd_reduce_max(simd_abs(a.max - b.max)) <= tol
    }

    func matches(_ o: RenderedNode) -> Bool {
        parent == o.parent && Self.approx(local, o.local) && isEnabled == o.isEnabled && hasContent == o.hasContent
            && Self.approx(contentBounds, o.contentBounds) && hitBoxes.count == o.hitBoxes.count
            && zip(hitBoxes, o.hitBoxes).allSatisfy { Self.approx($0, $1) } && hitKind == o.hitKind
            && collisionShapes == o.collisionShapes && materialCount == o.materialCount
            && Self.approx(selectionBounds, o.selectionBounds) && beams == o.beams
    }

    var description: String {
        "parent \(parent?.description ?? "-") enabled \(isEnabled) content \(hasContent) bounds \(contentBounds) hit \(hitBoxes.count) coll \(collisionShapes) mats \(materialCount) beams \(beams)\nlocal \(local)"
    }
}

@MainActor
extension DocumentRenderer {
    /// What is drawn, per scene node, independent of how it was built.
    func snapshot() -> [NodeID: RenderedNode] {
        var out: [NodeID: RenderedNode] = [:]
        for (id, r) in records {
            let content = r.content
            var materials = 0
            content?.visit { e in materials += e.components[ModelComponent.self]?.materials.count ?? 0 }
            out[id] = RenderedNode(
                parent: r.entity.parent.flatMap { nodeID(for: $0) },
                local: r.entity.transform.matrix,
                isEnabled: r.entity.isEnabled,
                hasContent: content != nil,
                contentBounds: content?.visualBounds(relativeTo: content) ?? BoundingBox(),
                hitBoxes: r.hit?.boxes ?? [],
                hitKind: r.hit?.kind,
                collisionShapes: content?.components[CollisionComponent.self]?.shapes.count ?? 0,
                materialCount: materials,
                selectionBounds: r.selectionBounds,
                beams: r.beams.count)
        }
        return out
    }

    /// Every beam instance transform read back from the instance buffers, sorted (bucket order and
    /// slot order are build-dependent).
    func instanceTransforms(of layer: Entity? = nil) -> [simd_float4x4] {
        var out: [simd_float4x4] = []
        for bucket in (layer ?? beamLayer.entity).children {
            guard let part = bucket.components[MeshInstancesComponent.self]?[partIndex: 0] else { continue }
            part.data.withTransforms { out.append(contentsOf: $0.prefix(part.data.instanceCount)) }
        }
        return out.sorted { a, b in
            let p = a.columns.3, q = b.columns.3
            return (p.x, p.y, p.z, a.columns.2.x) < (q.x, q.y, q.z, b.columns.2.x)
        }
    }

    /// Entities under the root that belong to scene nodes, counted by walking the RealityKit tree.
    func nodeEntitiesInTree() -> Int {
        var n = 0
        root.visit { if $0.components[StageNodeComponent.self] != nil { n += 1 } }
        return n
    }
}

extension Entity {
    @MainActor func visit(_ body: (Entity) -> Void) {
        body(self)
        for c in children { c.visit(body) }
    }
}

/// Compares an incrementally updated renderer with a fresh build of the same document.
@MainActor
func expectMatchesFreshBuild(_ renderer: DocumentRenderer, _ doc: StageDocument, _ context: String,
                             sourceLocation: SourceLocation = #_sourceLocation) {
    let fresh = DocumentRenderer(options: renderer.options)
    fresh.load(doc)
    let a = renderer.snapshot(), b = fresh.snapshot()
    #expect(Set(a.keys) == Set(b.keys), "\(context): node sets differ", sourceLocation: sourceLocation)
    // Plain curve nodes are drawn merged and have no entity (PERF-02).
    let batched = Set(renderer.curves.members.keys)
    #expect(batched == Set(fresh.curves.members.keys), "\(context): batched curve sets differ", sourceLocation: sourceLocation)
    #expect(Set(a.keys) == Set(doc.sceneNodeIDs()).subtracting(batched), "\(context): not every scene node has an entity", sourceLocation: sourceLocation)
    #expect(renderer.nodeEntitiesInTree() == a.count, "\(context): stale entities in the tree", sourceLocation: sourceLocation)
    var mismatches = 0
    for (id, x) in a {
        guard let y = b[id] else { continue }
        if !x.matches(y) {
            mismatches += 1
            if mismatches <= 3 {
                Issue.record("\(context): node \(doc.node(id)?.name ?? "?") differs\nincremental: \(x)\nfresh:       \(y)",
                             sourceLocation: sourceLocation)
            }
        }
    }
    #expect(mismatches == 0, "\(context): \(mismatches) nodes differ", sourceLocation: sourceLocation)
    #expect(renderer.beamCount == fresh.beamCount, "\(context): beam count", sourceLocation: sourceLocation)
    #expect(renderer.beamBucketCount == fresh.beamBucketCount, "\(context): beam buckets", sourceLocation: sourceLocation)
    // Beam geometry, not just counts: a stale apex or direction after an incremental update fails here (F-10).
    let x = renderer.beamLayer.lastBeams, y = fresh.beamLayer.lastBeams
    #expect(x.count == y.count, "\(context): beam lists differ in length", sourceLocation: sourceLocation)
    let stale = zip(x, y).filter { a, b in
        simd_distance(a.apex, b.apex) > 1e-3 || simd_distance(a.direction, b.direction) > 1e-3
            || abs(a.length - b.length) > 1e-4 || abs(a.radius - b.radius) > 1e-4 || a.color != b.color || a.opacity != b.opacity
    }
    #expect(stale.isEmpty, "\(context): \(stale.count) beams differ from a fresh build, e.g. \(stale.first.map { "\($0.0) vs \($0.1)" } ?? "")",
            sourceLocation: sourceLocation)
    // The GPU instance buffers hold exactly the beams' transforms.
    let drawn = renderer.instanceTransforms(), expected = fresh.instanceTransforms()
    #expect(drawn.count == expected.count, "\(context): instance count", sourceLocation: sourceLocation)
    #expect(zip(drawn, expected).allSatisfy { RenderedNode.approx($0, $1, 1e-3) }, "\(context): instance transforms differ",
            sourceLocation: sourceLocation)
    // Product instances (RenderOptions.instancing): same count, same transforms, one per visible product node.
    #expect(renderer.instancedNodeCount == fresh.instancedNodeCount, "\(context): product instance count", sourceLocation: sourceLocation)
    let products = renderer.instanceTransforms(of: renderer.instancer.entity), freshProducts = fresh.instanceTransforms(of: fresh.instancer.entity)
    #expect(products.count == freshProducts.count && zip(products, freshProducts).allSatisfy { RenderedNode.approx($0, $1, 1e-3) },
            "\(context): product instance transforms differ", sourceLocation: sourceLocation)
    if renderer.options.instancing {
        let visibleProducts = renderer.records.filter { $0.value.instanceSpec != nil && $0.value.entity.isEnabledInHierarchy }
        #expect(renderer.instancedNodeCount == visibleProducts.count, "\(context): hidden products must leave the buffers",
                sourceLocation: sourceLocation)
        for (id, r) in visibleProducts.prefix(50) {
            #expect(renderer.instancer.spec(of: id) == r.instanceSpec, sourceLocation: sourceLocation)
        }
    }
}

/// Model-space world transforms from the entity tree must equal the document's.
@MainActor
func expectTransformsMatchDocument(_ renderer: DocumentRenderer, _ doc: StageDocument,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
    let world = doc.worldTransforms()
    #expect(world.count == doc.sceneNodeIDs().count, sourceLocation: sourceLocation)
    for (id, t) in world {
        guard let m = renderer.modelTransform(of: id) else {
            Issue.record("no entity for \(doc.node(id)?.name ?? "?")", sourceLocation: sourceLocation); continue
        }
        #expect(RenderedNode.approx(m, simd_float4x4(t)), "\(doc.node(id)?.name ?? "?"): \(m) vs \(t.matrix)",
                sourceLocation: sourceLocation)
    }
}

/// SplitMix64, so random sequences are reproducible.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension StageDocument {
    func id(named name: String) -> NodeID {
        nodes.first { $0.name == name }!.id
    }
}
