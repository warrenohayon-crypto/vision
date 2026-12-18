import Foundation

/// One group-code/value pair. The value is a byte range in ``DXFTokens/buffer``.
struct DXFPair {
    var code: Int32
    var start: Int32
    var end: Int32
}

/// A DXF file split into group-code/value pairs, without decoding values up front.
///
/// ASCII DXF is read in place: values are byte ranges, numbers are parsed on demand with
/// `strtod` (the buffer ends in a NUL, and every value is followed by a line break, so `strtod`
/// stops at the right place). Binary DXF is transcoded into the same layout, so everything after
/// the tokenizer handles both.
final class DXFTokens {
    /// File bytes plus a trailing NUL.
    let buffer: UnsafeMutableBufferPointer<UInt8>
    private(set) var pairs: [DXFPair]
    /// Why reading stopped before the end, if it did (a damaged or truncated file).
    let stopReason: String?
    let isBinary: Bool

    private init(buffer: UnsafeMutableBufferPointer<UInt8>, pairs: [DXFPair], stopReason: String?, isBinary: Bool) {
        self.buffer = buffer; self.pairs = pairs; self.stopReason = stopReason; self.isBinary = isBinary
    }

    deinit { buffer.deallocate() }

    static let binarySentinel: [UInt8] = Array("AutoCAD Binary DXF\r\n".utf8) + [0x1A, 0x00]

    static func isBinary(_ data: Data) -> Bool {
        data.count >= binarySentinel.count && data.prefix(binarySentinel.count).elementsEqual(binarySentinel)
    }

    /// Splits `data` into pairs. Never throws: a damaged file yields the pairs before the damage
    /// and a ``stopReason``.
    static func tokenize(_ data: Data, progress: ((Double) throws -> Void)? = nil) throws -> DXFTokens {
        if isBinary(data) { return transcodeBinary(data) }
        let count = data.count
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count + 1)
        _ = data.copyBytes(to: buffer)
        buffer[count] = 0
        var pairs: [DXFPair] = []
        pairs.reserveCapacity(count / 12)
        var stop: String?
        guard let base = buffer.baseAddress else { return DXFTokens(buffer: buffer, pairs: [], stopReason: nil, isBinary: false) }

