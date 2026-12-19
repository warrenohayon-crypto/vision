import Foundation

/// sACN (ANSI E1.31) data packets.
///
/// Layout (offsets in bytes; from R-07 §2.1, which took it from the `sacn` crate and `libe131`
/// because the ANSI text could not be fetched — **UNVERIFIED against the standard**; the parser
/// and builder here agree with each other and with the R-07 spike's sender):
///
/// | Offset | Field |
/// |---|---|
/// | 0 | preamble size 0x0010, post-amble size 0x0000 |
/// | 4 | ACN packet identifier `"ASC-E1.17\0\0\0"` |
/// | 16 | root flags (0x7) + length |
/// | 18 | root vector, 0x00000004 = data (0x00000008 = extended: sync, discovery) |
/// | 22 | CID (16 bytes) |
/// | 38 | framing flags + length; 40 framing vector 0x00000002 |
/// | 44 | source name, 64 bytes UTF-8, NUL terminated |
/// | 108 | priority (0...200, default 100); 109 sync address; 111 sequence; 112 options |
/// | 113 | universe (big-endian, 1...63999) |
/// | 115 | DMP flags + length; 117 vector 0x02; 118 address/data type 0xa1 |
/// | 119 | first property address 0x0000; 121 address increment 0x0001 |
/// | 123 | property value count (start code + slots, 1...513) |
/// | 125 | start code; 126... slots |
public enum SACN {
    public static let port: UInt16 = 5568
    public static let validUniverses = 1...63_999
    public static let headerLength = 126
    static let acnIdentifier: [UInt8] = Array("ASC-E1.17".utf8) + [0, 0, 0]

    /// Option bits (offset 112).
    public static let optionPreview: UInt8 = 0x80
    public static let optionTerminated: UInt8 = 0x40
    public static let optionForceSync: UInt8 = 0x20

    public enum ParseError: Error, Equatable, Sendable {
        case tooShort
        case notACN
        case notDataPacket(rootVector: UInt32)
        case badFraming
        case badDMP
        case badLength
        case badUniverse(Int)
    }

    /// The multicast group of a universe: 239.255.<high byte>.<low byte>.
    public static func multicastAddress(universe: Int) -> String {
        "239.255.\((universe >> 8) & 0xff).\(universe & 0xff)"
    }

    /// Parses a datagram into a frame. Extended packets (synchronisation, universe discovery) are
    /// reported as `notDataPacket` and should simply be skipped.
    public static func parse(_ p: UnsafeRawBufferPointer, sourceAddress: String? = nil) -> Result<DMXFrame, ParseError> {
        let n = p.count
        guard n >= headerLength else { return .failure(.tooShort) }
        func u16(_ o: Int) -> Int { Int(p[o]) << 8 | Int(p[o + 1]) }
        func u32(_ o: Int) -> UInt32 { UInt32(p[o]) << 24 | UInt32(p[o + 1]) << 16 | UInt32(p[o + 2]) << 8 | UInt32(p[o + 3]) }
        guard u16(0) == 0x0010, u16(2) == 0 else { return .failure(.notACN) }
        for i in 0..<12 where p[4 + i] != acnIdentifier[i] { return .failure(.notACN) }
        let rootVector = u32(18)
        guard rootVector == 4 else { return .failure(.notDataPacket(rootVector: rootVector)) }
        // Flags+length words: high nibble 0x7, length = bytes from that word to the end of the PDU.
        guard p[16] >> 4 == 0x7, u16(16) & 0x0fff == n - 16 else { return .failure(.badLength) }
        guard p[38] >> 4 == 0x7, u16(38) & 0x0fff == n - 38, u32(40) == 2 else { return .failure(.badFraming) }
        guard p[115] >> 4 == 0x7, u16(115) & 0x0fff == n - 115 else { return .failure(.badLength) }
        guard p[117] == 0x02, p[118] == 0xa1, u16(119) == 0, u16(121) == 1 else { return .failure(.badDMP) }
        let count = u16(123)
        guard (1...513).contains(count), 125 + count == n else { return .failure(.badLength) }
        let universe = u16(113)
        guard validUniverses.contains(universe) else { return .failure(.badUniverse(universe)) }

        var cidBytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { cidBytes[i] = p[22 + i] }
        let cid = cidBytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
        var nameEnd = 44
        while nameEnd < 108, p[nameEnd] != 0 { nameEnd += 1 }
        let name = String(decoding: UnsafeRawBufferPointer(rebasing: p[44..<nameEnd]), as: UTF8.self)
        let options = p[112]
        return .success(DMXFrame(
            source: .sACN(cid: cid), sourceName: name.isEmpty ? cid.uuidString : name, sourceAddress: sourceAddress,
            universe: universe, priority: min(p[108], 200), sequence: p[111], startCode: p[125],
            slots: Array(UnsafeRawBufferPointer(rebasing: p[126..<n])),
            isPreview: options & optionPreview != 0, isTerminated: options & optionTerminated != 0))
    }

    public static func parse(_ bytes: [UInt8], sourceAddress: String? = nil) -> Result<DMXFrame, ParseError> {
        bytes.withUnsafeBytes { parse($0, sourceAddress: sourceAddress) }
    }

    /// Builds a data packet (for the test sender and the tests).
    public static func dataPacket(universe: Int, slots: [UInt8], cid: UUID, sourceName: String, priority: UInt8 = 100,
                                  sequence: UInt8, options: UInt8 = 0, startCode: UInt8 = 0) -> [UInt8] {
        let data = Array(slots.prefix(512))
        let count = data.count + 1
        let total = 125 + count
        var p = [UInt8](repeating: 0, count: total)
        p[1] = 0x10
        p.replaceSubrange(4..<16, with: acnIdentifier)
        func put16(_ o: Int, _ v: Int) { p[o] = UInt8((v >> 8) & 0xff); p[o + 1] = UInt8(v & 0xff) }
        put16(16, 0x7000 | (total - 16))
        p[21] = 4
        withUnsafeBytes(of: cid.uuid) { for i in 0..<16 { p[22 + i] = $0[i] } }
        put16(38, 0x7000 | (total - 38))
        p[43] = 2
        let name = Array(sourceName.utf8.prefix(63))
        p.replaceSubrange(44..<(44 + name.count), with: name)
        p[108] = priority
        p[111] = sequence
        p[112] = options
        put16(113, universe)
        put16(115, 0x7000 | (total - 115))
        p[117] = 0x02; p[118] = 0xa1
        put16(121, 1)
        put16(123, count)
        p[125] = startCode
        p.replaceSubrange(126..<total, with: data)
        return p
    }
}
