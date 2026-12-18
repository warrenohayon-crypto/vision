import Foundation

// Exact conversions between display values and model-space metres (F-05).
//
// Conversions divide or multiply by exact integers (1000, 100, 254/10000, 3048/10000) instead of
// multiplying by inexact constants such as 0.001, so that typed values like 350 cm give the same
// double as 3.5 m.

extension LengthUnit {
    /// The symbol shown after a metric value (`mm`, `cm`, `m`). Feet-inches use `'` and `"` marks.
    public var symbol: String {
        switch self {
        case .millimeter: "mm"
        case .centimeter: "cm"
        case .meter: "m"
        case .feetInches: "ft"
        }
    }

    /// Converts a value in this unit to metres. For ``feetInches`` the value is in **feet**,
    /// matching ``metresPerUnit``.
    public func metres(fromValue value: Double) -> Double {
        switch self {
        case .millimeter: value / 1000
        case .centimeter: value / 100
        case .meter: value
        case .feetInches: LengthMath.metres(fromFeet: value)
        }
    }

    /// Converts metres to a value in this unit. For ``feetInches`` the result is in **feet**.
    public func value(fromMetres metres: Double) -> Double {
        switch self {
        case .millimeter: metres * 1000
        case .centimeter: metres * 100
        case .meter: metres
        case .feetInches: LengthMath.feet(fromMetres: metres)
        }
    }
}

/// Exact imperial conversions (1 in = 25.4 mm exactly, 1 ft = 304.8 mm exactly).
public enum LengthMath {
    public static func metres(fromInches inches: Double) -> Double { inches * 254 / 10_000 }
    public static func metres(fromFeet feet: Double) -> Double { feet * 3048 / 10_000 }
    public static func inches(fromMetres metres: Double) -> Double { metres * 10_000 / 254 }
    public static func feet(fromMetres metres: Double) -> Double { metres * 10_000 / 3048 }
}
