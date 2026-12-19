import Foundation
import RealityKit
import simd
import VisionStageCore

/// A product model turned into one shared `MeshResource` (one part per material).
struct CachedProduct {
    var mesh: MeshResource?
    var materials: [MaterialKey]
    var hit: HitShape
    var selectionBounds: BoundingBox
    var beams: [BeamHint]
}

/// Caches owned by one renderer: materials, product meshes and document meshes. Every entity that uses
/// the same document mesh, or the same product spec, shares one `MeshResource`.
@MainActor
final class RenderResources {
    private var materials: [MaterialKey: any RealityKit.Material] = [:]
    private var products: [ModelSpec: CachedProduct] = [:]
    private var documentMeshes: [MeshID: (version: Int, resource: MeshResource?)] = [:]
    private var lineMeshes: [CurveKey: MeshResource] = [:]
    private var textMeshes: [TextKey: MeshResource] = [:]
    private(set) var productBuildCount = 0
    private(set) var documentMeshBuildCount = 0

    struct CurveKey: Hashable { var curves: [Curve2DKey]; var leader: [SIMD3<Float>] }
    struct Curve2DKey: Hashable { var points: [SIMD2<Float>] }
    struct TextKey: Hashable { var text: String; var height: Float }

    func material(_ key: MaterialKey) -> any RealityKit.Material {
        if let m = materials[key] { return m }
        let m: any RealityKit.Material
        switch key {
        case .pbr(let c, let roughness, let metallic):
            var p = PhysicallyBasedMaterial()
            p.baseColor = .init(tint: c.materialColor)
            p.roughness = .init(floatLiteral: roughness)
            p.metallic = .init(floatLiteral: metallic)
            m = p
        case .translucent(let c, let roughness, let opacity):
            var p = PhysicallyBasedMaterial()
            p.baseColor = .init(tint: c.materialColor)
            p.roughness = .init(floatLiteral: roughness)
            p.blending = .transparent(opacity: .init(floatLiteral: opacity))
            p.faceCulling = .none
            m = p
        case .glow(let c):
            m = UnlitMaterial(color: c.materialColor)
        case .effect(let c, let opacity):
            var u = UnlitMaterial(color: c.materialColor)
            u.blending = .transparent(opacity: .init(floatLiteral: opacity))
            u.faceCulling = .none
            m = u
        case .document(let look):
            var p = PhysicallyBasedMaterial()
            p.baseColor = .init(tint: look.baseColor.opaque.materialColor)
            p.roughness = .init(floatLiteral: look.roughness)
            p.metallic = .init(floatLiteral: look.metallic)
            if let e = look.emissive {
                p.emissiveColor = .init(color: e.materialColor)
                p.emissiveIntensity = 1
            }
            if look.baseColor.alpha < 1 { p.blending = .transparent(opacity: .init(floatLiteral: look.baseColor.alpha)) }
            m = p
        }
        materials[key] = m
        return m
    }

    // MARK: Products

    func product(_ spec: ModelSpec) -> CachedProduct {
        if let p = products[spec] { return p }
        productBuildCount += 1
        let model = ProductModels.make(spec)
        var descriptors: [MeshDescriptor] = []
        var keys: [MaterialKey] = []
        for (material, mesh) in model.parts where !mesh.isEmpty {
            descriptors.append(mesh.descriptor(name: "part\(keys.count)", materialIndex: UInt32(keys.count)))
            keys.append(material)
        }
        let resource = descriptors.isEmpty ? nil : try? MeshResource.generate(from: descriptors)
        let cached = CachedProduct(mesh: resource, materials: keys, hit: model.hit,
                                   selectionBounds: model.selectionBounds, beams: model.beams)
        products[spec] = cached
        return cached
    }

    func keepProducts(_ specs: Set<ModelSpec>) {
        if products.count > specs.count { products = products.filter { specs.contains($0.key) } }
    }

    var cachedProductCount: Int { products.count }

    // MARK: Document meshes

    /// One `MeshResource` per document mesh and version; nil for empty or invalid mesh data.
    func documentMesh(_ mesh: StageMesh, version: Int) -> MeshResource? {
        if let cached = documentMeshes[mesh.id], cached.version == version { return cached.resource }
        if let prepared = preparedMeshes.removeValue(forKey: mesh.id), prepared.mesh == mesh {
            preparedMeshUseCount += 1
            documentMeshes[mesh.id] = (version, prepared.resource)
            return prepared.resource
        }
        documentMeshBuildCount += 1
        let resource = Self.makeResource(mesh)
        documentMeshes[mesh.id] = (version, resource)
        return resource
    }

    /// Meshes built ahead of use by ``prepareDocumentMeshes(_:)``, with the data they were built from.
    /// ``documentMesh(_:version:)`` takes one only if the mesh data is still equal.
    private var preparedMeshes: [MeshID: (mesh: StageMesh, resource: MeshResource?)] = [:]
    private(set) var preparedMeshUseCount = 0

    /// Builds the given meshes off the main actor, concurrently (F-10). Meshes already prepared with
    /// equal data are skipped.
    func prepareDocumentMeshes(_ meshes: [StageMesh]) async {
        let todo = meshes.filter { preparedMeshes[$0.id]?.mesh != $0 }
        guard !todo.isEmpty else { return }
        let built = await withTaskGroup(of: (StageMesh, MeshResource?).self) { group in
            for mesh in todo {
                group.addTask { (mesh, await Self.makeResourceOffMain(mesh)) }
            }
            var out: [(StageMesh, MeshResource?)] = []
            for await r in group { out.append(r) }
            return out
        }
        for (mesh, resource) in built { preparedMeshes[mesh.id] = (mesh, resource) }
    }

