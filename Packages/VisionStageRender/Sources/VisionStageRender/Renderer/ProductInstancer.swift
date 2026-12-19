import Foundation
import RealityKit
import simd
import VisionStageCore

/// Draws catalog products as GPU instances (card F-10, ``RenderOptions/instancing``).
///
/// Every scene node whose content is a product (``ModelSpec``) gets one instance slot in the bucket of
/// its spec: one entity per spec carrying the shared product mesh and a `MeshInstancesComponent`
/// (one instance buffer per mesh part). So 2,000 identical moving heads are one draw per mesh part
/// instead of 2,000 entities. The node's own entities stay: the `content` entity keeps its collision,
/// input target and hover component for picking, but has no `ModelComponent`.
///
/// The F-10 probe measured the effect on the Mac: a 10,000-object document drew in about 6 ms instead
/// of 56 ms at the benchmark camera, with a pixel-identical picture (docs/PERF.md).
@MainActor
final class ProductInstancer {
    @MainActor final class Bucket {
        let entity = Entity()
        let partCount: Int
        let meshBounds: BoundingBox
        var transforms: [simd_float4x4] = []
        var owners: [NodeID] = []
        var dirtySlots = Set<Int>()
        var rewriteAll = true
        var instances: [LowLevelInstanceData] = []
        init(partCount: Int, meshBounds: BoundingBox) { self.partCount = partCount; self.meshBounds = meshBounds }
    }

    /// Parent of the bucket entities (a child of the document root, so instances are in model space).
    let entity = Entity()
    private var buckets: [ModelSpec: Bucket] = [:]
    private var slots: [NodeID: (spec: ModelSpec, slot: Int)] = [:]
    private var dirtyBuckets = Set<ModelSpec>()
    /// Instance slots written by the last ``commit()``.
    private(set) var lastCommitWrites = 0

    init() { entity.name = RenderEntityName.instances }

    var instanceCount: Int { slots.count }
    var bucketCount: Int { buckets.count }
    func spec(of id: NodeID) -> ModelSpec? { slots[id]?.spec }

    func clear() {
        for b in buckets.values { b.entity.removeFromParent() }
        buckets.removeAll(); slots.removeAll(); dirtyBuckets.removeAll()
    }

    /// Places node `id` as an instance of `spec` at `matrix` (model space); nil removes it.
    func set(_ id: NodeID, spec: ModelSpec?, matrix: simd_float4x4, model: () -> ModelComponent?) {
        if let current = slots[id], current.spec == spec {
            guard let bucket = buckets[current.spec], bucket.transforms[current.slot] != matrix else { return }
            bucket.transforms[current.slot] = matrix
            bucket.dirtySlots.insert(current.slot)
            dirtyBuckets.insert(current.spec)
            return
        }
        remove(id)
        guard let spec else { return }
        let bucket: Bucket
        if let b = buckets[spec] { bucket = b } else {
            guard let m = model() else { return }
            let parts = max(1, m.mesh.contents.models.reduce(0) { $0 + $1.parts.count })
            bucket = Bucket(partCount: parts, meshBounds: m.mesh.bounds)
            bucket.entity.name = "instances_bucket"
            bucket.entity.components.set(m)
            buckets[spec] = bucket
            entity.addChild(bucket.entity)
        }
        slots[id] = (spec, bucket.transforms.count)
        bucket.dirtySlots.insert(bucket.transforms.count)
        bucket.transforms.append(matrix)
        bucket.owners.append(id)
        dirtyBuckets.insert(spec)
    }

    func remove(_ id: NodeID) {
        guard let (spec, slot) = slots.removeValue(forKey: id), let bucket = buckets[spec] else { return }
        let last = bucket.transforms.count - 1
        if slot != last {
            bucket.transforms[slot] = bucket.transforms[last]
            bucket.owners[slot] = bucket.owners[last]
            slots[bucket.owners[slot]] = (spec, slot)
            bucket.dirtySlots.insert(slot)
        }
        bucket.transforms.removeLast()
        bucket.owners.removeLast()
        bucket.dirtySlots.remove(last)
        dirtyBuckets.insert(spec)
    }

    /// Writes changed slots to the instance buffers and refreshes the culling bounds.
    func commit() {
        lastCommitWrites = 0
        for spec in dirtyBuckets {
            guard let bucket = buckets[spec] else { continue }
            let n = bucket.transforms.count
            if n == 0 {
                bucket.entity.removeFromParent()
                buckets[spec] = nil
                continue
            }
            if bucket.instances.isEmpty || bucket.instances[0].instanceCapacity < n {
                let capacity = max(16, 1 << (Int.bitWidth - (n - 1).leadingZeroBitCount))
                bucket.instances = (0..<bucket.partCount).compactMap { _ in try? LowLevelInstanceData(instanceCount: n, instanceCapacity: capacity) }
                bucket.rewriteAll = true
            }
            let full = bucket.rewriteAll || bucket.dirtySlots.count * 2 > n
            for data in bucket.instances {
                data.instanceCount = n
                if full {
                    data.replaceMutableTransforms { buf in for i in 0..<n { buf[i] = bucket.transforms[i] } }
                } else {
                    data.withMutableTransforms { buf in for i in bucket.dirtySlots where i < n { buf[i] = bucket.transforms[i] } }
                }
            }
            lastCommitWrites += full ? n : bucket.dirtySlots.count
            bucket.rewriteAll = false
            bucket.dirtySlots.removeAll()
            let bounds = Self.bounds(bucket.transforms, mesh: bucket.meshBounds)
            var component = MeshInstancesComponent()
            for (p, data) in bucket.instances.enumerated() { component[partIndex: p] = .init(data: data, bounds: bounds) }
            bucket.entity.components.set(component)
        }
        dirtyBuckets.removeAll()
    }

    /// The mesh's box carried by every instance (centre ± half extent rotated, a conservative box).
    static func bounds(_ transforms: [simd_float4x4], mesh b: BoundingBox) -> BoundingBox {
        let c = SIMD4<Float>(b.center, 1), h = b.extents / 2
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for m in transforms {
            let p = (m * c).xyz
            let r = simd_abs(m.columns.0.xyz) * h.x + simd_abs(m.columns.1.xyz) * h.y + simd_abs(m.columns.2.xyz) * h.z
            lo = simd_min(lo, p - r); hi = simd_max(hi, p + r)
        }
        return BoundingBox(min: lo, max: hi)
    }
}
