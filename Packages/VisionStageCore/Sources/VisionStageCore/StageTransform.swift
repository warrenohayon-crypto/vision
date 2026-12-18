import Foundation
import simd

/// A double-precision affine transform (`simd_double4x4`, column-major, column 3 = translation).
///
/// Coordinates are in the document's model space: **metres, right-handed, Z up**
/// (the CAD / MVR / GDTF convention; see ``ModelSpace``). Non-uniform scale is allowed,
/// because MVR symbol and geometry matrices may carry it.
///
/// Encoded as 16 numbers in column-major order.
public struct StageTransform: Sendable, Equatable, Hashable, Codable {
    public var matrix: simd_double4x4

    public init(_ matrix: simd_double4x4) { self.matrix = matrix }

    public static let identity = StageTransform(matrix_identity_double4x4)

    public init(translation: SIMD3<Double>) {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(translation, 1)
        self.matrix = m
    }

    /// Translation × rotation × scale.
    public init(
        translation: SIMD3<Double> = .zero,
        rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
        scale: SIMD3<Double> = SIMD3(repeating: 1)
    ) {
        let r = simd_double3x3(rotation)
        self.matrix = simd_double4x4(columns: (
            SIMD4(r.columns.0 * scale.x, 0),
            SIMD4(r.columns.1 * scale.y, 0),
            SIMD4(r.columns.2 * scale.z, 0),
            SIMD4(translation, 1)
        ))
    }

    /// A rotation about the model's up axis (Z), in degrees, counter-clockwise seen from above.
    public init(translation: SIMD3<Double> = .zero, rotationAboutZDegrees degrees: Double) {
        let q = simd_quatd(angle: degrees * .pi / 180, axis: SIMD3(0, 0, 1))
        self.init(translation: translation, rotation: q)
    }

    /// Builds a transform from the MVR 4×3 matrix form `{u}{v}{w}{o}`: u, v, w are the local
    /// X/Y/Z axes expressed in the parent frame and o is the local origin, so
    /// `p_parent = p.x·u + p.y·v + p.z·w + o`. MVR lengths are millimetres; pass
    /// `lengthScale: 0.001` to convert the origin to metres (axes are unit-free).
    public init(mvrU u: SIMD3<Double>, v: SIMD3<Double>, w: SIMD3<Double>, o: SIMD3<Double>, lengthScale: Double = 1) {
        self.matrix = simd_double4x4(columns: (SIMD4(u, 0), SIMD4(v, 0), SIMD4(w, 0), SIMD4(o * lengthScale, 1)))
    }

    /// The MVR `{u}{v}{w}{o}` components; `lengthScale` converts the origin (e.g. 1000 for metres → mm).
    public func mvrComponents(lengthScale: Double = 1) -> (u: SIMD3<Double>, v: SIMD3<Double>, w: SIMD3<Double>, o: SIMD3<Double>) {
        (matrix.columns.0.xyz, matrix.columns.1.xyz, matrix.columns.2.xyz, matrix.columns.3.xyz * lengthScale)
    }

    public var translation: SIMD3<Double> {
        get { matrix.columns.3.xyz }
        set { matrix.columns.3 = SIMD4(newValue, 1) }
    }

    /// Length of each basis column (the scale for a transform without shear).
    public var scale: SIMD3<Double> {
        SIMD3(simd_length(matrix.columns.0.xyz), simd_length(matrix.columns.1.xyz), simd_length(matrix.columns.2.xyz))
    }

    public var inverse: StageTransform { StageTransform(matrix.inverse) }

    /// `lhs * rhs`: applies `rhs` first, then `lhs` (parent * local = world).
    public static func * (lhs: StageTransform, rhs: StageTransform) -> StageTransform {
        StageTransform(lhs.matrix * rhs.matrix)
    }

    public func apply(toPoint p: SIMD3<Double>) -> SIMD3<Double> {
        (matrix * SIMD4(p, 1)).xyz
    }

    public func apply(toVector v: SIMD3<Double>) -> SIMD3<Double> {
        (matrix * SIMD4(v, 0)).xyz
    }

    public func isApproximatelyEqual(to other: StageTransform, tolerance: Double = 1e-9) -> Bool {
        for c in 0..<4 {
            let d = abs(matrix[c] - other.matrix[c])
            if d.max() > tolerance { return false }
        }
        return true
    }

    // MARK: Hashable / Codable

    public func hash(into hasher: inout Hasher) {
        for c in 0..<4 {
            let col = matrix[c]
            for r in 0..<4 { hasher.combine(col[r]) }
        }
    }

    public var columnMajorValues: [Double] {
        (0..<4).flatMap { c in (0..<4).map { r in matrix[c][r] } }
    }

    public init(columnMajorValues values: [Double]) throws {
        guard values.count == 16 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "StageTransform needs 16 values, got \(values.count)"))
        }
        func col(_ c: Int) -> SIMD4<Double> { SIMD4(values[c * 4], values[c * 4 + 1], values[c * 4 + 2], values[c * 4 + 3]) }
        self.matrix = simd_double4x4(columns: (col(0), col(1), col(2), col(3)))
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.singleValueContainer().decode([Double].self)
        do {
            try self.init(columnMajorValues: values)
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "StageTransform needs 16 values, got \(values.count)"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(columnMajorValues)
    }
}

extension SIMD4 where Scalar == Double {
    @inlinable var xyz: SIMD3<Double> { SIMD3(x, y, z) }
}
