import Foundation
import simd
import VisionStageCore

/// Converts coordinates from a source space (unit + up-axis) into model space (metres, Z up),
/// or back with ``inverse`` for exporters.
///
/// The conversion is a linear map `C = rotation × scale` (no translation, determinant > 0, so
/// triangle winding is kept). How to use it:
/// - **Points and vectors** in source space: ``point(_:)`` (`C·p`).
/// - **Normals and directions**: ``direction(_:)`` (rotation only, normalized).
/// - **Lengths** (radii, text heights, elevations): ``length(_:)``.
/// - **Transforms** of a hierarchy: ``transform(_:)`` returns `C·T·C⁻¹`. The unit scale then
///   lands in the translation only, never in the basis, and every level of a hierarchy can be
///   converted on its own: `C·T₁·C⁻¹ · C·T₂·C⁻¹ · C·p = C·(T₁·T₂·p)`.
/// - **Meshes**: ``mesh(_:)`` (positions with `C`, normals with the rotation).
public struct CoordinateConversion: Sendable, Equatable {
    /// Metres per source unit, times any extra scale.
    public let scale: Double
    /// Source axes expressed in model space (columns are the images of source X, Y, Z).
    public let rotation: simd_double3x3

    /// Source Y-up to model Z-up: +90° about X, source (x, y, z) → model (x, −z, y).
    public static let yUpToZUp = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, -1, 0)))

    public init(from space: SourceSpace, additionalScale: Double = 1) {
        self.scale = Self.usableScale(space.unit.metresPerUnit * Self.usableScale(additionalScale))
        self.rotation = space.upAxis == .y ? Self.yUpToZUp : matrix_identity_double3x3
    }

    /// A conversion from a rotation (must be orthonormal with determinant +1) and a uniform scale.
    /// A scale outside ``usableScaleRange`` (a unit from a damaged file: 0, NaN, 1e-320) is brought
    /// into it rather than trapping; importers check ``isUsableScale(_:)`` first and report it.
    public init(rotation: simd_double3x3, scale: Double) {
        precondition(abs(rotation.determinant - 1) < 1e-9, "rotation must be proper (det = +1)")
        self.rotation = rotation; self.scale = Self.usableScale(scale)
    }

    /// Unit scales (metres per source unit) a conversion and its inverse can both represent.
    public static let usableScaleRange: ClosedRange<Double> = 1e-12...1e12

    /// True for a finite scale within ``usableScaleRange``.
    public static func isUsableScale(_ scale: Double) -> Bool { scale.isFinite && usableScaleRange.contains(scale) }

    /// `scale` clamped into ``usableScaleRange``; 1 when it is not a positive finite number.
    static func usableScale(_ scale: Double) -> Double {
        guard scale.isFinite, scale > 0 else { return 1 }
        return min(max(scale, usableScaleRange.lowerBound), usableScaleRange.upperBound)
    }

    public static let identity = CoordinateConversion(from: .model)

    public var isIdentity: Bool { scale == 1 && rotation == matrix_identity_double3x3 }

    /// Model space back to the source space (for exporters): `CoordinateConversion(from: .gltf).inverse`
    /// converts the document into glTF's metres, Y up.
    public var inverse: CoordinateConversion {
        CoordinateConversion(rotation: rotation.transpose, scale: 1 / scale)
    }

    /// `C` as a 4×4 matrix.
    public var matrix: simd_double4x4 {
        let l = rotation * scale
        return simd_double4x4(columns: (SIMD4(l.columns.0, 0), SIMD4(l.columns.1, 0), SIMD4(l.columns.2, 0), SIMD4(0, 0, 0, 1)))
    }

    public func point(_ p: SIMD3<Double>) -> SIMD3<Double> { rotation * (p * scale) }

    /// A direction or normal: rotated only, and normalized (a zero vector stays zero).
    public func direction(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let r = rotation * v
        let l = simd_length(r)
        return l > 0 ? r / l : r
    }

    public func length(_ value: Double) -> Double { value * scale }

    /// `C·T·C⁻¹`: the same transform expressed in model space.
    public func transform(_ t: StageTransform) -> StageTransform {
        if isIdentity { return t }
        let c = matrix
        let cInverse = inverse.matrix
        return StageTransform(c * t.matrix * cInverse)
    }

    /// Converts a mesh's positions and normals (computed in double, stored back as float).
    /// Use ``MeshRecentring/pack(_:threshold:)`` instead when the source coordinates are large.
    public func mesh(_ mesh: StageMesh) -> StageMesh {
        if isIdentity { return mesh }
        var m = mesh
        m.positions = mesh.positions.map { SIMD3<Float>(point(SIMD3<Double>($0))) }
        m.normals = mesh.normals.map { SIMD3<Float>(direction(SIMD3<Double>($0))) }
        return m
    }

    /// `self` applied after `first`: converting with `first` and then `self`.
    public func after(_ first: CoordinateConversion) -> CoordinateConversion {
        CoordinateConversion(rotation: rotation * first.rotation, scale: scale * first.scale)
    }
}
