import Foundation
import simd

/// One entity (or table/block record): a run of pairs starting at a code-0 pair, plus the
/// records it owns (VERTEX records of a POLYLINE, ATTRIB records of an INSERT).
struct DXFRecord {
    var type: String
    /// Pair indices, the code-0 pair included.
    var range: Range<Int>
    var children: [DXFRecord] = []
}

struct DXFLayerDef {
    var name: String
    var colour: DXFColour
    var isOff: Bool
    var isFrozen: Bool
    var isLocked: Bool
}

struct DXFBlockDef {
    var name: String
    var base: SIMD3<Double>
    var flags: Int
    var handle: String?
    var entities: [DXFRecord]

    var isAnonymous: Bool { name.hasPrefix("*") || flags & 1 != 0 }
    /// Model and paper space layouts are stored as blocks in R2000+.
    var isLayout: Bool {
        let upper = name.uppercased()
        return upper.hasPrefix("*MODEL_SPACE") || upper.hasPrefix("*PAPER_SPACE") || upper.hasPrefix("$MODEL_SPACE")
            || upper.hasPrefix("$PAPER_SPACE")
    }
    /// An external reference (Xref) or a block that only describes one.
    var isXref: Bool { flags & 4 != 0 || flags & 32 != 0 }
}

/// A DXF file read into sections. Values are decoded lazily through ``DXFTokens``.
final class DXFFile {
    let tokens: DXFTokens
    var version: String?
    var insUnits: Int?
    var measurement: Int?
    var codePage: String?
    var layers: [DXFLayerDef] = []
    var blocks: [DXFBlockDef] = []
    var entities: [DXFRecord] = []
    var sawEOF = false
    var sawEntitiesSection = false
    private var legacyEncoding: String.Encoding = .windowsCP1252

    init(tokens: DXFTokens) { self.tokens = tokens }

    var pairs: [DXFPair] { tokens.pairs }

    /// R2007 (AC1021) and later write UTF-8; older files use `$DWGCODEPAGE`.
    var isUnicodeVersion: Bool {
        guard let v = version, v.hasPrefix("AC"), let n = Int(v.dropFirst(2)) else { return false }
        return n >= 1021
    }

    // MARK: Reading

    static func read(_ tokens: DXFTokens, progress: ((Double) throws -> Void)? = nil) throws -> DXFFile {
        let file = DXFFile(tokens: tokens)
        let pairs = tokens.pairs
        var k = 0
        while k < pairs.count {
            let p = pairs[k]
            guard p.code == 0 else { k += 1; continue }
            if tokens.valueEquals(p, "EOF") { file.sawEOF = true; break }
            guard tokens.valueEquals(p, "SECTION") else { k += 1; continue }
            var name = ""
            if k + 1 < pairs.count, pairs[k + 1].code == 2 { name = tokens.keyword(pairs[k + 1]).uppercased(); k += 2 } else { k += 1 }
            // The section runs to ENDSEC (or the next SECTION/EOF in a damaged file).
            var end = k
            while end < pairs.count {
                let q = pairs[end]
                if q.code == 0, tokens.valueEquals(q, "ENDSEC") || tokens.valueEquals(q, "SECTION") || tokens.valueEquals(q, "EOF") { break }
                end += 1
            }
            switch name {
            case "HEADER": file.readHeader(k..<end)
            case "TABLES": file.readTables(k..<end)
            case "BLOCKS": file.readBlocks(k..<end)
            case "ENTITIES":
                file.sawEntitiesSection = true
                file.entities = file.group(file.records(in: k..<end))
            default: break
            }
            try progress?(Double(end) / Double(max(pairs.count, 1)))
            k = end
            if k < pairs.count, tokens.valueEquals(pairs[k], "ENDSEC") { k += 1 }
        }
        return file
    }

    /// Splits a pair range into records, each starting at a code-0 pair.
    func records(in range: Range<Int>) -> [(type: String, range: Range<Int>)] {
        var result: [(String, Range<Int>)] = []
        var start: Int?
        var type = ""
        for k in range where pairs[k].code == 0 {
            if let s = start { result.append((type, s..<k)) }
            start = k
            type = tokens.keyword(pairs[k]).uppercased()
        }
        if let s = start { result.append((type, s..<range.upperBound)) }
        return result
    }

