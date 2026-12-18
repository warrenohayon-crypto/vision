import Compression
import Foundation

/// A minimal in-memory ZIP writer: STORE or DEFLATE, no ZIP64, UTF-8 names, a fixed timestamp
/// (so output is deterministic). Enough for MVR and GDTF export (I-03) and for tests.
///
/// `alignment` pads a stored entry's local header with an extra field so its data starts at a
/// multiple of that many bytes (USDZ requires 64, I-07). The default writes no padding, so
/// existing output (MVR, GDTF) is unchanged.
public struct ZipWriter: Sendable {
    public enum Method: Sendable { case store, deflate }

    private var body = Data()
    private var directory = Data()
    private var count = 0

    public init() {}

    /// Adds a file. DEFLATE falls back to STORE when it would not make the entry smaller.
    /// An `alignment` above 1 forces STORE and aligns the entry's data to that many bytes.
    public mutating func add(_ name: String, _ content: Data, method: Method = .deflate, alignment: Int = 1) throws {
        let nameBytes = Data(name.utf8)
        guard nameBytes.count <= 0xFFFF else { throw ZipArchive.ZipError.unsupported("entry name too long") }
        let crc = CRC32.checksum(content)
        var stored = content
        var methodCode: UInt16 = 0
        if method == .deflate, alignment <= 1, let deflated = Self.deflate(content), deflated.count < content.count {
            stored = deflated; methodCode = 8
        }
        guard body.count < 0xFFFF_FFFF, stored.count < 0xFFFF_FFFF, content.count < 0xFFFF_FFFF else {
            throw ZipArchive.ZipError.unsupported("ZIP64 (archive or entry over 4 GB)")
        }
        let offset = UInt32(body.count)
        let dosTime: UInt16 = 0, dosDate: UInt16 = (1 << 5) | 1   // 1980-01-01 00:00
        // Padding extra field (ID 0x1986, as usdzip writes): at least 4 bytes when present.
        var extra = Data()
        if alignment > 1 {
            var pad = (alignment - (body.count + 30 + nameBytes.count) % alignment) % alignment
            if pad > 0 && pad < 4 { pad += alignment }
            if pad > 0 {
                extra.appendLE(UInt16(0x1986)); extra.appendLE(UInt16(pad - 4))
                extra.append(Data(count: pad - 4))
            }
        }

        var local = Data()
        local.appendLE(UInt32(0x0403_4B50)); local.appendLE(UInt16(20)); local.appendLE(UInt16(0x0800))
        local.appendLE(methodCode); local.appendLE(dosTime); local.appendLE(dosDate)
        local.appendLE(crc); local.appendLE(UInt32(stored.count)); local.appendLE(UInt32(content.count))
        local.appendLE(UInt16(nameBytes.count)); local.appendLE(UInt16(extra.count))
        body.append(local); body.append(nameBytes); body.append(extra); body.append(stored)

        var central = Data()
        central.appendLE(UInt32(0x0201_4B50)); central.appendLE(UInt16(20)); central.appendLE(UInt16(20))
        central.appendLE(UInt16(0x0800)); central.appendLE(methodCode); central.appendLE(dosTime); central.appendLE(dosDate)
        central.appendLE(crc); central.appendLE(UInt32(stored.count)); central.appendLE(UInt32(content.count))
        central.appendLE(UInt16(nameBytes.count)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
        central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt32(0)); central.appendLE(offset)
        directory.append(central); directory.append(nameBytes)
        count += 1
    }

    /// The finished archive.
    public func finish() throws -> Data {
        guard count < 0xFFFF else { throw ZipArchive.ZipError.unsupported("ZIP64 (65,535 or more entries)") }
        var out = body
        out.append(directory)
        var end = Data()
        end.appendLE(UInt32(0x0605_4B50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(count)); end.appendLE(UInt16(count))
        end.appendLE(UInt32(directory.count)); end.appendLE(UInt32(body.count)); end.appendLE(UInt16(0))
        out.append(end)
        return out
    }

    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 64
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(d, capacity, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return out.prefix(written)
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
