import Foundation

/// What live DMX input says one fixture is doing right now (card L2-01). Produced by the
/// `VisionStageDMX` package from the patch and the fixture's GDTF mode; drawn by the renderer as an
/// overlay on the designed look. It is never stored in the document and never goes through
/// `DocumentStore` (no undo entries, no dirty flag).
///
/// Every attribute is optional: `nil` means "the fixture's mode has no channel for it", and the
/// renderer keeps the designed value (beam angle, colour, aim).
public struct FixtureLiveState: Sendable, Equatable {
    /// Shutter state. `strobe` carries the flash rate in Hz.
    public enum Shutter: Sendable, Equatable {
        case open
        case closed
        case strobe(hz: Double)
    }

    /// Dimmer, 0...1 (1 when the mode has no dimmer channel and no colour mixing).
    public var intensity: Double
    /// Linear-ish RGB, each 0...1, from colour mixing or a colour wheel. `nil`: the designed colour.
    public var color: SIMD3<Double>?
    /// Degrees from the fixture's home position, as GDTF `Pan` (about the fixture's own Z axis).
    public var pan: Double?
    /// Degrees from home, as GDTF `Tilt` (about the yoke's X axis).
    public var tilt: Double?
    /// Full beam angle in degrees, from `Zoom`.
    public var beamAngle: Double?
    public var shutter: Shutter

    public init(intensity: Double = 1, color: SIMD3<Double>? = nil, pan: Double? = nil, tilt: Double? = nil,
                beamAngle: Double? = nil, shutter: Shutter = .open) {
        self.intensity = intensity; self.color = color; self.pan = pan; self.tilt = tilt
        self.beamAngle = beamAngle; self.shutter = shutter
    }

    /// The light output at `time` (seconds, any monotonic clock): the dimmer times the shutter. A
    /// strobe is drawn as a square wave with a 30 % duty cycle, so it reads as flashes at display rate.
    public func output(at time: Double) -> Double {
        switch shutter {
        case .open: return intensity
        case .closed: return 0
        case .strobe(let hz):
            guard hz > 0, hz.isFinite else { return intensity }
            let phase = (time * hz).truncatingRemainder(dividingBy: 1)
            return phase < 0.3 ? intensity : 0
        }
    }

    /// True while the output changes with time (the caller must keep redrawing).
    public var isAnimated: Bool {
        if case .strobe(let hz) = shutter, hz > 0, intensity > 0 { return true }
        return false
    }
}