    /// Attaches VERTEX records to their POLYLINE and ATTRIB records to their INSERT.
    func group(_ flat: [(type: String, range: Range<Int>)]) -> [DXFRecord] {
        var out: [DXFRecord] = []
        out.reserveCapacity(flat.count)
        var i = 0
        while i < flat.count {
            let (type, range) = flat[i]
            i += 1
            switch type {
            case "POLYLINE", "INSERT":
                var record = DXFRecord(type: type, range: range)
                let childType = type == "POLYLINE" ? "VERTEX" : "ATTRIB"
                while i < flat.count, flat[i].type == childType {
                    record.children.append(DXFRecord(type: childType, range: flat[i].range)); i += 1
                }
                if i < flat.count, flat[i].type == "SEQEND" { i += 1 }
                out.append(record)
            case "SEQEND", "VERTEX", "ATTRIB":
                continue   // stray (damaged file): ignored
            default:
                out.append(DXFRecord(type: type, range: range))
            }
        }
        return out
    }

    private func readHeader(_ range: Range<Int>) {
        var k = range.lowerBound
        while k < range.upperBound {
            let p = pairs[k]
            guard p.code == 9 else { k += 1; continue }
            let name = tokens.keyword(p).uppercased()
            k += 1
            guard k < range.upperBound, pairs[k].code != 9 else { continue }
            let value = pairs[k]
            switch name {
            case "$ACADVER": version = tokens.keyword(value).uppercased()
            case "$INSUNITS": insUnits = tokens.int(value)
            case "$MEASUREMENT": measurement = tokens.int(value)
            case "$DWGCODEPAGE": codePage = tokens.keyword(value).uppercased()
            default: break
            }
        }
        legacyEncoding = Self.encoding(forCodePage: codePage)
    }

    private func readTables(_ range: Range<Int>) {
        var seen = Set<String>()
        for (type, r) in records(in: range) where type == "LAYER" {
            let v = view(DXFRecord(type: type, range: r))
            let name = v.name(2) ?? ""
            guard !name.isEmpty, seen.insert(name.uppercased()).inserted else { continue }
            let aci = v.int(62) ?? 7
            let flags = v.int(70) ?? 0
            var colour = DXFColour(aci: abs(aci))
            if let rgb = v.int(420) { colour = .rgb(rgb & 0xFFFFFF) }
            layers.append(DXFLayerDef(name: name, colour: colour, isOff: aci < 0, isFrozen: flags & 1 != 0, isLocked: flags & 4 != 0))
        }
    }

    private func readBlocks(_ range: Range<Int>) {
        let flat = records(in: range)
        var i = 0
        while i < flat.count {
            guard flat[i].type == "BLOCK" else { i += 1; continue }
            let v = view(DXFRecord(type: "BLOCK", range: flat[i].range))
            let name = v.name(2) ?? v.name(3) ?? ""
            let base = v.point(10)
            let flags = v.int(70) ?? 0
            let handle = v.name(5)
            i += 1
            let bodyStart = i
            while i < flat.count, flat[i].type != "ENDBLK", flat[i].type != "BLOCK" { i += 1 }
            let body = group(Array(flat[bodyStart..<i]))
            if i < flat.count, flat[i].type == "ENDBLK" { i += 1 }
            guard !name.isEmpty else { continue }
            blocks.append(DXFBlockDef(name: name, base: base, flags: flags, handle: handle, entities: body))
        }
    }

    // MARK: Values

    func view(_ record: DXFRecord) -> DXFView { DXFView(file: self, range: record.range) }

    /// Decodes a string value: UTF-8 for R2007+, else UTF-8 if valid (many modern writers),
    /// else the drawing's code page; then `\U+XXXX` escapes.
    func string(_ p: DXFPair) -> String {
        let raw = tokens.bytes(p)
        var ascii = true
        for b in raw where b >= 0x80 { ascii = false; break }
        var s: String
        if ascii || isUnicodeVersion {
            s = String(decoding: raw, as: UTF8.self)
        } else if let utf8 = String(bytes: raw, encoding: .utf8) {
            s = utf8
        } else {
            s = String(bytes: raw, encoding: legacyEncoding) ?? String(decoding: raw, as: UTF8.self)
        }
        if s.contains("\\U+") || s.contains("\\u+") { s = DXFText.decodeUnicodeEscapes(s) }
        return s
    }

    static func encoding(forCodePage page: String?) -> String.Encoding {
        guard let page else { return .windowsCP1252 }
        func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }
        switch page.replacingOccurrences(of: "ANSI_", with: "").replacingOccurrences(of: "DOS", with: "") {
        case "1250": return .windowsCP1250
        case "1251": return .windowsCP1251
        case "1252": return .windowsCP1252
        case "1253": return .windowsCP1253
        case "1254": return .windowsCP1254
        case "1255": return cf(.windowsHebrew)
        case "1256": return cf(.windowsArabic)
        case "1257": return cf(.windowsBalticRim)
        case "1258": return cf(.windowsVietnamese)
        case "874": return cf(.dosThai)
        case "932": return .shiftJIS
        case "936": return cf(.GB_18030_2000)
        case "949": return cf(.dosKorean)
        case "950": return cf(.big5)
        default: return .isoLatin1
        }
    }
}

