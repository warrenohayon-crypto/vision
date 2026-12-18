import Compression
import Foundation

/// A minimal read-only ZIP reader: STORE and DEFLATE, read through the central directory.
///
/// Shared by MVR, the GDTF files nested inside MVR (I-02) and USDZ inspection. Lifted from the
/// R-01 spike (`spikes/R-01/Sources/mvrdump/Zip.swift`) and hardened: every offset is
/// bounds-checked and every entry's CRC-32 is verified. Uses Apple's Compression framework
/// (`COMPRESSION_ZLIB` is raw DEFLATE), so it needs no third-party code and runs on visionOS.
///
/// Not supported, by design (MVR and GDTF forbid or do not need them): ZIP64, encryption,
/// multi-disk archives, compression methods other than 0 and 8. These throw a clear error.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let method: UInt16
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let crc32: UInt32
        let localHeaderOffset: Int

        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    public enum ZipError: Error, Equatable, Sendable, CustomStringConvertible {
        case notAZip
        case unsupported(String)
        case corrupt(String)
        case missingEntry(String)

        public var description: String {
            switch self {
            case .notAZip: "not a ZIP archive (no end-of-central-directory record)"
            case .unsupported(let s): "unsupported ZIP feature: \(s)"
            case .corrupt(let s): "corrupt ZIP archive: \(s)"
            case .missingEntry(let s): "the archive has no entry “\(s)”"
            }
        }
    }

    public let data: Data
    public private(set) var entries: [Entry] = []
    private var byName: [String: Int] = [:]
    private var byLowercaseName: [String: Int] = [:]

    public init(data: Data) throws {
        self.data = data
        try parseCentralDirectory()
    }

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Exact lookup by path inside the archive.
    public func entry(named name: String) -> Entry? { byName[name].map { entries[$0] } }

    /// Lookup that ignores case (real-world MVRs are sloppy with case), exact match first.
    public func entryIgnoringCase(_ name: String) -> Entry? {
        entry(named: name) ?? byLowercaseName[name.lowercased()].map { entries[$0] }
    }

    /// The uncompressed bytes of an entry, CRC-checked.
    public func read(_ entry: Entry) throws -> Data {
        let lh = entry.localHeaderOffset
        guard lh >= 0, lh + 30 <= data.count, u32(lh) == 0x0403_4B50 else {
            throw ZipError.corrupt("bad local header for \(entry.name)")
        }
        let start = lh + 30 + u16(lh + 26) + u16(lh + 28)
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupt("\(entry.name) runs past the end of the file") }
        let compressed = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))

        let output: Data
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw ZipError.corrupt("stored size mismatch in \(entry.name)") }
            output = compressed
        case 8:
            output = try Self.inflate(compressed, expectedSize: entry.uncompressedSize, name: entry.name)
        default:
            throw ZipError.unsupported("compression method \(entry.method) in \(entry.name)")
        }
        guard CRC32.checksum(output) == entry.crc32 else { throw ZipError.corrupt("CRC mismatch in \(entry.name)") }
        return output
    }

    /// The bytes of the entry at `name` (case-insensitive fallback).
    public func read(named name: String) throws -> Data {
        guard let e = entryIgnoringCase(name) else { throw ZipError.missingEntry(name) }
        return try read(e)
    }

    // MARK: Parsing

    private func u16(_ o: Int) -> Int {
        Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8
    }

    private func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }

    private mutating func parseCentralDirectory() throws {
        guard data.count >= 22 else { throw ZipError.notAZip }
        // End-of-central-directory record, scanning back over the longest possible comment.
        var eocd = -1
        var i = data.count - 22
        let lowest = max(0, data.count - 22 - 65_535)
        while i >= lowest {
            if u32(i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        if u16(eocd + 4) != 0 || u16(eocd + 6) != 0 { throw ZipError.unsupported("multi-disk archive") }
        let total = u16(eocd + 10)
        let cdSize = u32(eocd + 12)
        let cdOffset = u32(eocd + 16)
        if total == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw ZipError.unsupported("ZIP64") }
        guard cdOffset + cdSize <= eocd else { throw ZipError.corrupt("central directory outside the file") }

        var p = cdOffset
        for _ in 0..<total {
            guard p + 46 <= eocd, u32(p) == 0x0201_4B50 else { throw ZipError.corrupt("bad central directory header") }
            let flags = u16(p + 8)
            if flags & 1 != 0 { throw ZipError.unsupported("encryption") }
            let method = UInt16(u16(p + 10))
            let crc = UInt32(u32(p + 16))
            let compressedSize = u32(p + 20), uncompressedSize = u32(p + 24)
            let nameLength = u16(p + 28), extraLength = u16(p + 30), commentLength = u16(p + 32)
            let localHeader = u32(p + 42)
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localHeader == 0xFFFF_FFFF {
                throw ZipError.unsupported("ZIP64")
            }
            guard p + 46 + nameLength <= eocd else { throw ZipError.corrupt("entry name runs past the directory") }
            let nameData = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLength))
            // Bit 11 marks UTF-8 names; otherwise CP437, approximated as UTF-8 then Latin-1.
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? "?"
            let entry = Entry(name: name, method: method, compressedSize: compressedSize, uncompressedSize: uncompressedSize,
                              crc32: crc, localHeaderOffset: localHeader)
            byName[name] = entries.count
            if byLowercaseName[name.lowercased()] == nil { byLowercaseName[name.lowercased()] = entries.count }
            entries.append(entry)
            p += 46 + nameLength + extraLength + commentLength
        }
    }

    static func inflate(_ compressed: Data, expectedSize: Int, name: String) throws -> Data {
        if expectedSize == 0 { return Data() }
        // DEFLATE cannot expand more than about 1032:1; a larger claim is a corrupt or hostile
        // header, and allocating it could exhaust memory.
        guard expectedSize <= compressed.count * 1032 + 1024 else {
            throw ZipError.corrupt("\(name) claims an impossible size (\(expectedSize) bytes from \(compressed.count))")
        }
        var out = Data(count: expectedSize)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            compressed.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expectedSize, s, compressed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else {
            throw ZipError.corrupt("inflating \(name) gave \(written) of \(expectedSize) bytes")
        }
        return out
    }
}

/// CRC-32 (IEEE 802.3, as used by ZIP and PNG).
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buffer in
            for byte in buffer { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
