import Foundation

/// Art-Net 4 packets VisionStage needs as a receiving node: ArtDmx in, ArtPoll in, ArtPollReply out
/// (and ArtSync recognised). Field tables from the Art-Net 4 specification, Release V1.4, Document
/// Revision 1.4dp 23/10/2025 (art-net.org.uk/downloads/art-net.pdf), read for this card.
///
/// "Art-Net™ Designed by and Copyright Artistic Licence".
public enum ArtNet {
    public static let port: UInt16 = 0x1936   // 6454, source and destination
    public static let protocolVersion: UInt8 = 14
    static let id: [UInt8] = Array("Art-Net".utf8) + [0]

    public enum OpCode: UInt16, Sendable {
        case poll = 0x2000
        case pollReply = 0x2100
        case dmx = 0x5000
        case sync = 0x5200
    }

    /// A parsed Art-Net packet this node acts on.
    public enum Packet: Sendable, Equatable {
        case dmx(portAddress: UInt16, sequence: UInt8, physical: UInt8, data: [UInt8])
        /// `flags` bit 1: send an ArtPollReply whenever node conditions change; bit 5: targeted mode,
        /// with the inclusive Port-Address range in `target`.
        case poll(flags: UInt8, target: ClosedRange<UInt16>?)
        case sync
        /// Another node's reply (ignored), or any other OpCode.
        case other(opCode: UInt16)
    }

    public enum ParseError: Error, Equatable, Sendable {
        case notArtNet
        case tooShort
        case badLength
    }

    /// The OpCode of an Art-Net datagram (sent low byte first), or nil when it is not Art-Net.
    public static func opCode(_ p: UnsafeRawBufferPointer) -> UInt16? {
        guard p.count >= 10 else { return nil }
        for i in 0..<8 where p[i] != id[i] { return nil }
        return UInt16(p[8]) | UInt16(p[9]) << 8
    }

    public static func parse(_ p: UnsafeRawBufferPointer) -> Result<Packet, ParseError> {
        guard let op = opCode(p) else { return .failure(p.count >= 8 ? .notArtNet : .tooShort) }
        switch OpCode(rawValue: op) {
        case .dmx:
            // ID(8) OpCode(2) ProtVerHi ProtVerLo Sequence Physical SubUni Net LengthHi Length Data[Length]
            guard p.count >= 18 else { return .failure(.tooShort) }
            let length = Int(p[16]) << 8 | Int(p[17])
            guard (1...512).contains(length), p.count >= 18 + length else { return .failure(.badLength) }
            let portAddress = UInt16(p[15] & 0x7f) << 8 | UInt16(p[14])
            return .success(.dmx(portAddress: portAddress, sequence: p[12], physical: p[13],
                                 data: Array(UnsafeRawBufferPointer(rebasing: p[18..<(18 + length)]))))
        case .poll:
            // ID(8) OpCode(2) ProtVerHi ProtVerLo Flags DiagPriority TopHi TopLo BottomHi BottomLo …
            guard p.count >= 12 else { return .failure(.tooShort) }
            let flags = p.count > 12 ? p[12] : 0
            var target: ClosedRange<UInt16>?
            if flags & 0x20 != 0, p.count >= 18 {
                let top = UInt16(p[14]) << 8 | UInt16(p[15]), bottom = UInt16(p[16]) << 8 | UInt16(p[17])
                if bottom <= top { target = bottom...top }
            }
            return .success(.poll(flags: flags, target: target))
        case .sync:
            return .success(.sync)
        default:
            return .success(.other(opCode: op))
        }
    }

    public static func parse(_ bytes: [UInt8]) -> Result<Packet, ParseError> { bytes.withUnsafeBytes { parse($0) } }

    // MARK: Builders

    /// An ArtDmx packet (the test sender). Odd lengths are padded to even, as the spec asks.
    public static func dmxPacket(portAddress: UInt16, sequence: UInt8, physical: UInt8 = 0, data: [UInt8]) -> [UInt8] {
        var slots = Array(data.prefix(512))
        if slots.count % 2 == 1 { slots.append(0) }
        if slots.isEmpty { slots = [0, 0] }
        var p = id
        p += [UInt8(OpCode.dmx.rawValue & 0xff), UInt8(OpCode.dmx.rawValue >> 8), 0, protocolVersion, sequence, physical,
              UInt8(portAddress & 0xff), UInt8((portAddress >> 8) & 0x7f), UInt8(slots.count >> 8), UInt8(slots.count & 0xff)]
        return p + slots
    }