/// Typed access to one record's pairs.
struct DXFView {
    let file: DXFFile
    let range: Range<Int>

    var tokens: DXFTokens { file.tokens }
    var pairs: ArraySlice<DXFPair> { file.tokens.pairs[range] }

    /// The record up to (not including) an embedded object (code 101), which repeats codes.
    func truncatedAtEmbeddedObject() -> DXFView {
        for k in range where file.tokens.pairs[k].code == 101 { return DXFView(file: file, range: range.lowerBound..<k) }
        return self
    }

    func first(_ code: Int32) -> DXFPair? {
        for k in range.dropFirst() where file.tokens.pairs[k].code == code { return file.tokens.pairs[k] }
        return nil
    }

    func double(_ code: Int32) -> Double? { first(code).map(tokens.double) }
    func double(_ code: Int32, default d: Double) -> Double { double(code) ?? d }
    func int(_ code: Int32) -> Int? { first(code).map(tokens.int) }
    func string(_ code: Int32) -> String? { first(code).map(file.string) }
    /// A name (layer, block, handle): decoded and trimmed.
    func name(_ code: Int32) -> String? {
        guard let s = string(code)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }

    /// The point at `code`, `code + 10`, `code + 20` (missing coordinates are 0).
    func point(_ code: Int32) -> SIMD3<Double> {
        var x = 0.0, y = 0.0, z = 0.0
        var found = 0
        for k in range.dropFirst() {
            let p = file.tokens.pairs[k]
            if p.code == code { x = tokens.double(p); found |= 1 } else if p.code == code + 10 { y = tokens.double(p); found |= 2 } else if p.code == code + 20 { z = tokens.double(p); found |= 4 }
            if found == 7 { break }
        }
        return SIMD3(x, y, z)
    }

    func hasCode(_ code: Int32) -> Bool { first(code) != nil }

    /// The extrusion direction (210/220/230), default +Z.
    var extrusion: SIMD3<Double> {
        guard hasCode(210) || hasCode(220) || hasCode(230) else { return SIMD3(0, 0, 1) }
        // Scale by the largest component first, so 1.7e308 components don't overflow the length
        // to infinity (which normalised the direction to zero, then NaN). Not finite: default.
        var e = point(210)
        let largest = max(abs(e.x), abs(e.y), abs(e.z))
        guard largest.isFinite, largest > 0 else { return SIMD3(0, 0, 1) }
        e /= largest
        let l = simd_length(e)
        return l > 1e-12 ? e / l : SIMD3(0, 0, 1)
    }

    var handle: String? { name(5) }
    var layerName: String { name(8) ?? "0" }
    var isPaperSpace: Bool { (int(67) ?? 0) == 1 }
    var isInvisible: Bool { (int(60) ?? 0) == 1 }

    /// Entity colour: true colour (420) wins over ACI (62); nil-equivalents are BYLAYER/BYBLOCK.
    var colour: DXFColour {
        if let rgb = int(420) { return .rgb(rgb & 0xFFFFFF) }
        guard let aci = int(62) else { return .byLayer }
        return DXFColour(aci: aci)
    }
}

/// A DXF colour as written: BYLAYER, BYBLOCK, an ACI index or 24-bit RGB.
enum DXFColour: Hashable, Sendable {
    case byLayer
    case byBlock
    case aci(Int)
    case rgb(Int)

    init(aci: Int) {
        switch aci {
        case 0: self = .byBlock
        case 256: self = .byLayer
        case 1...255: self = .aci(aci)
        default: self = .byLayer
        }
    }

    /// The colour as 0xRRGGBB, or nil for BYLAYER/BYBLOCK.
    var rgb: Int? {
        switch self {
        case .byLayer, .byBlock: nil
        case .aci(let i): DXFColourTable.rgb(aci: i)
        case .rgb(let v): v
        }
    }

    /// A short stable key for IDs.
    var key: String {
        switch self {
        case .byLayer: "bylayer"
        case .byBlock: "byblock"
        case .aci(let i): "aci\(i)"
        case .rgb(let v): String(format: "rgb%06X", v)
        }
    }
}