    /// Drops prepared meshes nothing used (call after a build that would have used them).
    func clearPreparedMeshes() { preparedMeshes.removeAll() }

    func forgetDocumentMeshes(except ids: Set<MeshID>) {
        documentMeshes = documentMeshes.filter { ids.contains($0.key) }
    }

    private static func makeResource(_ mesh: StageMesh) -> MeshResource? {
        guard let d = descriptor(mesh) else { return nil }
        return try? MeshResource.generate(from: [d])
    }

    /// `MeshResource(from:)` is nonisolated and async: the mesh is built off the main actor.
    private nonisolated static func makeResourceOffMain(_ mesh: StageMesh) async -> MeshResource? {
        guard let d = descriptor(mesh) else { return nil }
        return try? await MeshResource(from: [d])
    }

    private nonisolated static func descriptor(_ mesh: StageMesh) -> MeshDescriptor? {
        guard mesh.dataIssues.isEmpty, mesh.triangleCount > 0 else { return nil }
        var d = MeshDescriptor(name: mesh.name)
        d.positions = MeshBuffer(mesh.positions)
        if !mesh.normals.isEmpty { d.normals = MeshBuffer(mesh.normals) }
        if !mesh.uvs.isEmpty { d.textureCoordinates = MeshBuffer(mesh.uvs) }
        var indices: [UInt32] = []
        var slots: [UInt32] = []
        for part in mesh.parts {
            indices.append(contentsOf: part.indices)
            slots.append(contentsOf: repeatElement(UInt32(max(part.materialSlot, 0)), count: part.indices.count / 3))
        }
        d.primitives = .triangles(indices)
        d.materials = mesh.materialSlotCount <= 1 ? .allFaces(0) : .perFace(slots)
        return d
    }

    // MARK: Lines and text

    /// Thin tubes along 2D polylines (in the node's XY plane) and 3D leader polylines.
    func lineMesh(polylines: [[SIMD2<Float>]], leader: [SIMD3<Float>], width: Float = 0.02) -> MeshResource? {
        let key = CurveKey(curves: polylines.map(Curve2DKey.init), leader: leader)
        if let m = lineMeshes[key] { return m }
        var data = MeshData()
        let tube = MeshData.cylinder(height: 1, radius: width / 2, segments: 6, caps: false)
        func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>) {
            let v = b - a, len = simd_length(v)
            guard len > 1e-5 else { return }
            let up = SIMD3<Float>(0, 1, 0)
            let dir = v / len
            let q = simd_dot(dir, up) < -0.9999 ? simd_quatf(angle: .pi, axis: [1, 0, 0]) : simd_quatf(from: up, to: dir)
            let m = simd_float4x4.translation((a + b) / 2) * simd_float4x4(q) * simd_float4x4(diagonal: SIMD4(1, len, 1, 1))
            data.append(tube, transform: m)
        }
        for line in polylines where line.count > 1 {
            for i in 1..<line.count { segment(SIMD3(line[i - 1], 0), SIMD3(line[i], 0)) }
        }
        if leader.count > 1 { for i in 1..<leader.count { segment(leader[i - 1], leader[i]) } }
        guard !data.isEmpty else { return nil }
        let resource = try? MeshResource.generate(from: [data.descriptor(name: "lines", materialIndex: 0)])
        lineMeshes[key] = resource
        return resource
    }

    func textMesh(_ text: String, height: Float) -> MeshResource? {
        let key = TextKey(text: text, height: height)
        if let m = textMeshes[key] { return m }
        guard !text.isEmpty else { return nil }
        let m = MeshResource.generateText(text, extrusionDepth: max(height * 0.02, 0.0005),
                                          font: .systemFont(ofSize: CGFloat(max(height, 0.01))))
        textMeshes[key] = m
        return m
    }
}

extension Curve2D {
    /// The curve as points in its XY plane (arcs, circles and Béziers tessellated).
    func polyline(segmentsPerCircle n: Int = 48) -> [SIMD2<Float>] {
        func f(_ p: SIMD2<Double>) -> SIMD2<Float> { SIMD2<Float>(p) }
        switch self {
        case let .line(start, end):
            return [f(start), f(end)]
        case let .arc(center, radius, startAngle, endAngle):
            // Angles from a damaged file can be huge or NaN: reduce each one before subtracting
            // and cap the step count, so this never traps (review-01 #1).
            let n = min(max(n, 4), 4_096)
            let sweep = Curve2D.sweepDegrees(start: startAngle, end: endAngle)
            let start = Curve2D.reducedDegrees(startAngle)
            let steps = min(max(2, Int((Double(n) * sweep / 360).rounded(.up))), n)
            return (0...steps).map { i in
                let a = (start + sweep * Double(i) / Double(steps)) * .pi / 180
                return f(center + radius * SIMD2(cos(a), sin(a)))
            }
        case let .circle(center, radius):
            let n = min(max(n, 4), 4_096)
            return (0...n).map { i in
                let a = 2 * Double.pi * Double(i) / Double(n)
                return f(center + radius * SIMD2(cos(a), sin(a)))
            }
        case let .polyline(points, isClosed):
            let pts = points.map(f)
            return isClosed && pts.count > 2 ? pts + [pts[0]] : pts
        case let .cubicBezier(points, isClosed):
            guard points.count >= 4 else { return points.map(f) }
            var out: [SIMD2<Float>] = [f(points[0])]
            var i = 0
            while i + 3 < points.count {
                let (p0, c1, c2, p1) = (points[i], points[i + 1], points[i + 2], points[i + 3])
                for s in 1...16 {
                    let t = Double(s) / 16, u = 1 - t
                    out.append(f(u * u * u * p0 + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * p1))
                }
                i += 3
            }
            if isClosed, let first = out.first { out.append(first) }
            return out
        }
    }
}
