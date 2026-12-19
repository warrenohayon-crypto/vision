import Foundation
import RealityKit
import simd
import VisionStageCore

/// The R-06 first version of light beams, instanced (card F-10).
///
/// **Layout.** One unit cone mesh (apex at the origin, opening along +Z, radius 1 at length 1) is
/// shared by every beam. Beams are grouped into colour buckets (`UnlitMaterial` ignores vertex colour,
/// R-06 §4); each bucket is one child entity with a `MeshInstancesComponent` whose instances are the
/// beams' transforms (translate to the apex, turn +Z onto the direction, scale by radius and length).
/// So a bucket is one draw call, and moving a fixture rewrites only its beams' instance slots instead
/// of regenerating a merged mesh of every beam (what F-07 did on every change, including each drag
/// sample). The layer lives under the document root, so beams are in model space.
///
/// Drawn additively once ``prepareAdditive()`` has run, alpha-blended before. Deliberately simple: no
/// falloff texture, gobos or haze (R-06 §6). Live DMX (L2-01) changes beams through the same slots:
/// pan/tilt and zoom rewrite a beam's instance matrix, dimmer and colour move it to another bucket.
@MainActor
final class BeamLayer {
    struct BucketKey: Hashable {
        var r: Int, g: Int, b: Int, o: Int
        init(_ c: RenderColor, opacity: Float) {
            func q(_ v: Float, _ steps: Float) -> Int { Int((min(max(v, 0), 1) * steps).rounded()) }
            r = q(c.red, 8); g = q(c.green, 8); b = q(c.blue, 8); o = q(opacity, Self.opacitySteps)
        }
        /// Opacity steps: fine enough for a live dimmer fade on beams whose full opacity is 0.1–0.25
        /// (L2-01; F-10 used 20, which left a dimmer only 2–5 levels).
        static let opacitySteps: Float = 200
        var color: RenderColor { RenderColor(red: Float(r) / 8, green: Float(g) / 8, blue: Float(b) / 8) }
        var opacity: Float { Float(o) / Self.opacitySteps }
    }

    /// One beam of one node: the node and the beam's index in its hint list.
    struct BeamRef: Hashable { var node: NodeID; var index: Int }

    /// One colour bucket: an entity whose instances are the bucket's beams, in slot order.
    @MainActor final class Bucket {
        let entity = Entity()
        var transforms: [simd_float4x4] = []
        var owners: [BeamRef] = []
        var dirtySlots = Set<Int>()
        var rewriteAll = true
        var instances: LowLevelInstanceData?
    }

    let entity = Entity()
    private var additiveProgram: UnlitMaterial.Program?
    private var materials: [BucketKey: UnlitMaterial] = [:]
    private var unitCone: MeshResource?
    /// Model-space hints per node (all of them, including degenerate ones that are not drawn).
    private var hints: [NodeID: [BeamHint]] = [:]
    private var buckets: [BucketKey: Bucket] = [:]
    private var slots: [BeamRef: (key: BucketKey, slot: Int)] = [:]
    private var dirtyBuckets = Set<BucketKey>()
    private(set) var beamCount = 0
    /// Instance slots written by the last ``commit()`` (for tests and statistics).
    private(set) var lastCommitWrites = 0

    private static let sortGroup = ModelSortGroup(depthPass: nil)

    init() {
        entity.name = RenderEntityName.beams
    }

    /// Multiplies every beam's strength (P3-02 "dark venue" turns beams up). 1 = as designed.
    var intensity: Float = 1 {
        didSet {
            guard intensity != oldValue else { return }
            materials.removeAll()
            for (key, bucket) in buckets { bucket.entity.components.set(model(key)) }
        }
    }

    var isAdditive: Bool { additiveProgram != nil }
    /// Number of colour buckets (one entity and one draw call each).
    var bucketCount: Int { buckets.count }
    /// Nodes that currently have beams.
    var nodesWithBeams: Dictionary<NodeID, [BeamHint]>.Keys { hints.keys }
    /// The beams drawn, in model space, ordered by node ID (for tests and debugging).
    var lastBeams: [BeamHint] { hints.keys.sorted().flatMap { hints[$0]! } }

    func beams(of id: NodeID) -> [BeamHint] { hints[id] ?? [] }

    func prepareAdditive() async {
        guard additiveProgram == nil else { return }
        var d = UnlitMaterial.Program.Descriptor()
        d.blendMode = .add
        additiveProgram = await UnlitMaterial.Program(descriptor: d)
        materials.removeAll()
        for (key, bucket) in buckets { bucket.entity.components.set(model(key)) }
    }

    private func material(_ key: BucketKey) -> UnlitMaterial {
        if let m = materials[key] { return m }
        var m: UnlitMaterial
        if let additiveProgram {
            m = UnlitMaterial(program: additiveProgram)
            // Additive: the colour is the light added, so scale it by the beam's strength.
            let c = key.color, k = key.opacity * intensity
            m.color = .init(tint: RenderColor(red: c.red * k, green: c.green * k, blue: c.blue * k).materialColor)
        } else {
            m = UnlitMaterial(color: key.color.materialColor)
            m.blending = .transparent(opacity: .init(floatLiteral: min(1, key.opacity * intensity)))
        }
        m.faceCulling = .none
        // Light volumes add up and never hide each other: no depth writes, so the picture does not
        // depend on instance order (which changes as slots are swap-removed). They still read depth,
        // so solid geometry hides them.
        m.writesDepth = false
        materials[key] = m
        return m
    }

