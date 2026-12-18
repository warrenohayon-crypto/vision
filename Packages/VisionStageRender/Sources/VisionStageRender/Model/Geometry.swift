import Foundation
import RealityKit
import simd
import VisionStageCore

// MARK: - Colour

/// An sRGB-encoded colour (what `Material.Color` takes), components 0...1.
public struct RenderColor: Sendable, Hashable {
    public var red: Float
    public var green: Float
    public var blue: Float
    public var alpha: Float

    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public init(white: Float, alpha: Float = 1) { self.init(red: white, green: white, blue: white, alpha: alpha) }

    /// From a document colour, which is linear light.
    public init(linear c: StageColor) {
        func encode(_ v: Double) -> Float {
            let v = min(max(v, 0), 1)
            return Float(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
        }
        self.init(red: encode(c.red), green: encode(c.green), blue: encode(c.blue), alpha: Float(min(max(c.alpha, 0), 1)))
    }

    /// From a CIE 1931 xyY colour (MVR fixture colour), normalised to full brightness.
    public init(cie: CIEColor) {
        guard cie.y > 1e-6 else { self = .white; return }
        let X = cie.x / cie.y, Y = 1.0, Z = (1 - cie.x - cie.y) / cie.y
        var r = 3.2406 * X - 1.5372 * Y - 0.4986 * Z
        var g = -0.9689 * X + 1.8758 * Y + 0.0415 * Z
        var b = 0.0557 * X - 0.2040 * Y + 1.0570 * Z
        r = max(r, 0); g = max(g, 0); b = max(b, 0)
        let m = max(r, g, b, 1e-6)
        self.init(linear: StageColor(red: r / m, green: g / m, blue: b / m))
    }

    var rgb: SIMD3<Float> { SIMD3(red, green, blue) }

    var materialColor: Material.Color {
        Material.Color(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public static let white = RenderColor(white: 1)
    static let systemYellow = RenderColor(red: 1, green: 0.8, blue: 0)
    static let systemRed = RenderColor(red: 1, green: 0.231, blue: 0.188)
    static let systemGreen = RenderColor(red: 0.204, green: 0.78, blue: 0.349)
    static let systemBlue = RenderColor(red: 0, green: 0.478, blue: 1)
}

// MARK: - Material keys

/// A value describing a RealityKit material, so materials can be cached and geometry merged per material.
enum MaterialKey: Hashable, Sendable {
    /// Physically based, opaque.
    case pbr(RenderColor, roughness: Float, metallic: Float)
    /// Physically based, transparent, both faces (roof and tent canopies).
    case translucent(RenderColor, roughness: Float, opacity: Float)
    /// Unlit, opaque (LEDs, lenses, screens).
    case glow(RenderColor)
    /// Unlit, transparent, both faces (light, haze and flame effects). Excluded from hit boxes.
    case effect(RenderColor, opacity: Float)
    /// A document material, by value (so an edit to the material is a different key).
    case document(DocumentMaterialLook)

    var isEffect: Bool { if case .effect = self { true } else { false } }
}

/// The parts of a ``StageMaterial`` the renderer uses.
struct DocumentMaterialLook: Hashable, Sendable {
    var baseColor: RenderColor
    var metallic: Float
    var roughness: Float
    var emissive: RenderColor?

    init(_ m: StageMaterial) {
        baseColor = RenderColor(linear: m.baseColor)
        metallic = Float(m.metallic)
        roughness = Float(m.roughness)
        emissive = m.emissiveColor.map(RenderColor.init(linear:))
    }

    init(color: RenderColor) {
        baseColor = color; metallic = 0; roughness = 0.6; emissive = nil
    }
}

// MARK: - CPU mesh data

/// Triangle data in some local frame, before it becomes a `MeshResource`.
struct MeshData {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    var isEmpty: Bool { indices.isEmpty }

    mutating func append(_ other: MeshData, transform m: simd_float4x4 = matrix_identity_float4x4) {
        let base = UInt32(positions.count)
        let normalMatrix = simd_float3x3(m.columns.0.xyz, m.columns.1.xyz, m.columns.2.xyz).inverse.transpose
        positions.reserveCapacity(positions.count + other.positions.count)
        for p in other.positions { positions.append((m * SIMD4(p, 1)).xyz) }
        for n in other.normals { normals.append(simd_normalize(normalMatrix * n)) }
        indices.append(contentsOf: other.indices.map { $0 + base })
    }

    func transformed(_ m: simd_float4x4) -> MeshData {
        var out = MeshData()
        out.append(self, transform: m)
        return out
    }

    var bounds: BoundingBox {
        guard var lo = positions.first else { return BoundingBox() }
        var hi = lo
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return BoundingBox(min: lo, max: hi)
    }

    func descriptor(name: String, materialIndex: UInt32) -> MeshDescriptor {
        var d = MeshDescriptor(name: name)
        d.positions = MeshBuffer(positions)
        if normals.count == positions.count { d.normals = MeshBuffer(normals) }
        d.primitives = .triangles(indices)
        d.materials = .allFaces(materialIndex)
        return d
    }

    // MARK: Primitives (Y up, centred on the origin, as RealityKit's generators)

    static func box(_ size: SIMD3<Float>) -> MeshData {
        let h = simd_max(size, SIMD3(repeating: 0.001)) / 2
        var m = MeshData()
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            ([1, 0, 0], [0, 0, -1], [0, 1, 0]), ([-1, 0, 0], [0, 0, 1], [0, 1, 0]),
            ([0, 1, 0], [1, 0, 0], [0, 0, -1]), ([0, -1, 0], [1, 0, 0], [0, 0, 1]),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0]), ([0, 0, -1], [-1, 0, 0], [0, 1, 0]),
        ]
        for (n, u, v) in faces {
            let base = UInt32(m.positions.count)
            for (su, sv) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                m.positions.append((n + u * su + v * sv) * h)
                m.normals.append(n)
            }
            m.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return m
    }

