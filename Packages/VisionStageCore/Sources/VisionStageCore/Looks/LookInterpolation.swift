import Foundation

/// Crossfades between sparse fixture states (card L3-01).
///
/// Rules, per attribute, for a fade position `t` in 0...1:
/// - **Both ends set:** interpolated. Intensity, tilt and zoom linearly; colour in OKLab (a
///   perceptual space, so red → blue passes through purple instead of a dark muddy middle); pan
///   along the shortest way round (pan is mod 360°; tilt is not wrapped, its range is mechanical).
///   Strobe is discrete and switches at the start of the fade.
/// - **One end unset:** the unset end is resolved from `designed` (what the renderer draws for
///   the fixture without a look: colour and zoom from the designed beam) and intensity counts as
///   full (1). When no designed value is known (pan/tilt, whose designed aim is the focus point),
///   the attribute snaps: unset → set at the start of the fade, set → unset at the end.
/// - `t <= 0` returns `from` and `t >= 1` returns `to` exactly (no colour round-trip noise), and
///   equal ends are returned as they are, so a fade only reports fixtures that really change.
public enum LookInterpolation {
    /// Fixture states between `from` (t = 0) and `to` (t = 1). Fixtures set at neither end are
    /// absent; a fixture whose result has no attribute set is absent (designed).
    public static func mix(_ from: [NodeID: FixtureLookState], _ to: [NodeID: FixtureLookState], t: Double,
                           designed: [NodeID: FixtureLookState] = [:]) -> [NodeID: FixtureLookState] {
        if t <= 0 { return from }
        if t >= 1 { return to }
        var out: [NodeID: FixtureLookState] = [:]
        out.reserveCapacity(max(from.count, to.count))
        for (id, a) in from {
            let s = mix(a, to[id], t: t, designed: designed[id])
            if !s.isEmpty { out[id] = s }
        }
        for (id, b) in to where from[id] == nil {
            let s = mix(nil, b, t: t, designed: designed[id])
            if !s.isEmpty { out[id] = s }
        }
        return out
    }

    /// One fixture's state between `a` and `b`.
    public static func mix(_ a: FixtureLookState?, _ b: FixtureLookState?, t: Double, designed: FixtureLookState? = nil) -> FixtureLookState {
        if t <= 0 { return a ?? FixtureLookState() }
        if t >= 1 { return b ?? FixtureLookState() }
        if a == b { return a ?? FixtureLookState() }
        let a = a ?? FixtureLookState(), b = b ?? FixtureLookState()
        var s = FixtureLookState()
        s.intensity = scalar(a.intensity, b.intensity, t, unset: 1)
        s.color = color(a.color, b.color, t, designed: designed?.color)
        s.pan = numeric(a.pan, b.pan, t, designed: designed?.pan, lerp: lerpAngle)
        s.tilt = numeric(a.tilt, b.tilt, t, designed: designed?.tilt, lerp: lerp)
        s.zoom = numeric(a.zoom, b.zoom, t, designed: designed?.zoom, lerp: lerp)
        s.strobe = discrete(a.strobe, b.strobe)
        return s
    }

    // MARK: Attribute rules

    static func scalar(_ a: Double?, _ b: Double?, _ t: Double, unset: Double) -> Double? {
        switch (a, b) {
        case (nil, nil): return nil
        case let (a?, b?): return a == b ? a : lerp(a, b, t)
        case let (a?, nil): return lerp(a, unset, t)
        case let (nil, b?): return lerp(unset, b, t)
        }
    }

    static func numeric(_ a: Double?, _ b: Double?, _ t: Double, designed: Double?, lerp f: (Double, Double, Double) -> Double) -> Double? {
        switch (a, b) {
        case (nil, nil): return nil
        case let (a?, b?): return a == b ? a : f(a, b, t)
        case let (a?, nil): return designed.map { f(a, $0, t) } ?? a      // snaps to unset at the end
        case let (nil, b?): return designed.map { f($0, b, t) } ?? b      // snaps to set at the start
        }
    }

    static func color(_ a: LookColor?, _ b: LookColor?, _ t: Double, designed: LookColor?) -> LookColor? {
        switch (a, b) {
        case (nil, nil): return nil
        case let (a?, b?): return a == b ? a : mixOKLab(a, b, t)
        case let (a?, nil): return designed.map { mixOKLab(a, $0, t) } ?? a
        case let (nil, b?): return designed.map { mixOKLab($0, b, t) } ?? b
        }
    }

    /// Discrete attributes switch at the start of a fade, except that going to unset waits for
    /// the end (the layer below takes over when the fade completes).
    static func discrete(_ a: Double?, _ b: Double?) -> Double? { b ?? a }

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    /// Pan along the shortest way round: 170° → −170° goes through 180°, not through 0°.
    static func lerpAngle(_ a: Double, _ b: Double, _ t: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return a + d * t
    }

    // MARK: OKLab (Björn Ottosson, 2020). Inputs are treated as sRGB-encoded 0...1.

    public static func mixOKLab(_ a: LookColor, _ b: LookColor, _ t: Double) -> LookColor {
        let la = toOKLab(a.simd), lb = toOKLab(b.simd)
        return LookColor(fromOKLab(la + (lb - la) * t))
    }

    static func toOKLab(_ srgb: SIMD3<Double>) -> SIMD3<Double> {
        let c = SIMD3(linear(srgb.x), linear(srgb.y), linear(srgb.z))
        let l = 0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z
        let m = 0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z
        let s = 0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z
        let l_ = cbrt(l), m_ = cbrt(m), s_ = cbrt(s)
        return SIMD3(0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
                     1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
                     0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_)
    }

    static func fromOKLab(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        let l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return SIMD3(encoded(r), encoded(g), encoded(b))
    }

    private static func linear(_ v: Double) -> Double {
        let v = min(max(v, 0), 1)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ v: Double) -> Double {
        let v = min(max(v, 0), 1)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
}