    private func model(_ key: BucketKey) -> ModelComponent {
        if unitCone == nil {
            unitCone = try? MeshResource.generate(from: [MeshData.beamCone(length: 1, radius: 1).descriptor(name: "beam", materialIndex: 0)])
        }
        return ModelComponent(mesh: unitCone!, materials: [material(key)])
    }

    /// Removes every beam.
    func clear() {
        for b in buckets.values { b.entity.removeFromParent() }
        buckets.removeAll(); slots.removeAll(); hints.removeAll(); dirtyBuckets.removeAll()
        beamCount = 0
    }

    /// Replaces the beams of `id` (model space); an empty list removes them. Call ``commit()`` after.
    func set(_ id: NodeID, beams: [BeamHint]) {
        let old = hints[id] ?? []
        if old == beams { return }
        for i in old.indices { removeSlot(BeamRef(node: id, index: i)) }
        beamCount += beams.count - old.count
        hints[id] = beams.isEmpty ? nil : beams
        for (i, h) in beams.enumerated() {
            guard h.length > 0.01, simd_length(h.direction) > 0.5 else { continue }
            let key = BucketKey(h.color, opacity: h.opacity)
            let bucket: Bucket
            if let b = buckets[key] { bucket = b } else {
                bucket = Bucket()
                bucket.entity.name = "beams_bucket"
                bucket.entity.components.set(model(key))
                // Draw in a stable order among transparent geometry (R-06 §6.1).
                bucket.entity.components.set(ModelSortGroupComponent(group: Self.sortGroup, order: 0))
                buckets[key] = bucket
                entity.addChild(bucket.entity)
            }
            let ref = BeamRef(node: id, index: i)
            slots[ref] = (key, bucket.transforms.count)
            bucket.dirtySlots.insert(bucket.transforms.count)
            bucket.transforms.append(Self.instanceMatrix(h))
            bucket.owners.append(ref)
            dirtyBuckets.insert(key)
        }
    }

    /// Swap-removes a beam from its bucket (the last beam moves into its slot).
    private func removeSlot(_ ref: BeamRef) {
        guard let (key, slot) = slots.removeValue(forKey: ref), let bucket = buckets[key] else { return }
        let last = bucket.transforms.count - 1
        if slot != last {
            bucket.transforms[slot] = bucket.transforms[last]
            bucket.owners[slot] = bucket.owners[last]
            slots[bucket.owners[slot]] = (key, slot)
            bucket.dirtySlots.insert(slot)
        }
        bucket.transforms.removeLast()
        bucket.owners.removeLast()
        bucket.dirtySlots.remove(last)
        dirtyBuckets.insert(key)
    }

    /// Writes changed instance slots to the GPU-side instance buffers.
    func commit() {
        lastCommitWrites = 0
        for key in dirtyBuckets {
            guard let bucket = buckets[key] else { continue }
            let n = bucket.transforms.count
            if n == 0 {
                bucket.entity.removeFromParent()
                buckets[key] = nil
                continue
            }
            if bucket.instances == nil || bucket.instances!.instanceCapacity < n {
                let capacity = max(16, 1 << (Int.bitWidth - (n - 1).leadingZeroBitCount))
                bucket.instances = try? LowLevelInstanceData(instanceCount: n, instanceCapacity: capacity)
                bucket.rewriteAll = true
            }
            guard let data = bucket.instances else { continue }
            data.instanceCount = n
            if bucket.rewriteAll || bucket.dirtySlots.count * 2 > n {
                data.replaceMutableTransforms { buffer in
                    for i in 0..<n { buffer[i] = bucket.transforms[i] }
                }
                lastCommitWrites += n
            } else {
                data.withMutableTransforms { buffer in
                    for i in bucket.dirtySlots where i < n { buffer[i] = bucket.transforms[i] }
                }
                lastCommitWrites += bucket.dirtySlots.count
            }
            bucket.rewriteAll = false
            bucket.dirtySlots.removeAll()
            var component = MeshInstancesComponent()
            component[partIndex: 0] = .init(data: data, bounds: Self.bounds(bucket.transforms))
            bucket.entity.components.set(component)
        }
        dirtyBuckets.removeAll()
    }

    /// Unit cone → this beam: translate to the apex, turn +Z onto the direction, scale (r, r, length).
    static func instanceMatrix(_ h: BeamHint) -> simd_float4x4 {
        let d = simd_normalize(h.direction)
        let q = simd_dot(d, [0, 0, 1]) < -0.9999 ? simd_quatf(angle: .pi, axis: [1, 0, 0]) : simd_quatf(from: [0, 0, 1], to: d)
        return simd_float4x4.translation(h.apex) * simd_float4x4(q) * simd_float4x4(diagonal: SIMD4(h.radius, h.radius, h.length, 1))
    }

    /// A box around every instance (apex ± the cone's length and radius), for culling.
    static func bounds(_ transforms: [simd_float4x4]) -> BoundingBox {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for m in transforms {
            let p = m.columns.3.xyz
            let reach = simd_length(m.columns.2.xyz) + simd_length(m.columns.0.xyz)
            lo = simd_min(lo, p - reach); hi = simd_max(hi, p + reach)
        }
        return BoundingBox(min: lo, max: hi)
    }
}