    /// Cylinder along Y, from −h/2 to h/2.
    static func cylinder(height: Float, radius: Float, segments: Int, caps: Bool = true) -> MeshData {
        let h = max(height, 0.001) / 2, r = max(radius, 0.001)
        var m = MeshData()
        for i in 0...segments {
            let a = 2 * Float.pi * Float(i) / Float(segments)
            let n = SIMD3<Float>(cos(a), 0, -sin(a))
            m.positions += [SIMD3(n.x * r, -h, n.z * r), SIMD3(n.x * r, h, n.z * r)]
            m.normals += [n, n]
        }
        for i in 0..<UInt32(segments) {
            let a = i * 2, b = a + 2
            m.indices += [a, b, a + 1, a + 1, b, b + 1]
        }
        guard caps else { return m }
        for (y, ny) in [(h, Float(1)), (-h, Float(-1))] {
            let centre = UInt32(m.positions.count)
            m.positions.append([0, y, 0]); m.normals.append([0, ny, 0])
            for i in 0..<segments {
                let a = 2 * Float.pi * Float(i) / Float(segments)
                m.positions.append([cos(a) * r, y, -sin(a) * r]); m.normals.append([0, ny, 0])
            }
            for i in 0..<UInt32(segments) {
                let a = centre + 1 + i, b = centre + 1 + (i + 1) % UInt32(segments)
                m.indices += ny > 0 ? [centre, a, b] : [centre, b, a]
            }
        }
        return m
    }

    static func sphere(radius: Float, segments: Int = 16, rings: Int = 10) -> MeshData {
        let r = max(radius, 0.001)
        var m = MeshData()
        for j in 0...rings {
            let phi = Float.pi * Float(j) / Float(rings)
            for i in 0...segments {
                let theta = 2 * Float.pi * Float(i) / Float(segments)
                let n = SIMD3<Float>(sin(phi) * cos(theta), cos(phi), -sin(phi) * sin(theta))
                m.positions.append(n * r); m.normals.append(n)
            }
        }
        let row = UInt32(segments + 1)
        for j in 0..<UInt32(rings) {
            for i in 0..<UInt32(segments) {
                let a = j * row + i, b = a + row
                m.indices += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        return m
    }

    /// Open cone with its apex at the origin, opening along +Z to a circle of `radius` at z = `length`.
    /// Used for light beams (seen from inside and outside, so no caps).
    static func beamCone(length: Float, radius: Float, segments: Int = 16) -> MeshData {
        var m = MeshData()
        m.positions.append(.zero); m.normals.append([0, 0, -1])
        for i in 0..<segments {
            let a = 2 * Float.pi * Float(i) / Float(segments)
            let p = SIMD3<Float>(cos(a) * radius, sin(a) * radius, length)
            m.positions.append(p)
            m.normals.append(simd_normalize(SIMD3(cos(a), sin(a), -radius / max(length, 0.001))))
        }
        for i in 0..<UInt32(segments) { m.indices += [0, 1 + i, 1 + (i + 1) % UInt32(segments)] }
        return m
    }
}

// MARK: - Matrix and box helpers

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension simd_float4x4 {
    init(_ t: StageTransform) {
        let m = t.matrix
        self.init(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }

    static func rotation(_ q: simd_quatf) -> simd_float4x4 { simd_float4x4(q) }
}

/// Model space is Z up (CAD, MVR, GDTF); RealityKit is Y up. The product shapes are built Y up with
/// their front towards +Z, like the app's `ProductModelFactory`; this turns them into the node's Z-up
/// frame (builder +Y → model +Z, builder front +Z → model −Y, towards the audience).
let builderToModel = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))

extension BoundingBox {
    /// The axis-aligned box around this box after a transform.
    func transformed(by m: simd_float4x4) -> BoundingBox {
        guard !isEmpty else { return self }
        var out = BoundingBox()
        var first = true
        for x in [min.x, max.x] { for y in [min.y, max.y] { for z in [min.z, max.z] {
            let p = (m * SIMD4(x, y, z, 1)).xyz
            if first { out = BoundingBox(min: p, max: p); first = false } else { out.formUnion(p) }
        } } }
        return out
    }
}
