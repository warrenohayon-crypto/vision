import Foundation

/// The two DMX-over-IP protocols VisionStage listens to.
public enum DMXProtocol: String, Sendable, Hashable, Codable, CaseIterable {
    case sACN
    case artNet
}

/// Who sent a frame: an sACN CID, or an Art-Net sender's IP address plus its `Physical` port
/// (Art-Net 4: "different IP addresses (or different Physical ports on the same IP address)" are
/// different sources).
public struct DMXSourceID: Sendable, Hashable, Comparable {
    public var proto: DMXProtocol
    public var key: String

    public init(proto: DMXProtocol, key: String) { self.proto = proto; self.key = key }

    public static func sACN(cid: UUID) -> DMXSourceID { DMXSourceID(proto: .sACN, key: cid.uuidString) }
    public static func artNet(address: String, physical: UInt8) -> DMXSourceID {
        DMXSourceID(proto: .artNet, key: "\(address)#\(physical)")
    }

    public static func < (a: DMXSourceID, b: DMXSourceID) -> Bool { (a.proto.rawValue, a.key) < (b.proto.rawValue, b.key) }
}

/// One received universe of DMX data, protocol-neutral, ready for ``UniverseStore``.
public struct DMXFrame: Sendable, Equatable {
    public var source: DMXSourceID
    /// Display name: the sACN source name, or the Art-Net sender's address.
    public var sourceName: String
    /// The sender's IP address, when known (for the UI).
    public var sourceAddress: String?
    /// The patch universe (from 1), after the protocol's mapping.
    public var universe: Int
    /// sACN priority 0...200 (Art-Net frames carry ``UniverseStore/Configuration/artNetPriority``).
    public var priority: UInt8
    /// 0 when the sender does not sequence its packets.
    public var sequence: UInt8
    /// DMX start code: 0x00 levels, 0xDD per-address priority (sACN); others are ignored.
    public var startCode: UInt8
    /// The slots after the start code (up to 512).
    public var slots: [UInt8]
    /// sACN `Preview_Data` option: meant for visualisers and not for live output.
    public var isPreview: Bool
    /// sACN `Stream_Terminated` option: the source is going away.
    public var isTerminated: Bool

    public init(source: DMXSourceID, sourceName: String, sourceAddress: String? = nil, universe: Int, priority: UInt8 = 100,
                sequence: UInt8 = 0, startCode: UInt8 = 0, slots: [UInt8], isPreview: Bool = false, isTerminated: Bool = false) {
        self.source = source; self.sourceName = sourceName; self.sourceAddress = sourceAddress; self.universe = universe
        self.priority = priority; self.sequence = sequence; self.startCode = startCode; self.slots = slots
        self.isPreview = isPreview; self.isTerminated = isTerminated
    }
}
