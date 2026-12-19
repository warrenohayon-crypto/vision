import Foundation
import VisionStageCore

/// Unit conversions between the document's photometric values and Cycles' radiometric light
/// units. Cycles (like Blender) uses watts and treats 1 W as 683 lm at 555 nm; a spot light's power
/// is given as if it radiated in every direction and the cone only masks it.
public enum Photometry {
    /// Lumens per watt of radiant power at 555 nm (the definition of the candela).
    public static let lumensPerWatt = 683.0

    /// Solid angle (steradians) of a cone with this full apex angle in degrees.
    public static func solidAngle(fullAngleDegrees a: Double) -> Double {
        let half = min(max(a, 0.01), 359.99) * .pi / 360
        return 2 * .pi * (1 - cos(half))
    }

    /// Cycles spot-light power (W) for a fixture putting `lumens` into a cone of `fullAngleDegrees`:
    /// intensity I = Φ / Ω (candela), and Cycles' spot power is 4π·I / 683.
    public static func spotPower(lumens: Double, fullAngleDegrees: Double) -> Double {
        let candela = max(lumens, 0) / solidAngle(fullAngleDegrees: fullAngleDegrees)
        return 4 * .pi * candela / lumensPerWatt
    }

    /// Cycles point-light power (W) for an isotropic source of `lumens`.
    public static func pointPower(lumens: Double) -> Double { max(lumens, 0) / lumensPerWatt }

    /// Cycles area-light power (W) that gives about `lux` on the axis at `distance` metres (far-field
    /// approximation of a Lambertian emitter: E ≈ P / (π d²)).
    public static func areaPower(lux: Double, distance: Double) -> Double {
        max(lux, 0) / lumensPerWatt * .pi * distance * distance
    }

    /// Luminous flux estimate for a catalog fixture from its electrical power (W): about 30 lm per
    /// watt out of the front lens, typical of LED and discharge moving lights. Nil power gives
    /// 10,000 lm. Always an estimate: catalog products carry no photometrics.
    public static func estimatedLumens(electricalWatts: Int?) -> Double {
        guard let w = electricalWatts, w > 0 else { return 10_000 }
        return min(max(Double(w) * 30, 1_000), 80_000)
    }

    /// Linear RGB (max component 1) of a CIE 1931 xy chromaticity (MVR fixture colour), sRGB primaries.
    public static func linearRGB(_ c: CIEColor) -> [Double] {
        guard c.y > 1e-6 else { return [1, 1, 1] }
        let X = c.x / c.y, Y = 1.0, Z = (1 - c.x - c.y) / c.y
        let r = max(3.2406 * X - 1.5372 * Y - 0.4986 * Z, 0)
        let g = max(-0.9689 * X + 1.8758 * Y + 0.0415 * Z, 0)
        let b = max(0.0557 * X - 0.2040 * Y + 1.0570 * Z, 0)
        let m = max(r, g, b, 1e-6)
        return [r / m, g / m, b / m]
    }

    /// Linear RGB (max component 1) of a black body at `kelvin` (Tanner Helland's fit of the
    /// Planckian locus, sRGB-encoded, decoded to linear). Good enough for lamp tints.
    public static func linearRGB(kelvin: Double) -> [Double] {
        let t = min(max(kelvin, 1000), 40000) / 100
        var r: Double, g: Double, b: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
            b = t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
            b = 255
        }
        func lin(_ v: Double) -> Double {
            let s = min(max(v / 255, 0), 1)
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let rgb = [lin(r), lin(g), lin(b)]
        let m = max(rgb.max() ?? 1, 1e-6)
        return rgb.map { $0 / m }
    }

    /// Linear RGB of an sRGB-encoded component triple.
    public static func linearFromSRGB(_ rgb: [Float]) -> [Double] {
        rgb.map { v in
            let s = Double(min(max(v, 0), 1))
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
    }
}
