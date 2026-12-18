import Foundation
import RealityKit
import simd

/// The R-06 first version of light beams: one cone per beam, all merged into a single entity with one
/// mesh part per colour bucket (`UnlitMaterial` ignores vertex colour, R-06 §4), drawn additively once
/// the program is prepared. The layer lives under the document root, so beams are in model space.
///
/// Deliberately simple: no falloff texture, dimmer, pan/tilt, zoom, gobos or haze (Phase 4, R-06 §6).
@MainActor
final class BeamLayer {
    struct Beam {
        /// In model space.
        var hint: BeamHint
    }

    let entity = Entity()
    private var additiveProgram: UnlitMaterial.Program?
    private var materials: [BucketKey: UnlitMaterial] = [:]
    private(set) var bucketCount = 0
    private(set) var beamCount = 0
    /// The beams last drawn, in model space (for tests and debugging).
    private(set) var lastBeams: [BeamHint] = []

    struct BucketKey: Hashable {
        var r: Int, g: Int, b: Int, o: Int
        init(_ c: RenderColor, opacity: Float) {
            func q(_ v: Float, _ steps: Float) -> Int { Int((min(max(v, 0), 1) * steps).rounded()) }
            r = q(c.red, 8); g = q(c.green, 8); b = q(c.blue, 8); o = q(opacity, 20)
        }
        var color: RenderColor { RenderColor(red: Float(r) / 8, green: Float(g) / 8, blue: Float(b) / 8) }
        var opacity: Float { Float(o) / 20 }
    }

    private static let sortGroup = ModelSortGroup(depthPass: nil)

    init() {
        entity.name = RenderEntityName.beams
    }

    var isAdditive: Bool { additiveProgram != nil }

    func prepareAdditive() async {
        guard additiveProgram == nil else { return }
        var d = UnlitMaterial.Program.Descriptor()
        d.blendMode = .add
        additiveProgram = await UnlitMaterial.Program(descriptor: d)
        materials.removeAll()
    }

    private func material(_ key: BucketKey) -> UnlitMaterial {
        if let m = materials[key] { return m }
        var m: UnlitMaterial
        if let additiveProgram {
            m = UnlitMaterial(program: additiveProgram)
            // Additive: the colour is the light added, so scale it by the beam's strength.
            let c = key.color, k = key.opacity
            m.color = .init(tint: RenderColor(red: c.red * k, green: c.green * k, blue: c.blue * k).materialColor)
        } else {
            m = UnlitMaterial(color: key.color.materialColor)
            m.blending = .transparent(opacity: .init(floatLiteral: key.opacity))
        }
        m.faceCulling = .none
        materials[key] = m
        return m
    }

    func clear() {
        entity.components.remove(ModelComponent.self)
        bucketCount = 0
        beamCount = 0
        lastBeams = []
    }

    func update(_ beams: [Beam], resources: RenderResources) {
        var buckets: [BucketKey: MeshData] = [:]
        var order: [BucketKey] = []
        for beam in beams {
            let h = beam.hint
            guard h.length > 0.01, simd_length(h.direction) > 0.5 else { continue }
            let key = BucketKey(h.color, opacity: h.opacity)
            if buckets[key] == nil { order.append(key); buckets[key] = MeshData() }
            // Cone along +Z from the origin; turn +Z onto the beam direction and move it to the apex.
            let q = simd_dot(h.direction, [0, 0, 1]) < -0.9999
                ? simd_quatf(angle: .pi, axis: [1, 0, 0]) : simd_quatf(from: [0, 0, 1], to: h.direction)
            let m = simd_float4x4.translation(h.apex) * simd_float4x4(q)
            buckets[key]!.append(.beamCone(length: h.length, radius: h.radius), transform: m)
        }
        guard !order.isEmpty else { clear(); return }
        let descriptors = order.enumerated().map { buckets[$1]!.descriptor(name: "beams\($0)", materialIndex: UInt32($0)) }
        guard let mesh = try? MeshResource.generate(from: descriptors) else { clear(); return }
        entity.components.set(ModelComponent(mesh: mesh, materials: order.map(material)))
        // Draw in a stable order among transparent geometry (R-06 §6.1).
        entity.components.set(ModelSortGroupComponent(group: Self.sortGroup, order: 0))
        bucketCount = order.count
        beamCount = beams.count
        lastBeams = beams.map(\.hint)
    }
}
