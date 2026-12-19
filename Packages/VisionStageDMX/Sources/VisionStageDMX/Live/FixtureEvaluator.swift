import Foundation
import VisionStageCore

/// Turns DMX levels into a ``FixtureLiveState`` through a fixture's mode layout (card L2-01).
///
/// For each channel: read its bytes (coarse first, from the patch address of the channel's break),
/// find the channel function in effect, and map the value linearly from the function's DMX range
/// onto its physical range (GDTF `PhysicalFrom`/`PhysicalTo`). Then, by attribute:
///
/// | Attribute | Result |
/// |---|---|
/// | `Dimmer` | intensity (physical / its largest bound, so 0...100 % reads as 0...1) |
/// | `Pan`, `Tilt` | degrees from home |
/// | `Zoom` | full beam angle, degrees |
/// | `ColorAdd_R/G/B/W/A`, `ColorRGB_Red/Green/Blue/White/Amber` | additive mix |
/// | `ColorSub_C/M/Y`, `ColorRGB_Cyan/Magenta/Yellow` | subtractive filters |
/// | `Color1`… with a wheel | the slot's CIE colour (indexed slots only; rotation is ignored) |
/// | `Shutter…` | `…Strobe…` functions strobe at the physical value (Hz); a function or channel set named “closed” closes; anything else is open |
///
/// Additive mixing sets the colour's hue and scales the intensity by its brightest component, so a
/// fixture at full dimmer with all colours at 0 is dark, as on stage. Channels of repeated geometry
/// (pixels) are averaged when the fixture has no main channel for the attribute. Anything else
/// (gobos, prisms, focus, CTO, control channels) is ignored.
public enum FixtureEvaluator {
    /// Reads one level; nil when that universe has no data.
    public typealias Levels = (_ universe: Int, _ address: Int) -> UInt8?

    /// The fixture's state, or nil when none of its channels can be read (no data for its universes).
    public static func state(layout: DMXModeLayout, addresses: [Int: DMXAddress], levels: Levels) -> FixtureLiveState? {
        var main: [String: Double] = [:]
        var instanceSum: [String: (sum: Double, count: Int)] = [:]
        var wheelColors: [SIMD3<Double>] = []
        var shutter: FixtureLiveState.Shutter?
        var anyRead = false

        for channel in layout.channels {
            guard let raw = value(of: channel, addresses: addresses, levels: levels) else { continue }
            anyRead = true
            guard let fn = channel.function(at: raw) else { continue }
            let end = channel.end(of: fn) - 1
            let t = end > fn.dmxFrom ? Double(raw - fn.dmxFrom) / Double(end - fn.dmxFrom) : 0
            let physical = fn.physicalFrom + (fn.physicalTo - fn.physicalFrom) * min(max(t, 0), 1)
            let attribute = fn.attribute.isEmpty ? channel.attribute : fn.attribute

            if attribute.hasPrefix("Shutter") || channel.attribute.hasPrefix("Shutter") {
                guard !channel.isInstance || shutter == nil else { continue }
                if attribute.range(of: "Strobe", options: .caseInsensitive) != nil {
                    shutter = physical > 0 ? .strobe(hz: physical) : .open
                } else {
                    let label = (fn.set(at: raw)?.name ?? "") + " " + fn.name
                    shutter = label.range(of: "close", options: .caseInsensitive) != nil ? .closed : .open
                }
                continue
            }
            if let wheel = fn.wheel, isColorWheel(attribute) {
                if let slot = fn.set(at: raw)?.wheelSlotIndex, let slots = layout.wheels[wheel], slot <= slots.count,
                   let cie = slots[slot - 1].color {
                    wheelColors.append(rgb(cie))
                }
                continue
            }
            guard let key = canonical(attribute) else { continue }
            var v = physical
            if key == "dimmer" || key.hasPrefix("add.") || key.hasPrefix("sub.") {
                let scale = max(abs(fn.physicalFrom), abs(fn.physicalTo))
                v = scale > 1.0001 ? physical / scale : physical
                v = min(max(v, 0), 1)
            }
            if channel.isInstance {
                instanceSum[key, default: (0, 0)].sum += v
                instanceSum[key, default: (0, 0)].count += 1
            } else if main[key] == nil {
                main[key] = v
            }
        }
        guard anyRead else { return nil }
        for (key, s) in instanceSum where main[key] == nil && s.count > 0 { main[key] = s.sum / Double(s.count) }

        var state = FixtureLiveState()
        state.pan = main["pan"]
        state.tilt = main["tilt"]
        state.beamAngle = main["zoom"].map { max($0, 0.1) }
        state.shutter = shutter ?? .open
        var intensity = main["dimmer"] ?? 1
        var color: SIMD3<Double>?

        let additive = ["add.r", "add.g", "add.b", "add.w", "add.a"].contains { main[$0] != nil }
        if additive {
            let w = main["add.w"] ?? 0, a = main["add.a"] ?? 0
            var c = SIMD3(main["add.r"] ?? 0, main["add.g"] ?? 0, main["add.b"] ?? 0) + SIMD3(w, w, w) + SIMD3(a, a * 0.6, 0)
            let peak = max(c.x, c.y, c.z)
            intensity *= min(peak, 1)
            if peak > 0 { c /= peak } else { c = SIMD3(1, 1, 1) }
            color = c
        }
        if ["sub.c", "sub.m", "sub.y"].contains(where: { main[$0] != nil }) {
            let f = SIMD3(1 - (main["sub.c"] ?? 0), 1 - (main["sub.m"] ?? 0), 1 - (main["sub.y"] ?? 0))
            color = (color ?? SIMD3(1, 1, 1)) * f
        }
        for w in wheelColors { color = (color ?? SIMD3(1, 1, 1)) * w }
        if var c = color {
            // Keep hue in the colour and brightness in the intensity.
            let peak = max(c.x, c.y, c.z)
            if peak > 1e-6 { c /= peak } else { intensity = 0; c = SIMD3(1, 1, 1) }
            color = c
            if !additive { intensity *= min(peak, 1) }
        }
        state.color = color
        state.intensity = min(max(intensity, 0), 1)
        return state
    }

