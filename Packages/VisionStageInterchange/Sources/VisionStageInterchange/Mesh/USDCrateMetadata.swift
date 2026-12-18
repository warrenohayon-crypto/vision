import Foundation

/// Reads `metersPerUnit` and `upAxis` from a binary USD ("crate", `.usdc`) layer, because Model
/// I/O does not report units and most USDZ files hold a crate layer. I-06.
///
/// Only the parts needed are decoded: the table of contents, the TOKENS section and the FIELDS
/// section (LZ4-compressed, integer-coded token indices plus value reps), following OpenUSD's
/// `crateFile.cpp` for crate versions 0.4.0 and later. It does not walk specs: a crate's field
/// table is deduplicated per (name, value), and these two names are only used as layer metadata.
/// Returns nil when the layer cannot be decoded (older version, damaged file).
enum USDCrateMetadata {
    static func read(_ data: Data) -> USDLayerMetadata.Values? {
        let bytes = [UInt8](data)
        var reader = ByteReader(bytes: bytes)
        guard bytes.count >= 88, bytes.starts(with: Array("PXR-USDC".utf8)) else { return nil }
        let major = bytes[8], minor = bytes[9]
        guard major > 0 || minor >= 4 else { return nil }
        reader.offset = 16
        guard let tocOffset = reader.u64(), let tocStart = Int(exactly: tocOffset) else { return nil }
        reader.offset = tocStart
        guard let sectionCount = reader.u64(), sectionCount < 64 else { return nil }
        var sections: [String: (start: Int, size: Int)] = [:]
        for _ in 0..<sectionCount {
            guard let nameBytes = reader.bytes(16), let start = reader.u64(), let size = reader.u64() else { return nil }
            let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self)
            guard let start = Int(exactly: start), let size = Int(exactly: size) else { return nil }
            sections[name] = (start, size)
        }
        guard let tokensSection = sections["TOKENS"], let fieldsSection = sections["FIELDS"] else { return nil }

        // TOKENS: count, uncompressed size, compressed size, LZ4 data of NUL-terminated strings.
        reader.offset = tokensSection.start
        guard let tokenCount = reader.u64(), let rawSize = reader.u64(), let compressedSize = reader.u64(),
              rawSize < 256 * 1024 * 1024, let compressedCount = Int(exactly: compressedSize),
              let compressed = reader.bytes(compressedCount),
              let raw = FastCompression.decompress(compressed, expectedSize: Int(rawSize)) else { return nil }
        let tokens = raw.split(separator: 0, omittingEmptySubsequences: false).prefix(Int(clamping: tokenCount)).map {
            String(decoding: $0, as: UTF8.self)
        }

        // FIELDS: count, compressed token indices, compressed value reps.
        reader.offset = fieldsSection.start
        guard let fieldCount = reader.u64(), fieldCount < 10_000_000,
              let indices = reader.compressedInts(count: Int(fieldCount)),
              let repsSize = reader.u64(), let repsCount = Int(exactly: repsSize), let repsCompressed = reader.bytes(repsCount),
              let repsRaw = FastCompression.decompress(repsCompressed, expectedSize: Int(fieldCount) * 8) else { return nil }
        var reps = ByteReader(bytes: repsRaw)

        var values = USDLayerMetadata.Values(readable: true)
        for i in 0..<Int(fieldCount) {
            guard let rep = reps.u64() else { return nil }
            let tokenIndex = Int(indices[i])
            guard tokens.indices.contains(tokenIndex) else { continue }
            switch tokens[tokenIndex] {
            case "metersPerUnit" where values.metersPerUnit == nil:
                values.metersPerUnit = double(rep, in: bytes)
            case "upAxis" where values.upAxis == nil:
                if let t = token(rep), tokens.indices.contains(t) { values.upAxis = UpAxis(rawValue: tokens[t].lowercased()) }
            default:
                break
            }
        }
        return values
    }

    // ValueRep: bit 63 array, 62 inlined, 61 compressed, bits 48…55 type, low 48 bits payload.
    private static let typeDouble: UInt64 = 9, typeFloat: UInt64 = 8, typeToken: UInt64 = 11, typeInt: UInt64 = 3

    private static func double(_ rep: UInt64, in file: [UInt8]) -> Double? {
        guard rep >> 63 == 0 else { return nil }
        let type = (rep >> 48) & 0xFF
        let inlined = (rep >> 62) & 1 == 1
        let payload = rep & 0xFFFF_FFFF_FFFF
        switch (type, inlined) {
        case (typeDouble, true), (typeFloat, true):
            // Doubles that fit a float exactly are inlined as a float.
            return Double(Float(bitPattern: UInt32(truncatingIfNeeded: payload)))
        case (typeDouble, false):
            var r = ByteReader(bytes: file)
            r.offset = Int(payload)   // 48 bits: always fits
            return r.u64().map { Double(bitPattern: $0) }
        case (typeInt, true):
            return Double(Int32(truncatingIfNeeded: payload))
        default:
            return nil
        }
    }

    private static func token(_ rep: UInt64) -> Int? {
        guard rep >> 63 == 0, (rep >> 48) & 0xFF == typeToken, (rep >> 62) & 1 == 1 else { return nil }
        return Int(rep & 0xFFFF_FFFF)
    }
}

