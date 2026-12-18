import Foundation

/// The fixed convention for all coordinates stored in a ``StageDocument``.
///
/// - Lengths are **metres** (`Double`), whatever the document's display unit.
/// - Axes are **right-handed, Z up** (X right, Y away from the audience/upstage, Z up),
///   matching MVR, GDTF, DXF/DWG and IFC. Importers convert into this space (e.g. MVR mm → m,
///   glTF Y-up → Z-up); the RealityKit renderer (F-07) applies one root rotation to Y-up.
/// - Angles in payloads are **degrees** unless a property says otherwise.
public enum ModelSpace {
    public static let lengthUnit = LengthUnit.meter
    public static let upAxis = SIMD3<Double>(0, 0, 1)

    /// Converts from a source unit into model-space metres.
    public static func metres(_ value: Double, from unit: LengthUnit) -> Double { value * unit.metresPerUnit }
}

/// Units a document is displayed and typed in. Storage is always metres (``ModelSpace``).
/// Parsing and formatting (e.g. `12'6"`) belong to F-05.
public enum LengthUnit: String, Sendable, Codable, CaseIterable {
    case millimeter = "mm"
    case centimeter = "cm"
    case meter = "m"
    /// Feet and inches, shown as `12'6"`.
    case feetInches = "ft-in"

    /// Metres per one unit (for `feetInches`, per foot).
    public var metresPerUnit: Double {
        switch self {
        case .millimeter: 0.001
        case .centimeter: 0.01
        case .meter: 1
        case .feetInches: 0.3048
        }
    }
}

public struct DocumentUnits: Sendable, Equatable, Codable {
    /// Unit used for display and typed input.
    public var displayUnit: LengthUnit
    /// Display precision: decimals for metric units, the fraction denominator (e.g. 16 for 1/16")
    /// for feet-inches. Interpreted by F-05.
    public var displayPrecision: Int

    public init(displayUnit: LengthUnit = .millimeter, displayPrecision: Int = 0) {
        self.displayUnit = displayUnit
        self.displayPrecision = displayPrecision
    }
}