    /// An ArtPoll (the test sender and the tests).
    public static func pollPacket(flags: UInt8 = 0) -> [UInt8] {
        id + [UInt8(OpCode.poll.rawValue & 0xff), UInt8(OpCode.poll.rawValue >> 8), 0, protocolVersion, flags, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    }

    /// The node identity an ArtPollReply carries.
    public struct NodeInfo: Sendable, Equatable {
        public var ip: (UInt8, UInt8, UInt8, UInt8)
        public var shortName: String
        public var longName: String
        public var mac: [UInt8]

        public init(ip: (UInt8, UInt8, UInt8, UInt8), shortName: String = "VisionStage", longName: String = "VisionStage previz",
                    mac: [UInt8] = [0, 0, 0, 0, 0, 0]) {
            self.ip = ip; self.shortName = shortName; self.longName = longName; self.mac = mac
        }

        public static func == (a: NodeInfo, b: NodeInfo) -> Bool {
            a.ip == b.ip && a.shortName == b.shortName && a.longName == b.longName && a.mac == b.mac
        }
    }

    public static let pollReplyLength = 239
    /// Style code `StVisual` (Table 4): a visualiser.
    public static let styleVisual: UInt8 = 0x06

    /// The ArtPollReply packets announcing `portAddresses` as output ports (what a console reads to
    /// decide where to unicast ArtDmx). One reply holds up to four ports that share Net and Sub-Net;
    /// more need more replies, numbered by `BindIndex` from 1. With no ports, one reply with none.
    ///
    /// Byte offsets (Field numbers from the spec's ArtPollReply table): ID 0, OpCode 8, IP 10,
    /// Port 14, VersInfo 16, NetSwitch 18, SubSwitch 19, Oem 20, UbeaVersion 22, Status1 23,
    /// EstaMan 24, PortName 26 (18), LongName 44 (64), NodeReport 108 (64), NumPorts 172,
    /// PortTypes 174 (4), GoodInput 178 (4), GoodOutputA 182 (4), SwIn 186 (4), SwOut 190 (4),
    /// AcnPriority 194, SwMacro 195, SwRemote 196, Spare 197–199, Style 200, MAC 201 (6),
    /// BindIp 207 (4), BindIndex 211, Status2 212, GoodOutputB 213 (4), Status3 217,
    /// DefaultRespUID 218 (6), User 224, RefreshRate 226, BackgroundQueuePolicy 228, Filler 229 (10).
    public static func pollReplies(node: NodeInfo, portAddresses: [UInt16], receiving: Set<UInt16> = []) -> [[UInt8]] {
        let sorted = Array(Set(portAddresses.map { $0 & 0x7fff })).sorted()
        var groups: [[UInt16]] = []
        for pa in sorted {
            if var last = groups.last, last.count < 4, last[0] >> 4 == pa >> 4 {
                last.append(pa); groups[groups.count - 1] = last
            } else {
                groups.append([pa])
            }
        }
        if groups.isEmpty { groups = [[]] }
        return groups.enumerated().map { i, ports in
            pollReply(node: node, ports: ports, bindIndex: UInt8(min(i + 1, 255)), receiving: receiving)
        }
    }

    static func pollReply(node: NodeInfo, ports: [UInt16], bindIndex: UInt8, receiving: Set<UInt16>) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: pollReplyLength)
        p.replaceSubrange(0..<8, with: id)
        p[8] = UInt8(OpCode.pollReply.rawValue & 0xff); p[9] = UInt8(OpCode.pollReply.rawValue >> 8)
        p[10] = node.ip.0; p[11] = node.ip.1; p[12] = node.ip.2; p[13] = node.ip.3
        p[14] = UInt8(port & 0xff); p[15] = UInt8(port >> 8)               // low byte first
        p[16] = 0; p[17] = 1                                               // firmware 0.1
        if let first = ports.first {
            p[18] = UInt8((first >> 8) & 0x7f)                             // NetSwitch: bits 14-8
            p[19] = UInt8((first >> 4) & 0x0f)                             // SubSwitch: bits 7-4
        }
        p[20] = 0x00; p[21] = 0xff                                         // Oem: unassigned (see README)
        p[23] = 0xe0   // Status1: indicators normal (11), Port-Address set by network/software (10)
        func putText(_ s: String, at o: Int, size: Int) {
            let bytes = Array(s.utf8.prefix(size - 1))
            p.replaceSubrange(o..<(o + bytes.count), with: bytes)
        }
        putText(node.shortName, at: 26, size: 18)
        putText(node.longName, at: 44, size: 64)
        putText("#0001 [0000] \(node.shortName) ready", at: 108, size: 64)
        p[172] = 0; p[173] = UInt8(ports.count)
        for (i, pa) in ports.enumerated() {
            p[174 + i] = 0x80                                              // can output from Art-Net; DMX512
            p[182 + i] = receiving.contains(pa) ? 0x80 : 0x00              // GoodOutputA bit 7: data being output
            p[190 + i] = UInt8(pa & 0x0f)                                  // SwOut: bits 3-0
            p[213 + i] = 0xc0                                              // GoodOutputB: RDM disabled, continuous
        }
        p[200] = styleVisual
        for i in 0..<6 { p[201 + i] = i < node.mac.count ? node.mac[i] : 0 }
        p[207] = node.ip.0; p[208] = node.ip.1; p[209] = node.ip.2; p[210] = node.ip.3   // BindIp: the root node
        p[211] = bindIndex
        p[212] = 0x08                                                      // Status2 bit 3: 15-bit Port-Address
        return p
    }
}

/// How Art-Net Port-Addresses map to the patch's universes (which start at 1).
public enum ArtNetUniverseMapping: String, Sendable, Hashable, Codable, CaseIterable {
    /// Port-Address n is universe n. Port-Address 0 is deprecated in Art-Net 4 and is not used.
    case portAddressIsUniverse
    /// Port-Address 0 (0:0:0) is universe 1, as many consoles number them.
    case portAddressZeroIsUniverseOne

    public func universe(forPortAddress pa: UInt16) -> Int {
        switch self {
        case .portAddressIsUniverse: Int(pa)
        case .portAddressZeroIsUniverseOne: Int(pa) + 1
        }
    }

    public func portAddress(forUniverse u: Int) -> UInt16? {
        let pa = self == .portAddressIsUniverse ? u : u - 1
        guard (0...0x7fff).contains(pa), !(self == .portAddressIsUniverse && pa == 0) else { return nil }
        return UInt16(pa)
    }
}