    /// The channel's raw value in its own resolution, or nil when a byte cannot be read.
    static func value(of channel: DMXModeLayout.Channel, addresses: [Int: DMXAddress], levels: Levels) -> Int? {
        guard let base = addresses[channel.dmxBreak], !channel.offsets.isEmpty else { return nil }
        var v = 0
        for offset in channel.offsets.prefix(4) {
            guard let a = DMXAddress(absolute: base.absolute + offset - 1), let byte = levels(a.universe, a.address) else { return nil }
            v = v << 8 | Int(byte)
        }
        return v
    }

    static func isColorWheel(_ attribute: String) -> Bool {
        guard attribute.hasPrefix("Color"), attribute.count > 5 else { return false }
        return attribute.dropFirst(5).first?.isNumber == true
    }

    /// GDTF attribute names (1.0 and 1.1+ spellings) → evaluator keys.
    static func canonical(_ attribute: String) -> String? {
        switch attribute {
        case "Dimmer": "dimmer"
        case "Pan": "pan"
        case "Tilt": "tilt"
        case "Zoom": "zoom"
        case "ColorAdd_R", "ColorRGB_Red": "add.r"
        case "ColorAdd_G", "ColorRGB_Green": "add.g"
        case "ColorAdd_B", "ColorRGB_Blue": "add.b"
        case "ColorAdd_W", "ColorRGB_White": "add.w"
        case "ColorAdd_A", "ColorRGB_Amber": "add.a"
        case "ColorSub_C", "ColorRGB_Cyan": "sub.c"
        case "ColorSub_M", "ColorRGB_Magenta": "sub.m"
        case "ColorSub_Y", "ColorRGB_Yellow": "sub.y"
        default: nil
        }
    }

    /// CIE xyY → RGB (sRGB primaries, linear), brightest component 1.
    static func rgb(_ c: CIEColor) -> SIMD3<Double> {
        guard c.y > 1e-6 else { return SIMD3(1, 1, 1) }
        let X = c.x / c.y, Z = (1 - c.x - c.y) / c.y
        let r = max(3.2406 * X - 1.5372 - 0.4986 * Z, 0)
        let g = max(-0.9689 * X + 1.8758 + 0.0415 * Z, 0)
        let b = max(0.0557 * X - 0.2040 + 1.0570 * Z, 0)
        let m = max(r, g, b, 1e-6)
        return SIMD3(r / m, g / m, b / m)
    }
}
