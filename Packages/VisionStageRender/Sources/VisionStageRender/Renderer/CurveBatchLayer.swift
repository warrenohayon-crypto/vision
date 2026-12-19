import Foundation
import RealityKit
import simd
import VisionStageCore

/// Marks a merged curve chunk (PERF-02). Its collision box only makes it a tap target: which curve
/// was tapped is found with ``DocumentRenderer/pickCurve(near:tolerance:)``.
public struct CurveChunkComponent: Component {
    public init() {}
}

/// What merged curves share: one bucket per design layer, stroke colour and line weight.
struct CurveBucketKey: Hashable {
    var layer: LayerID?
    var color: RenderColor
    /// Millimetres on paper (DXF 370); 0 = thinnest.
    var weight: Double
}

/// The 2D curves of plain curve nodes (DXF lines, polylines, arcs …), merged into a few meshes
/// instead of one entity per node (PERF-02). A 150,000-line drawing used to make 450,000 entities.
///
/// Curves are grouped by ``CurveBucketKey`` into chunks of at most ``maxSegmentsPerChunk``
/// segments, and each chunk is one entity with one mesh (thin three-sided tubes, unlit). Editing a
/// node marks only its chunk dirty, and ``commit()`` rebuilds only dirty chunks (F-10: an edit costs
/// one chunk, never the drawing). Segments are kept in model space per node, so picking and
/// bounds need no entity.
@MainActor
final class CurveBatchLayer {
    static let maxSegmentsPerChunk = 4096
    /// Tube width for a line weight: 2 cm for hairlines (as before), thicker pens up to 4×.
    static func width(forWeight mm: Double) -> Float { 0.02 * Float(min(4, max(1, mm / 0.25))) }

    struct Member {
        var key: CurveBucketKey
        /// Model-space segments: two points each.
        var points: [SIMD3<Float>]
        var lo: SIMD3<Float>
        var hi: SIMD3<Float>
        var visible: Bool
        var chunk: Int
        var segmentCount: Int { points.count / 2 }
    }

    final class Chunk {
        let key: CurveBucketKey
        var members: [NodeID] = []
        var index: [NodeID: Int] = [:]
        var segmentCount = 0
        var entity: Entity?
        /// Bounds of its visible segments, after the last build.
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        init(key: CurveBucketKey) { self.key = key }
    }

    let entity: Entity
    private(set) var members: [NodeID: Member] = [:]
    private var chunks: [Int: Chunk] = [:]
    private var openChunk: [CurveBucketKey: Int] = [:]
    private var nextChunkID = 0
    private var dirty = Set<Int>()
    private var materials: [RenderColor: UnlitMaterial] = [:]
    /// Chunk meshes built so far, and in the last commit (with their segments).
    private(set) var chunkBuilds = 0
    private(set) var lastCommitChunkBuilds = 0
    private(set) var lastCommitSegments = 0

    init() {
        entity = Entity()
        entity.name = RenderEntityName.curves
        CurveChunkComponent.registerComponent()
    }

    var isEmpty: Bool { members.isEmpty }
    var count: Int { members.count }
    var chunkCount: Int { chunks.count }
    func contains(_ id: NodeID) -> Bool { members[id] != nil }

    // MARK: Editing