/// Little-endian reads with bounds checks.
private struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    mutating func bytes(_ n: Int) -> ArraySlice<UInt8>? {
        // File-controlled sizes and offsets: compare without overflowing.
        guard n >= 0, offset >= 0, offset <= bytes.count, n <= bytes.count - offset else { return nil }
        defer { offset += n }
        return bytes[offset..<offset + n]
    }

    mutating func u64() -> UInt64? {
        guard let b = bytes(8) else { return nil }
        return b.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// `_ReadCompressedInts<uint32_t>`: compressed size, then FastCompression data holding
    /// `Usd_IntegerCompression`'s encoding.
    mutating func compressedInts(count: Int) -> [UInt32]? {
        guard let size = u64(), let n = Int(exactly: size), let compressed = bytes(n) else { return nil }
        // Encoded size bound: 4 (common value) + 2 bits per int + up to 4 bytes per int.
        guard let encoded = FastCompression.decompress(compressed, expectedSize: nil, limit: 4 + (count * 2 + 7) / 8 + count * 4) else { return nil }
        return IntegerCoding.decode32(encoded, count: count)
    }
}

/// OpenUSD `Usd_IntegerCompression` decoding for 32-bit integers: a common delta, 2-bit codes
/// (common, int8, int16, int32 delta) packed four per byte, then the variable-size deltas.
enum IntegerCoding {
    static func decode32(_ data: [UInt8], count: Int) -> [UInt32]? {
        guard data.count >= 4 else { return nil }
        func i32(_ at: Int) -> Int32 { Int32(bitPattern: UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24) }
        let common = i32(0)
        let codesStart = 4
        var vints = codesStart + (count * 2 + 7) / 8
        guard vints <= data.count else { return nil }
        var prev: Int32 = 0
        var out: [UInt32] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let code = (data[codesStart + i / 4] >> (2 * (i % 4))) & 3
            let delta: Int32
            switch code {
            case 0: delta = common
            case 1:
                guard vints + 1 <= data.count else { return nil }
                delta = Int32(Int8(bitPattern: data[vints])); vints += 1
            case 2:
                guard vints + 2 <= data.count else { return nil }
                delta = Int32(Int16(bitPattern: UInt16(data[vints]) | UInt16(data[vints + 1]) << 8)); vints += 2
            default:
                guard vints + 4 <= data.count else { return nil }
                delta = i32(vints); vints += 4
            }
            prev = prev &+ delta
            out.append(UInt32(bitPattern: prev))
        }
        return out
    }
}

/// OpenUSD `TfFastCompression`: a chunk count byte, then one raw LZ4 block (count 0) or that
/// many chunks each preceded by its int32 size.
enum FastCompression {
    static func decompress(_ input: ArraySlice<UInt8>, expectedSize: Int?, limit: Int? = nil) -> [UInt8]? {
        guard let chunkCount = input.first else { return nil }
        let cap = expectedSize ?? limit ?? 0
        var out: [UInt8] = []
        out.reserveCapacity(cap)
        var i = input.startIndex + 1
        if chunkCount == 0 {
            guard LZ4.decompressBlock(input[i...], into: &out, limit: cap) else { return nil }
        } else {
            for _ in 0..<chunkCount {
                guard i + 4 <= input.endIndex else { return nil }
                let size = Int(Int32(bitPattern: UInt32(input[i]) | UInt32(input[i + 1]) << 8 | UInt32(input[i + 2]) << 16 | UInt32(input[i + 3]) << 24))
                i += 4
                guard size >= 0, i + size <= input.endIndex else { return nil }
                guard LZ4.decompressBlock(input[i..<i + size], into: &out, limit: cap) else { return nil }
                i += size
            }
        }
        if let expectedSize, out.count != expectedSize { return nil }
        return out
    }
}

/// LZ4 block-format decoder (no frame), with an output limit.
enum LZ4 {
    static func decompressBlock(_ src: ArraySlice<UInt8>, into out: inout [UInt8], limit: Int) -> Bool {
        var i = src.startIndex
        let end = src.endIndex
        let base = out.count
        while i < end {
            let token = src[i]; i += 1
            var literals = Int(token >> 4)
            if literals == 15 {
                while true {
                    guard i < end else { return false }
                    let b = src[i]; i += 1
                    literals += Int(b)
                    if b != 255 { break }
                }
            }
            guard i + literals <= end, out.count + literals <= limit else { return false }
            out.append(contentsOf: src[i..<i + literals])
            i += literals
            if i >= end { break }   // the last sequence has literals only
            guard i + 2 <= end else { return false }
            let distance = Int(src[i]) | Int(src[i + 1]) << 8
            i += 2
            var match = Int(token & 15)
            if match == 15 {
                while true {
                    guard i < end else { return false }
                    let b = src[i]; i += 1
                    match += Int(b)
                    if b != 255 { break }
                }
            }
            match += 4
            guard distance > 0, distance <= out.count - base, out.count + match <= limit else { return false }
            let from = out.count - distance
            for k in 0..<match { out.append(out[from + k]) }
        }
        return true
    }
}
