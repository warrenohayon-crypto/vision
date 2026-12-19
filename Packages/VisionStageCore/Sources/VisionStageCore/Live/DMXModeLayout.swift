import Foundation

/// The DMX channels of one fixture mode, with the channel functions live input needs (card L2-01).
///
/// Read at run time from the GDTF file the document keeps (`GDTFDMXLayoutReader` in the
/// interchange package), or made from a default profile for catalog fixtures with a channel count
/// (`VisionStageDMX`). Not part of the saved document: `GDTFModeDetails` keeps only footprints, and
/// adding fields there would change the `.vstage` format.
///
/// **Units.** Channel values are integers in the channel's own resolution: 0...255 for an 8-bit
/// channel, 0...65535 for 16-bit (coarse byte first). `physicalFrom`/`physicalTo` are GDTF physical
/// values: degrees for Pan, Tilt and Zoom, 0...1 for Dimmer and colour mixing, Hz for strobe.
public struct DMXModeLayout: Sendable, Equatable {
    public var modeName: String
    public var channels: [Channel]
    /// Colour wheel slots by wheel name (`Color1` …), for wheel channel functions.
    public var wheels: [String: [WheelSlot]]

    public init(modeName: String, channels: [Channel], wheels: [String: [WheelSlot]] = [:]) {
        self.modeName = modeName; self.channels = channels; self.wheels = wheels
    }

    public struct Channel: Sendable, Equatable {
        /// GDTF break, from 1 (the patch uses breaks from 0: see `PatchFootprints`).
        public var dmxBreak: Int
        /// DMX offsets within the break, from 1; coarse first. Empty for a virtual channel.
        public var offsets: [Int]
        /// The geometry the channel controls (for a `GeometryReference` instance, the reference's name).
        public var geometry: String
        /// True when the channel belongs to one instance of a repeated geometry (a pixel of a batten).
        public var isInstance: Bool
        /// The logical channel's attribute (`Dimmer`, `Pan`, `ColorAdd_R`, `Shutter1` …).
        public var attribute: String
        /// Functions in DMX order; each runs from its `dmxFrom` to the next one's.
        public var functions: [Function]

        public init(dmxBreak: Int, offsets: [Int], geometry: String = "", isInstance: Bool = false,
                    attribute: String, functions: [Function]) {
            self.dmxBreak = dmxBreak; self.offsets = offsets; self.geometry = geometry; self.isInstance = isInstance
            self.attribute = attribute; self.functions = functions
        }

        /// Bytes per value (1 = 8-bit, 2 = 16-bit …).
        public var resolution: Int { max(1, offsets.count) }
        /// The largest value at this resolution.
        public var maxValue: Int { (1 << (8 * min(resolution, 4))) - 1 }

        /// The function in effect at `value` (the last one whose `dmxFrom` is at or below it).
        public func function(at value: Int) -> Function? {
            var found: Function?
            for f in functions where f.dmxFrom <= value { found = f }
            return found ?? functions.first
        }

        /// The DMX value where the function after `function` starts, or one past the maximum.
        public func end(of function: Function) -> Int {
            functions.lazy.map(\.dmxFrom).filter { $0 > function.dmxFrom }.min() ?? maxValue + 1
        }
    }

    public struct Function: Sendable, Equatable {
        public var name: String
        /// The function's attribute (may differ from the logical channel's, e.g. `Shutter1Strobe`).
        public var attribute: String
        /// In the channel's resolution.
        public var dmxFrom: Int
        public var physicalFrom: Double
        public var physicalTo: Double
        /// For wheel functions (`Color1` …).
        public var wheel: String?
        public var sets: [ChannelSet]

        public init(name: String = "", attribute: String, dmxFrom: Int, physicalFrom: Double = 0, physicalTo: Double = 1,
                    wheel: String? = nil, sets: [ChannelSet] = []) {
            self.name = name; self.attribute = attribute; self.dmxFrom = dmxFrom
            self.physicalFrom = physicalFrom; self.physicalTo = physicalTo; self.wheel = wheel; self.sets = sets
        }

        /// The set in effect at `value` (the last one whose `dmxFrom` is at or below it).
        public func set(at value: Int) -> ChannelSet? {
            var found: ChannelSet?
            for s in sets where s.dmxFrom <= value { found = s }
            return found
        }
    }

    public struct ChannelSet: Sendable, Equatable {
        public var name: String
        public var dmxFrom: Int
        /// 1-based slot of the function's wheel.
        public var wheelSlotIndex: Int?

        public init(name: String, dmxFrom: Int, wheelSlotIndex: Int? = nil) {
            self.name = name; self.dmxFrom = dmxFrom; self.wheelSlotIndex = wheelSlotIndex
        }
    }

    public struct WheelSlot: Sendable, Equatable {
        public var name: String
        public var color: CIEColor?
        public init(name: String, color: CIEColor? = nil) { self.name = name; self.color = color }
    }

    /// The highest offset used per GDTF break.
    public var footprints: [Int: Int] {
        var out: [Int: Int] = [:]
        for c in channels { if let m = c.offsets.max() { out[c.dmxBreak] = max(out[c.dmxBreak] ?? 0, m) } }
        return out
    }
}

/// GDTF `DMXValue` text: `"value/bytes"` (GDTF 1.1+, e.g. `128/1`, `32768/2`) or a plain number
/// (GDTF 1.0, read as 8-bit). Converted to a channel of `resolution` bytes by shifting whole bytes,
/// as GDTF does (`1/1` on a 16-bit channel is 256).
public enum DMXValueText {
    public static func parse(_ text: String?, resolution: Int) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let parts = text.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let value = Int(parts[0]), value >= 0 else { return nil }
        var bytes = 1
        if parts.count == 2 {
            guard let b = Int(parts[1]), (1...4).contains(b) else { return nil }
            bytes = b
        }
        let target = min(max(resolution, 1), 4)
        if bytes == target { return value }
        if bytes < target { return value << (8 * (target - bytes)) }
        return value >> (8 * (bytes - target))
    }
}