    /// Adds or updates a node's curves. Marks a chunk dirty only if something changed.
    func set(_ id: NodeID, key: CurveBucketKey, points: [SIMD3<Float>], visible: Bool) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        if var m = members[id] {
            if m.key == key, m.visible == visible, m.points == points { return }
            if m.key == key, let chunk = chunks[m.chunk],
               chunk.segmentCount - m.segmentCount + points.count / 2 <= Self.maxSegmentsPerChunk || chunk.members.count == 1 {
                chunk.segmentCount += points.count / 2 - m.segmentCount
                m.points = points; m.lo = lo; m.hi = hi; m.visible = visible
                members[id] = m
                dirty.insert(m.chunk)
                return
            }
            remove(id)
        }
        let chunkID = chunk(for: key, adding: points.count / 2)
        let chunk = chunks[chunkID]!
        chunk.index[id] = chunk.members.count
        chunk.members.append(id)
        chunk.segmentCount += points.count / 2
        members[id] = Member(key: key, points: points, lo: lo, hi: hi, visible: visible, chunk: chunkID)
        dirty.insert(chunkID)
    }

    func setVisible(_ id: NodeID, _ visible: Bool) {
        guard var m = members[id], m.visible != visible else { return }
        m.visible = visible
        members[id] = m
        dirty.insert(m.chunk)
    }

    func remove(_ id: NodeID) {
        guard let m = members.removeValue(forKey: id), let chunk = chunks[m.chunk], let i = chunk.index.removeValue(forKey: id) else { return }
        let last = chunk.members.removeLast()
        if last != id { chunk.members[i] = last; chunk.index[last] = i }
        chunk.segmentCount -= m.segmentCount
        dirty.insert(m.chunk)
    }

    func clear() {
        for c in chunks.values { c.entity?.removeFromParent() }
        members.removeAll(); chunks.removeAll(); openChunk.removeAll(); dirty.removeAll()
    }

    /// The chunk a node with `segments` segments goes into: the bucket's open chunk if it has room.
    private func chunk(for key: CurveBucketKey, adding segments: Int) -> Int {
        if let id = openChunk[key], let c = chunks[id], c.segmentCount + segments <= Self.maxSegmentsPerChunk || c.members.isEmpty {
            return id
        }
        nextChunkID += 1
        chunks[nextChunkID] = Chunk(key: key)
        openChunk[key] = nextChunkID
        return nextChunkID
    }

    // MARK: Building

    /// Rebuilds the meshes of dirty chunks.
    func commit() {
        lastCommitChunkBuilds = 0
        lastCommitSegments = 0
        guard !dirty.isEmpty else { return }
        for id in dirty.sorted() {
            guard let chunk = chunks[id] else { continue }
            if chunk.members.isEmpty {
                chunk.entity?.removeFromParent()
                chunks[id] = nil
                if openChunk[chunk.key] == id { openChunk[chunk.key] = nil }
                continue
            }
            build(chunk)
        }
        dirty.removeAll()
    }

    private func build(_ chunk: Chunk) {
        chunkBuilds += 1
        lastCommitChunkBuilds += 1
        var segments = 0
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for id in chunk.members {
            guard let m = members[id], m.visible, !m.points.isEmpty else { continue }
            segments += m.segmentCount
            lo = simd_min(lo, m.lo); hi = simd_max(hi, m.hi)
        }
        chunk.lo = lo; chunk.hi = hi
        lastCommitSegments += segments
        guard segments > 0, let mesh = makeMesh(chunk, segments: segments, lo: lo, hi: hi) else {
            chunk.entity?.removeFromParent()
            chunk.entity = nil
            return
        }
        let e = chunk.entity ?? Entity()
        if chunk.entity == nil {
            e.name = "curve_chunk"
            e.components.set(CurveChunkComponent())
            e.components.set(InputTargetComponent())
            entity.addChild(e)
            chunk.entity = e
        }
        e.components.set(ModelComponent(mesh: mesh, materials: [material(chunk.key.color)]))
        // A tap target only (see CurveChunkComponent): the box around the chunk, at least 5 cm thick.
        let r = Self.width(forWeight: chunk.key.weight) / 2
        let size = simd_max(hi - lo + 2 * r, SIMD3(repeating: 0.05))
        e.components.set(CollisionComponent(shapes: [ShapeResource.generateBox(size: size).offsetBy(translation: (lo + hi) / 2)],
                                            isStatic: true))
    }

    func material(_ color: RenderColor) -> UnlitMaterial {
        if let m = materials[color] { return m }
        var m = UnlitMaterial(color: color.materialColor)
        m.faceCulling = .none
        materials[color] = m
        return m
    }

    /// Three-sided tubes along every visible segment of the chunk.
    private func makeMesh(_ chunk: Chunk, segments: Int, lo: SIMD3<Float>, hi: SIMD3<Float>) -> MeshResource? {
        var parts: [[SIMD3<Float>]] = []
        parts.reserveCapacity(chunk.members.count)
        for id in chunk.members { if let m = members[id], m.visible { parts.append(m.points) } }
        return Self.tubeMesh(parts, segments: segments, weight: chunk.key.weight, lo: lo, hi: hi)
    }

    /// Three-sided tubes along segments (`parts`: point pairs), 6 vertices and 6 triangles each.
    static func tubeMesh(_ parts: [[SIMD3<Float>]], segments: Int, weight: Double, lo: SIMD3<Float>, hi: SIMD3<Float>) -> MeshResource? {
        guard segments > 0 else { return nil }
        let r = width(forWeight: weight) / 2
        let angles: [Float] = [.pi / 2, .pi / 2 + 2 * .pi / 3, .pi / 2 + 4 * .pi / 3]
        let cs = angles.map { SIMD2(cos($0) * r, sin($0) * r) }
        var positions = [SIMD3<Float>](repeating: .zero, count: segments * 6)
        var indices = [UInt32](repeating: 0, count: segments * 18)
        var v = 0, k = 0
        for points in parts {
            var i = 0
            while i + 1 < points.count, v + 6 <= positions.count {
                let a = points[i], b = points[i + 1]
                i += 2
                var d = b - a
                let len = simd_length(d)
                d = len > 1e-9 ? d / len : SIMD3(1, 0, 0)
                let helper: SIMD3<Float> = abs(d.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]
                let u = simd_normalize(simd_cross(d, helper)), w = simd_cross(d, u)
                for j in 0..<3 {
                    let o = cs[j].x * u + cs[j].y * w
                    positions[v + j] = a + o
                    positions[v + 3 + j] = b + o
                }
                let base = UInt32(v)
                for j in 0..<3 {
                    let j2 = UInt32((j + 1) % 3), jj = UInt32(j)
                    indices[k] = base + jj; indices[k + 1] = base + 3 + jj; indices[k + 2] = base + 3 + j2
                    indices[k + 3] = base + jj; indices[k + 4] = base + 3 + j2; indices[k + 5] = base + j2
                    k += 6
                }
                v += 6
            }
        }
        let bounds = BoundingBox(min: lo - r, max: hi + r)
        if let mesh = try? lowLevelMesh(positions: positions, indices: indices, bounds: bounds) { return mesh }
        var d = MeshDescriptor(name: "curves")
        d.positions = MeshBuffer(positions)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }

    /// Writes the buffers straight into a `LowLevelMesh` (no per-vertex conversion by RealityKit).
    private static func lowLevelMesh(positions: [SIMD3<Float>], indices: [UInt32], bounds: BoundingBox) throws -> MeshResource {
        var desc = LowLevelMesh.Descriptor()
        desc.vertexAttributes = [LowLevelMesh.Attribute(semantic: .position, format: .float3, offset: 0)]
        desc.vertexLayouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: MemoryLayout<SIMD3<Float>>.stride)]
        desc.vertexCapacity = positions.count
        desc.indexCapacity = indices.count
        desc.indexType = .uint32
        let mesh = try LowLevelMesh(descriptor: desc)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            positions.withUnsafeBytes { src in raw.copyMemory(from: src) }
        }
        mesh.withUnsafeMutableIndices { raw in
            indices.withUnsafeBytes { src in raw.copyMemory(from: src) }
        }
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: indices.count, topology: .triangle, bounds: bounds)])
        return try MeshResource(from: mesh)
    }

    // MARK: Queries

    /// A node's model-space bounds (visible or not), padded by its tube radius.
    func bounds(of id: NodeID) -> BoundingBox? {
        guard let m = members[id], m.lo.x <= m.hi.x else { return nil }
        let r = Self.width(forWeight: m.key.weight) / 2
        return BoundingBox(min: m.lo - r, max: m.hi + r)
    }

    /// Model-space bounds of every visible curve.
    var visibleBounds: BoundingBox? {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for m in members.values where m.visible && m.lo.x <= m.hi.x { lo = simd_min(lo, m.lo); hi = simd_max(hi, m.hi) }
        return lo.x <= hi.x ? BoundingBox(min: lo, max: hi) : nil
    }

    /// Segments in the chunk meshes (visible curves only).
    var drawnSegmentCount: Int {
        var n = 0
        for c in chunks.values where c.entity != nil { for id in c.members { if let m = members[id], m.visible { n += m.segmentCount } } }
        return n
    }

    func isChunk(_ e: Entity) -> Bool { e.components[CurveChunkComponent.self] != nil }

    /// The visible curve nearest the ray `origin + t · direction` (model space): the one whose
    /// segment passes closest relative to the tolerance there (`tolerance + angularTolerance · t`).
    /// Returns its node and `t` (in units of `direction`'s length, normalized here to metres).
    func pick(origin: SIMD3<Float>, direction: SIMD3<Float>, tolerance: Float, angularTolerance: Float) -> (NodeID, Float)? {
        let len = simd_length(direction)
        guard len > 0 else { return nil }
        let dir = direction / len
        var best: (id: NodeID, score: Float, t: Float)?
        func slack(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> Float {
            let reach = simd_distance(origin, (lo + hi) / 2) + simd_length(hi - lo) / 2
            return tolerance + angularTolerance * reach
        }
        for chunk in chunks.values where chunk.lo.x <= chunk.hi.x {
            let s = slack(chunk.lo, chunk.hi)
            guard Self.ray(origin, dir, hits: chunk.lo - s, chunk.hi + s) else { continue }
            for id in chunk.members {
                guard let m = members[id], m.visible else { continue }
                let ms = slack(m.lo, m.hi)
                guard Self.ray(origin, dir, hits: m.lo - ms, m.hi + ms) else { continue }
                var i = 0
                while i + 1 < m.points.count {
                    let (d, t) = Self.distance(rayOrigin: origin, direction: dir, m.points[i], m.points[i + 1])
                    i += 2
                    guard t >= 0 else { continue }
                    let tol = tolerance + angularTolerance * t
                    guard d <= tol else { continue }
                    let score = d / max(tol, 1e-9)
                    if best == nil || score < best!.score || (score == best!.score && t < best!.t) { best = (id, score, t) }
                }
            }
        }
        return best.map { ($0.id, $0.t) }
    }

    /// The visible curve nearest `p` (model space) within `tolerance`.
    func pick(near p: SIMD3<Float>, tolerance: Float) -> NodeID? {
        var best: (NodeID, Float)?
        for chunk in chunks.values where chunk.lo.x <= chunk.hi.x {
            guard Self.contains(chunk.lo - tolerance, chunk.hi + tolerance, p) else { continue }
            for id in chunk.members {
                guard let m = members[id], m.visible, Self.contains(m.lo - tolerance, m.hi + tolerance, p) else { continue }
                var i = 0
                while i + 1 < m.points.count {
                    let d = Self.distance(p, m.points[i], m.points[i + 1])
                    i += 2
                    if d <= tolerance, d < (best?.1 ?? .infinity) { best = (id, d) }
                }
            }
        }
        return best?.0
    }

    static func contains(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, _ p: SIMD3<Float>) -> Bool {
        all(p .>= lo) && all(p .<= hi)
    }

    /// Slab test: does the ray (unit direction) meet the box?
    static func ray(_ o: SIMD3<Float>, _ d: SIMD3<Float>, hits lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> Bool {
        var t0: Float = 0, t1 = Float.infinity
        for axis in 0..<3 {
            if abs(d[axis]) < 1e-12 {
                if o[axis] < lo[axis] || o[axis] > hi[axis] { return false }
                continue
            }
            var a = (lo[axis] - o[axis]) / d[axis], b = (hi[axis] - o[axis]) / d[axis]
            if a > b { swap(&a, &b) }
            t0 = max(t0, a); t1 = min(t1, b)
            if t0 > t1 { return false }
        }
        return true
    }

    static func distance(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let ab = b - a
        let l2 = simd_length_squared(ab)
        let s = l2 > 0 ? min(max(simd_dot(p - a, ab) / l2, 0), 1) : 0
        return simd_distance(p, a + s * ab)
    }

    /// Closest approach between a ray (unit direction) and a segment: the distance and the ray's `t`.
    static func distance(rayOrigin o: SIMD3<Float>, direction d: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (Float, Float) {
        let u = b - a, w0 = o - a
        let bb = simd_dot(d, u), cc = simd_dot(u, u), dd = simd_dot(d, w0), ee = simd_dot(u, w0)
        let denom = cc - bb * bb   // |d| = 1
        var s: Float
        if cc < 1e-12 { s = 0 } else if abs(denom) < 1e-9 { s = 0 } else { s = (ee - bb * dd) / denom }
        s = min(max(s, 0), 1)
        let q = a + s * u
        let t = simd_dot(q - o, d)
        let closest = o + max(t, 0) * d
        return (simd_distance(closest, q), t)
    }
}
