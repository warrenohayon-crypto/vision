import Foundation
import RealityKit
import simd

/// What a primitive is for, which decides whether it counts for hit boxes and selection bounds.
enum PrimitiveRole: Sendable {
    /// Physical geometry: drawn, hittable, inside the selection box.
    case solid
    /// A roof, tent or mobile-stage canopy (or back wall): drawn but never hittable, so taps reach
    /// what is under it; the structure stays selectable by its legs and beams (Phase 0 fix d42b3c3).
    case cover
    /// A light, haze or flame effect: drawn, never hittable, outside the selection box.
    case effect
}

/// One merged piece of a procedural model, in the builder's frame.
struct Primitive {
    var mesh: MeshData
    var material: MaterialKey
    /// Primitives with the same group form one part when building structural hit boxes
    /// (a truss span built as a unit, a cabinet and its grille).
    var group: Int
    var role: PrimitiveRole
    var bounds: BoundingBox
}

/// A light beam suggested by a product shape (a moving head's cone, a projector's throw).
/// The beam layer draws it; it is never part of the object's mesh.
public struct BeamHint: Sendable, Equatable {
    /// Where the beam leaves the fixture, in the node's frame.
    public var apex: SIMD3<Float>
    /// Unit direction in the node's frame.
    public var direction: SIMD3<Float>
    public var length: Float
    /// Radius at `length`.
    public var radius: Float
    public var color: RenderColor
    public var opacity: Float

    func transformed(by m: simd_float4x4) -> BeamHint {
        var b = self
        b.apex = (m * SIMD4(apex, 1)).xyz
        b.direction = simd_normalize((m * SIMD4(direction, 0)).xyz)
        return b
    }
}

/// A handle to a placed primitive, so later primitives can be positioned relative to it
/// (the app's `parent:` entities) and join its hit-box group.
struct Frame {
    var matrix: simd_float4x4
    var group: Int
}

/// Collects primitives the way the app's `ProductModelFactory.Builder` collected entities, but as
/// data: the renderer merges them into one mesh per material and derives hit boxes, selection
/// bounds and beams from the same list. Y up, front towards +Z, base on y = 0.
final class ModelBuilder {
    private(set) var primitives: [Primitive] = []
    private(set) var beams: [BeamHint] = []
    private var nextGroup = 0
    /// Set while building a sub-assembly (`assembly`), whose primitives share one group.
    private var assemblyGroup: Int?
    private var base: simd_float4x4

    /// `base` places everything built (the app flipped hung fixtures with a rotation of π about X).
    init(base: simd_float4x4 = matrix_identity_float4x4) { self.base = base }

    private func group(for parent: Frame?) -> Int {
        if let parent { return parent.group }
        if let assemblyGroup { return assemblyGroup }
        defer { nextGroup += 1 }
        return nextGroup
    }

    private func place(_ local: simd_float4x4, parent: Frame?) -> simd_float4x4 {
        (parent?.matrix ?? base) * local
    }

    private func add(_ mesh: MeshData, _ material: MaterialKey, local: simd_float4x4, parent: Frame?, role: PrimitiveRole) -> Frame {
        let m = place(local, parent: parent)
        let g = group(for: parent)
        let placed = mesh.transformed(m)
        primitives.append(Primitive(mesh: placed, material: material, group: g,
                                    role: material.isEffect ? .effect : role, bounds: placed.bounds))
        return Frame(matrix: m, group: g)
    }

    @discardableResult
    func box(_ w: Float, _ h: Float, _ d: Float, _ m: MaterialKey, at p: SIMD3<Float>, corner: Float = 0,
             rot: simd_quatf? = nil, parent: Frame? = nil, role: PrimitiveRole = .solid) -> Frame {
        // Corner rounding is cosmetic and not reproduced (`corner` is kept so the shapes read as in the app).
        _ = corner
        let local = .translation(p) * (rot.map(simd_float4x4.rotation) ?? matrix_identity_float4x4)
        return add(.box([w, h, d]), m, local: local, parent: parent, role: role)
    }

    /// Cylinder with its axis along `axis` (default: vertical).
    @discardableResult
    func cyl(_ h: Float, _ r: Float, _ m: MaterialKey, at p: SIMD3<Float>, axis: SIMD3<Float> = [0, 1, 0],
             parent: Frame? = nil) -> Frame {
        let segments = r >= 0.15 ? 24 : (r >= 0.04 ? 14 : 8)
        let mesh = MeshData.cylinder(height: h, radius: r, segments: segments, caps: r >= 0.03)
        return add(mesh, m, local: .translation(p) * .rotation(orient(axis)), parent: parent, role: .solid)
    }

    /// A beam cone whose apex sits at `apex` and that opens towards `direction`. Recorded as a
    /// ``BeamHint`` for the beam layer, not drawn with the body.
    func cone(length: Float, radius: Float, _ m: MaterialKey, apex: SIMD3<Float>, direction: SIMD3<Float>, parent: Frame? = nil) {
        let (color, opacity): (RenderColor, Float) = switch m {
        case .effect(let c, let o): (c, o)
        case .glow(let c), .pbr(let c, _, _), .translucent(let c, _, _): (c, 0.2)
        case .document(let look): (look.baseColor, 0.2)
        }
        let hint = BeamHint(apex: apex, direction: simd_normalize(direction), length: length, radius: radius,
                            color: color, opacity: opacity)
        beams.append(hint.transformed(by: parent?.matrix ?? base))
    }

    @discardableResult
    func sphere(_ r: Float, _ m: MaterialKey, at p: SIMD3<Float>, parent: Frame? = nil) -> Frame {
        add(.sphere(radius: r, segments: r >= 0.1 ? 16 : 10, rings: r >= 0.1 ? 10 : 6), m,
            local: .translation(p), parent: parent, role: .solid)
    }

    /// Ready-made triangles in the builder's frame (each a part of its own, or of the current assembly).
    func mesh(_ mesh: MeshData, _ m: MaterialKey, role: PrimitiveRole = .solid) {
        guard !mesh.isEmpty else { return }
        _ = add(mesh, m, local: matrix_identity_float4x4, parent: nil, role: role)
    }

    /// A tube from a to b (truss chords, diagonals, stand legs …).
    func member(_ a: SIMD3<Float>, _ b: SIMD3<Float>, r: Float, _ m: MaterialKey, parent: Frame? = nil) {
        let v = b - a
        let len = simd_length(v)
        guard len > 0.0005 else { return }
        cyl(len, r, m, at: (a + b) / 2, axis: v / len, parent: parent)
    }

    /// Builds a sub-assembly (a truss span of a roof) placed at `p`, rotated `rotY` about Y.
    /// All its primitives form one hit-box group, as the app's sub-builder entity did.
    func assembly(at p: SIMD3<Float>, rotY: Float, _ body: (ModelBuilder) -> Void) {
        let savedBase = base, savedGroup = assemblyGroup
        base = base * .translation(p) * .rotation(simd_quatf(angle: rotY, axis: [0, 1, 0]))
        assemblyGroup = nextGroup
        nextGroup += 1
        body(self)
        base = savedBase
        assemblyGroup = savedGroup
    }

    func orient(_ axis: SIMD3<Float>) -> simd_quatf {
        let up = SIMD3<Float>(0, 1, 0)
        let a = simd_normalize(axis)
        if simd_dot(a, up) < -0.9999 { return simd_quatf(angle: .pi, axis: [1, 0, 0]) }
        return simd_quatf(from: up, to: a)
    }
}
