import Foundation
import simd
import VisionStageCore

/// Group-code/value output for ASCII DXF (I-05). One buffer per section or block, so blocks can be
/// written while the model space is being written and joined at the end.
struct DXFTagWriter {
    private(set) var text = ""

    init(reserving capacity: Int = 0) { text.reserveCapacity(capacity) }

    /// One pair: the code right-aligned to three columns (as AutoCAD writes it), then the value.
    mutating func tag(_ code: Int, _ value: String) {
        if code < 10 { text += "  " } else if code < 100 { text += " " }
        text += String(code)
        text += "\n"
        text += value
        text += "\n"
    }

    mutating func tag(_ code: Int, _ value: Int) { tag(code, String(value)) }
    mutating func tag(_ code: Int, _ value: Double) { tag(code, DXFNumber.format(value)) }

    /// A point at `code`, `code + 10`, `code + 20`.
    mutating func point(_ code: Int, _ p: SIMD3<Double>) {
        tag(code, p.x); tag(code + 10, p.y); tag(code + 20, p.z)
    }

    mutating func point(_ code: Int, _ p: SIMD2<Double>) {
        tag(code, p.x); tag(code + 10, p.y)
    }

    /// An extrusion direction (210/220/230); nothing for the default +Z.
    mutating func extrusion(_ n: SIMD3<Double>) {
        guard !DXFGeometry.isDefaultExtrusion(n) else { return }
        point(210, n)
    }

    mutating func append(_ other: DXFTagWriter) { text += other.text }
}

enum DXFNumber {
    /// The shortest representation that reads back to the same double (as ezdxf writes it).
    /// Non-finite values become 0 (callers report them); negative zero is written as 0.
    static func format(_ v: Double) -> String {
        guard v.isFinite else { return "0.0" }
        if v == 0 { return "0.0" }
        return "\(v)"
    }
}

enum DXFString {
    /// A single-line value: control characters (CR, LF, tab …) become spaces.
    static func line(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
    }

    /// TEXT/ATTRIB content: one line; `%%` sequences are escaped so they read back literally.
    static func text(_ s: String) -> String {
        let flat = line(s.replacingOccurrences(of: "\r\n", with: " "))
        return flat.contains("%%") ? flat.replacingOccurrences(of: "%", with: "%%%") : flat
    }

    /// MTEXT content: backslash and braces escaped, line breaks as `\P`.
    static func mtext(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "\\": out += "\\\\"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "\n", "\r\n", "\r": out += "\\P"
            default:
                if c.unicodeScalars.contains(where: { $0.value < 0x20 }) { out += " " } else { out.append(c) }
            }
        }
        return out
    }

    /// MTEXT content split into chunks of at most 250 characters (codes 3 … 3, 1), never inside
    /// an escape sequence, and never with a space at a chunk edge (readers trim values).
    static func chunks(_ s: String, size: Int = 250) -> [String] {
        // Pieces: single characters, or an escape (backslash + next character).
        var pieces: [String] = []
        var chars = Array(s)[...]
        while let c = chars.first {
            chars = chars.dropFirst()
            if c == "\\", let next = chars.first {
                pieces.append(String(c) + String(next)); chars = chars.dropFirst()
            } else {
                pieces.append(String(c))
            }
        }
        var result: [String] = []
        var i = 0
        while i < pieces.count {
            var j = i, count = 0
            while j < pieces.count, count + pieces[j].count <= size { count += pieces[j].count; j += 1 }
            if j == i { j = i + 1 }
            if j < pieces.count {
                var k = j
                while k > i + 1, pieces[k - 1] == " " || pieces[k] == " " { k -= 1 }
                if k > i + 1 || (pieces[k - 1] != " " && pieces[k] != " ") { j = k }
            }
            result.append(pieces[i..<j].joined())
            i = j
        }
        return result.isEmpty ? [""] : result
    }

    /// A symbol-table name (layer, block): characters AutoCAD forbids become `_`, and the name
    /// is trimmed. Empty names become `fallback`.
    static func tableName(_ s: String, fallback: String) -> String {
        let forbidden: Set<Character> = ["<", ">", "/", "\\", "\"", ":", ";", "?", "*", "|", "=", "`", ","]
        var out = String(line(s).map { forbidden.contains($0) ? "_" : $0 })
        out = out.trimmingCharacters(in: .whitespaces)
        if out.count > 255 { out = String(out.prefix(255)) }
        return out.isEmpty ? fallback : out
    }
}

/// Handles: hexadecimal, unique, never 0. Handles kept from an import (`dxf.handle`) are
/// reserved up front, so new handles never collide with them.
struct DXFHandleAllocator {
    private var reserved = Set<UInt64>()
    private var used = Set<UInt64>()
    private var next: UInt64 = 1
    private(set) var maximum: UInt64 = 0

    static func parse(_ s: String?) -> UInt64? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.count <= 16,
              let v = UInt64(s, radix: 16), v != 0 else { return nil }
        return v
    }

    static func string(_ v: UInt64) -> String { String(v, radix: 16, uppercase: true) }

    /// Marks a handle from the source file as taken by someone (so ``fresh()`` skips it).
    mutating func reserve(_ s: String?) {
        if let v = Self.parse(s) { reserved.insert(v) }
    }

    /// The handle `s` if it is valid and not used yet, else nil.
    mutating func claim(_ s: String?) -> String? {
        guard let v = Self.parse(s), !used.contains(v) else { return nil }
        used.insert(v)
        maximum = max(maximum, v)
        return Self.string(v)
    }

    /// `s` if it can be claimed, else a new handle.
    mutating func claimOrFresh(_ s: String?) -> String { claim(s) ?? fresh() }

    mutating func fresh() -> String {
        while reserved.contains(next) || used.contains(next) { next += 1 }
        let v = next
        used.insert(v)
        next += 1
        maximum = max(maximum, v)
        return Self.string(v)
    }

    /// `$HANDSEED`: larger than every handle in the file.
    var seed: String { Self.string(maximum + 1) }
}

/// Document colours (linear light) to DXF colours (sRGB true colour plus the nearest ACI).
struct DXFColourOut: Equatable {
    var aci: Int
    var rgb: Int

    init(_ c: StageColor) {
        func encode(_ v: Double) -> Int {
            let x = min(max(v.isFinite ? v : 0, 0), 1)
            let s = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
            return Int((s * 255).rounded())
        }
        rgb = (encode(c.red) << 16) | (encode(c.green) << 8) | encode(c.blue)
        aci = Self.nearestACI(rgb)
    }

    static func nearestACI(_ rgb: Int) -> Int {
        let r = (rgb >> 16) & 0xFF, g = (rgb >> 8) & 0xFF, b = rgb & 0xFF
        var best = 7, bestDistance = Int.max
        for i in 1...255 {
            let p = DXFColourTable.palette[i]
            let dr = r - (p >> 16) & 0xFF, dg = g - (p >> 8) & 0xFF, db = b - p & 0xFF
            let d = dr * dr + dg * dg + db * db
            if d < bestDistance { bestDistance = d; best = i }
        }
        return best
    }
}