        var i = 0
        // UTF-8 byte-order mark.
        if count >= 3, base[0] == 0xEF, base[1] == 0xBB, base[2] == 0xBF { i = 3 }
        var line = 1
        var nextProgress = 1 << 20
        /// Returns the range of the line starting at `i` (without its terminator) and moves `i` past it.
        @inline(__always) func readLine() -> (Int, Int)? {
            guard i < count else { return nil }
            let s = i
            while i < count, base[i] != 10, base[i] != 13 { i += 1 }
            let e = i
            if i < count {
                if base[i] == 13, i + 1 < count, base[i + 1] == 10 { i += 2 } else { i += 1 }
            }
            line += 1
            return (s, e)
        }
        while true {
            if let progress, i > nextProgress {
                try progress(Double(i) / Double(count))
                nextProgress = i + (1 << 20)
            }
            guard let (cs, ce) = readLine() else { break }
            // Group code: optional spaces, optional sign, digits, optional spaces.
            var j = cs
            while j < ce, base[j] == 32 || base[j] == 9 { j += 1 }
            var negative = false
            if j < ce, base[j] == 45 { negative = true; j += 1 }
            var code = 0
            var digits = 0
            while j < ce, base[j] >= 48, base[j] <= 57, digits < 6 { code = code * 10 + Int(base[j] - 48); j += 1; digits += 1 }
            while j < ce, base[j] == 32 || base[j] == 9 { j += 1 }
            if digits == 0 || j != ce {
                if digits == 0 && j == ce { continue }   // a blank line between pairs
                stop = "line \(line - 1) should hold a group code but reads “\(String(decoding: UnsafeBufferPointer(start: base + cs, count: min(ce - cs, 40)), as: UTF8.self))”"
                break
            }
            if negative { code = -code }
            guard let (vs, ve) = readLine() else {
                stop = "the file ends after group code \(code) without its value"
                break
            }
            pairs.append(DXFPair(code: Int32(code), start: Int32(vs), end: Int32(ve)))
        }
        return DXFTokens(buffer: buffer, pairs: pairs, stopReason: stop, isBinary: false)
    }

    // MARK: Values

    @inline(__always) func double(_ p: DXFPair) -> Double {
        let ptr = UnsafeMutableRawPointer(buffer.baseAddress! + Int(p.start)).assumingMemoryBound(to: CChar.self)
        let v = strtod(ptr, nil)
        return v.isFinite ? v : 0
    }

    @inline(__always) func int(_ p: DXFPair) -> Int {
        // Integers are written as integers, but some writers use "1.0"; strtod handles both.
        var j = Int(p.start)
        let e = Int(p.end)
        let b = buffer.baseAddress!
        while j < e, b[j] == 32 { j += 1 }
        var negative = false
        if j < e, b[j] == 45 { negative = true; j += 1 } else if j < e, b[j] == 43 { j += 1 }
        var v = 0
        var any = false
        while j < e, b[j] >= 48, b[j] <= 57 {
            v = v &* 10 &+ Int(b[j] - 48); j += 1; any = true
            if v > Int(Int32.max) { break }
        }
        if j < e, b[j] == 46 || b[j] == 101 || b[j] == 69 { return Int(double(p).rounded()) }
        guard any else { return 0 }
        return negative ? -v : v
    }

    /// The value's bytes, without trailing spaces.
    @inline(__always) func bytes(_ p: DXFPair) -> UnsafeBufferPointer<UInt8> {
        let b = buffer.baseAddress!
        var e = Int(p.end)
        let s = Int(p.start)
        while e > s, b[e - 1] == 32 || b[e - 1] == 9 { e -= 1 }
        return UnsafeBufferPointer(start: b + s, count: e - s)
    }

    /// The value as ASCII text, trimmed (for keywords like entity types and header names).
    func keyword(_ p: DXFPair) -> String {
        let raw = bytes(p)
        var s = 0
        while s < raw.count, raw[s] == 32 || raw[s] == 9 { s += 1 }
        return String(decoding: UnsafeBufferPointer(rebasing: raw[s...]), as: UTF8.self)
    }

    /// Compares the trimmed value with an ASCII keyword without allocating.
    @inline(__always) func valueEquals(_ p: DXFPair, _ keyword: StaticString) -> Bool {
        let raw = bytes(p)
        var s = 0
        while s < raw.count, raw[s] == 32 { s += 1 }
        let n = keyword.utf8CodeUnitCount
        guard raw.count - s == n else { return false }
        let k = keyword.utf8Start
        for x in 0..<n where raw[s + x] != k[x] { return false }
        return true
    }

    // MARK: Binary DXF

    /// Transcodes binary DXF (R12 one-byte or R13+ two-byte group codes) into the ASCII layout.
    private static func transcodeBinary(_ data: Data) -> DXFTokens {
        let src = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(src.count * 2)
        var pairs: [DXFPair] = []
        var i = binarySentinel.count
        // R12 writes one-byte codes (255 escapes a two-byte code); R13+ writes two bytes. The
        // first pair is always 0/SECTION, so the byte after the sentinel tells them apart.
        let twoByteCodes = i + 1 < src.count && src[i] == 0 && src[i + 1] == 0
        var stop: String?

        func u16(_ at: Int) -> Int { Int(src[at]) | Int(src[at + 1]) << 8 }
        func appendValue(_ text: [UInt8], code: Int) {
            let start = out.count
            out += text
            pairs.append(DXFPair(code: Int32(code), start: Int32(start), end: Int32(out.count)))
            out.append(10)
        }

        loop: while i < src.count {
            var code: Int
            if twoByteCodes {
                guard i + 2 <= src.count else { stop = "the binary file ends inside a group code"; break }
                code = Int(Int16(bitPattern: UInt16(u16(i)))); i += 2
            } else {
                code = Int(src[i]); i += 1
                if code == 255 {
                    guard i + 2 <= src.count else { stop = "the binary file ends inside a group code"; break }
                    code = u16(i); i += 2
                }
            }
            switch DXFValueKind(code: code) {
            case .string:
                guard let end = src[i...].firstIndex(of: 0) else { stop = "the binary file ends inside a string"; break loop }
                appendValue(Array(src[i..<end]), code: code)
                i = end + 1
            case .double:
                guard i + 8 <= src.count else { stop = "the binary file ends inside a number"; break loop }
                var bits: UInt64 = 0
                for k in 0..<8 { bits |= UInt64(src[i + k]) << (8 * UInt64(k)) }
                i += 8
                appendValue(Array(String(format: "%.17g", Double(bitPattern: bits)).utf8), code: code)
            case .int16, .int32, .int64, .bool:
                let size: Int
                switch DXFValueKind(code: code) {
                case .int16: size = 2
                case .int32: size = 4
                case .int64: size = 8
                default: size = 1
                }
                guard i + size <= src.count else { stop = "the binary file ends inside a number"; break loop }
                var v: Int64 = 0
                for k in 0..<size { v |= Int64(src[i + k]) << (8 * Int64(k)) }
                // Sign-extend.
                let shift = Int64(64 - 8 * size)
                v = (v << shift) >> shift
                i += size
                appendValue(Array(String(v).utf8), code: code)
            case .binary:
                guard i < src.count else { stop = "the binary file ends inside binary data"; break loop }
                let n = Int(src[i]); i += 1
                guard i + n <= src.count else { stop = "the binary file ends inside binary data"; break loop }
                let hex = src[i..<(i + n)].flatMap { b -> [UInt8] in
                    let digits = Array("0123456789ABCDEF".utf8)
                    return [digits[Int(b >> 4)], digits[Int(b & 15)]]
                }
                i += n
                appendValue(hex, code: code)
            }
        }
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: out.count + 1)
        _ = buffer.initialize(from: out)
        buffer[out.count] = 0
        return DXFTokens(buffer: buffer, pairs: pairs, stopReason: stop, isBinary: true)
    }
}

/// The value type of a group code (DXF reference, "Group Code Value Types"). Only binary DXF
/// needs it; ASCII values are parsed by the reader as it needs them.
enum DXFValueKind {
    case string, double, int16, int32, int64, bool, binary

    init(code: Int) {
        switch code {
        case 0...9, 100, 102, 105, 300...309, 320...369, 390...399, 410...419, 430...439, 470...481, 999, 1000...1003, 1005...1009:
            self = .string
        case 10...59, 110...149, 210...239, 460...469, 1010...1059:
            self = .double
        case 60...79, 170...179, 270...289, 370...389, 400...409, 1060...1070:
            self = .int16
        case 90...99, 420...429, 440...459, 1071:
            self = .int32
        case 160...169:
            self = .int64
        case 290...299:
            self = .bool
        case 310...319, 1004:
            self = .binary
        default:
            self = .string
        }
    }
}
