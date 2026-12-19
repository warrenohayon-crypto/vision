import Foundation

/// One group-code/value pair. The value is a byte range in ``DXFTokens/buffer``.
struct DXFPair {
    var code: Int32
    var start: Int32
    var end: Int32
}

/// A DXF file split into group-code/value pairs, without decoding values up front.
///
/// ASCII DXF is read in place: values are byte ranges and numbers are parsed on demand.
/// Binary DXF is transcoded into the same layout, so everything after the tokenizer handles both.
final class DXFTokens {
    /// File bytes plus a trailing NUL.
    let buffer: UnsafeMutableBufferPointer<UInt8>
    private(set) var pairs: [DXFPair]
    /// Why reading stopped before the end, if it did (a damaged or truncated file).
    let stopReason: String?
    let isBinary: Bool
    /// Values that were not usable numbers ("nan", "inf", "1e400", or an integer past the Int32
    /// range), by their start offset: read as 0 (or clamped) so the importer can report them.
    private(set) var unusableNumbers = Set<Int32>()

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
        let v = DXFTokens.parseDouble(buffer.baseAddress!, Int(p.start), Int(p.end))
        if v.isFinite {
            if v == 0, Self.startsWithLetter(buffer.baseAddress!, Int(p.start), Int(p.end)) { unusableNumbers.insert(p.start) }
            return v
        }
        unusableNumbers.insert(p.start)
        return 0
    }

    private static let powersOfTen: [Double] = (0...22).map { pow(10, Double($0)) }

    /// Parses a decimal number without the C locale (a decimal-comma locale cannot change it).
    /// Exact fast path when the digits fit in 2^53 and the power of ten is at most 22 (both
    /// operands exact, one correctly rounded operation); otherwise Swift's `Double(String)`.
    /// "nan", "inf", "-infinity" or other text where a number belongs (parsed as 0).
    static func startsWithLetter(_ b: UnsafeMutablePointer<UInt8>, _ start: Int, _ end: Int) -> Bool {
        var j = start
        while j < end, b[j] == 32 || b[j] == 9 { j += 1 }
        if j < end, b[j] == 45 || b[j] == 43 { j += 1 }
        return j < end && (b[j] | 0x20) >= 97 && (b[j] | 0x20) <= 122
    }

    static func parseDouble(_ b: UnsafeMutablePointer<UInt8>, _ start: Int, _ end: Int) -> Double {
        var j = start
        while j < end, b[j] == 32 || b[j] == 9 { j += 1 }
        let numberStart = j
        var negative = false
        if j < end, b[j] == 45 || b[j] == 43 { negative = b[j] == 45; j += 1 }
        var mantissa: UInt64 = 0
        var significant = 0
        var exponent = 0
        var sawDigit = false
        var inexact = false
        while j < end, b[j] >= 48, b[j] <= 57 {
            sawDigit = true
            if significant < 19 {
                mantissa = mantissa * 10 + UInt64(b[j] - 48)
                if mantissa != 0 { significant += 1 }
            } else {
                exponent += 1
                if b[j] != 48 { inexact = true }
            }
            j += 1
        }
        if j < end, b[j] == 46 {
            j += 1
            while j < end, b[j] >= 48, b[j] <= 57 {
                sawDigit = true
                if significant < 19 {
                    mantissa = mantissa * 10 + UInt64(b[j] - 48)
                    if mantissa != 0 { significant += 1 }
                    exponent -= 1
                } else if b[j] != 48 {
                    inexact = true
                }
                j += 1
            }
        }
        guard sawDigit else { return 0 }
        if j < end, b[j] == 101 || b[j] == 69 {
            var k = j + 1
            var expNegative = false
            if k < end, b[k] == 45 || b[k] == 43 { expNegative = b[k] == 45; k += 1 }
            var e = 0
            var any = false
            while k < end, b[k] >= 48, b[k] <= 57 { e = min(e * 10 + Int(b[k] - 48), 100_000); k += 1; any = true }
            if any { exponent += expNegative ? -e : e; j = k }
        }
        if !inexact, mantissa < (1 << 53), abs(exponent) <= 22 {
            let m = Double(mantissa)
            let v = exponent >= 0 ? m * powersOfTen[exponent] : m / powersOfTen[-exponent]
            return negative ? -v : v
        }
        let text = String(decoding: UnsafeBufferPointer(start: b + numberStart, count: j - numberStart), as: UTF8.self)
        return Double(text) ?? 0
    }

    @inline(__always) func int(_ p: DXFPair) -> Int {
        // Integers are written as integers, but some writers use "1.0"; fall back to the double parser.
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
        // Values are clamped to the Int32 range DXF integers have: "1e19" or a 20-digit number from
        // a damaged file trapped Int(Double), and Int.min broke `abs(i) - 1` (review-01 #2).
        if j < e, b[j] == 46 || b[j] == 101 || b[j] == 69 {
            let d = double(p).rounded()
            if abs(d) > Double(Int32.max) { unusableNumbers.insert(p.start) }
            return Int(min(max(d, Double(Int32.min)), Double(Int32.max)))
        }
        guard any else {
            if j < e, b[j] != 13, b[j] != 9 { unusableNumbers.insert(p.start) }   // "nan", "inf", text
            return 0
        }
        if v > Int(Int32.max) { unusableNumbers.insert(p.start) }
        return negative ? max(-v, Int(Int32.min)) : min(v, Int(Int32.max))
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
