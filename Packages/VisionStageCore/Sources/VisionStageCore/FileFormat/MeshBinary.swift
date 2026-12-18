import Foundation

/// The `.vsmesh` binary layout (version 1): one ``StageMesh`` per file, self-contained.
///
/// All integers and floats are **little-endian**; floats are IEEE 754 binary32. Every array
/// section starts on a 4-byte boundary. The file must end exactly after the last index; anything
/// else is an error.
///
/// ```
/// offset  size  field
///      0     4  magic "VSMH" (0x56 0x53 0x4D 0x48)
///      4     2  UInt16 layout version (1)
///      6     2  UInt16 flags: bit 0 = has source, bit 1 = has source content hash; others 0
///      8    16  mesh UUID, RFC 4122 byte order
///     24     4  UInt32 positionCount  (P)
///     28     4  UInt32 normalCount    (N: 0 or P in a valid mesh, stored as is)
///     32     4  UInt32 uvCount        (U: 0 or P in a valid mesh, stored as is)
///     36     4  UInt32 partCount      (K)
///     40     4  UInt32 name byte count
///     44     4  UInt32 source file name byte count (0 unless flag bit 0)
///     48     4  UInt32 source content hash byte count (0 unless flag bit 1)
///     52     4  UInt32 reserved, 0
///     56        name, source file name, content hash: UTF-8, no terminators, back to back,
///               then zero bytes up to the next multiple of 4
///               part table: K × (Int32 materialSlot, UInt32 indexCount)
///               positions:  P × (Float32 x, y, z)      — 12 bytes each, packed
///               normals:    N × (Float32 x, y, z)
///               uvs:        U × (Float32 u, v)
///               indices:    for each part in order, indexCount × UInt32
/// ```
///
/// Counts are stored as given, so even an invalid mesh (e.g. normals count ≠ positions count)
/// round-trips and is then reported by `validate()`. The reader checks every count against the
/// bytes left before allocating, so a corrupt file fails with an error, never a crash.
enum MeshBinary {
    static let magic: [UInt8] = Array("VSMH".utf8)
    static let layoutVersion: UInt16 = 1
    static let headerSize = 56

    struct FormatError: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }

    // MARK: Encode

    static func encode(_ mesh: StageMesh) throws -> Data {
        let name = Array(mesh.name.utf8)
        let sourceName = mesh.source.map { Array($0.fileName.utf8) } ?? []
        let hash = mesh.source?.contentHash.map { Array($0.utf8) } ?? []
        var flags: UInt16 = 0
        if mesh.source != nil { flags |= 1 }
        if mesh.source?.contentHash != nil { flags |= 2 }

        func u32(_ n: Int, _ what: String) throws -> UInt32 {
            guard let v = UInt32(exactly: n) else { throw FormatError("\(what) \(n) does not fit in 32 bits") }
            return v
        }

        let indexTotal = mesh.parts.reduce(0) { $0 + $1.indices.count }
        let stringBytes = name.count + sourceName.count + hash.count
        let padded = (stringBytes + 3) & ~3
        let size = headerSize + padded + mesh.parts.count * 8 + mesh.positions.count * 12 + mesh.normals.count * 12
            + mesh.uvs.count * 8 + indexTotal * 4

        var w = ByteWriter(capacity: size)
        w.bytes(magic)
        w.u16(layoutVersion)
        w.u16(flags)
        let u = mesh.id.rawValue.uuid
        w.bytes([u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15])
        w.u32(try u32(mesh.positions.count, "position count"))
        w.u32(try u32(mesh.normals.count, "normal count"))
        w.u32(try u32(mesh.uvs.count, "uv count"))
        w.u32(try u32(mesh.parts.count, "part count"))
        w.u32(try u32(name.count, "name length"))
        w.u32(try u32(sourceName.count, "source name length"))
        w.u32(try u32(hash.count, "content hash length"))
        w.u32(0)
        w.bytes(name); w.bytes(sourceName); w.bytes(hash)
        w.zeros(padded - stringBytes)
        for part in mesh.parts {
            guard let slot = Int32(exactly: part.materialSlot) else { throw FormatError("material slot \(part.materialSlot) does not fit in 32 bits") }
            w.u32(UInt32(bitPattern: slot))
            w.u32(try u32(part.indices.count, "index count"))
        }
        w.floats(mesh.positions.flatMap { [$0.x, $0.y, $0.z] })
        w.floats(mesh.normals.flatMap { [$0.x, $0.y, $0.z] })
        w.floats(mesh.uvs.flatMap { [$0.x, $0.y] })
        for part in mesh.parts { w.u32s(part.indices) }
        assert(w.data.count == size)
        return w.data
    }

    // MARK: Decode

    static func decode(_ data: Data) throws -> StageMesh {
        var r = ByteReader(data)
        guard try r.bytes(4) == magic else { throw FormatError("not a .vsmesh file (bad magic)") }
        let version = try r.u16()
        guard version == layoutVersion else { throw FormatError("unsupported mesh layout version \(version)") }
        let flags = try r.u16()
        guard flags & ~3 == 0 else { throw FormatError("unknown flags \(flags)") }
        let ub = try r.bytes(16)
        let uuid = UUID(uuid: (ub[0], ub[1], ub[2], ub[3], ub[4], ub[5], ub[6], ub[7], ub[8], ub[9], ub[10], ub[11], ub[12], ub[13], ub[14], ub[15]))
        let positionCount = Int(try r.u32())
        let normalCount = Int(try r.u32())
        let uvCount = Int(try r.u32())
        let partCount = Int(try r.u32())
        let nameCount = Int(try r.u32())
        let sourceNameCount = Int(try r.u32())
        let hashCount = Int(try r.u32())
        _ = try r.u32() // reserved
        if flags & 1 == 0 && (sourceNameCount != 0 || hashCount != 0) { throw FormatError("source strings without source flag") }
        if flags & 2 == 0 && hashCount != 0 { throw FormatError("content hash without its flag") }

        let name = try r.string(nameCount)
        let sourceName = try r.string(sourceNameCount)
        let hash = try r.string(hashCount)
        let stringBytes = nameCount + sourceNameCount + hashCount
        try r.skip(((stringBytes + 3) & ~3) - stringBytes)

        try r.require(partCount, bytesEach: 8, "part table")
        var partHeaders: [(slot: Int, count: Int)] = []
        partHeaders.reserveCapacity(partCount)
        for _ in 0..<partCount {
            let slot = Int(Int32(bitPattern: try r.u32()))
            partHeaders.append((slot, Int(try r.u32())))
        }

        let p = try r.floats(positionCount * 3, "positions")
        let n = try r.floats(normalCount * 3, "normals")
        let t = try r.floats(uvCount * 2, "uvs")
        var parts: [StageMesh.Part] = []
        parts.reserveCapacity(partCount)
        for header in partHeaders {
            parts.append(StageMesh.Part(materialSlot: header.slot, indices: try r.u32s(header.count, "indices")))
        }
        guard r.isAtEnd else { throw FormatError("\(r.remaining) unexpected trailing bytes") }

        var positions: [SIMD3<Float>] = []; positions.reserveCapacity(positionCount)
        for i in 0..<positionCount { positions.append(SIMD3(p[i * 3], p[i * 3 + 1], p[i * 3 + 2])) }
        var normals: [SIMD3<Float>] = []; normals.reserveCapacity(normalCount)
        for i in 0..<normalCount { normals.append(SIMD3(n[i * 3], n[i * 3 + 1], n[i * 3 + 2])) }
        var uvs: [SIMD2<Float>] = []; uvs.reserveCapacity(uvCount)
        for i in 0..<uvCount { uvs.append(SIMD2(t[i * 2], t[i * 2 + 1])) }

        let source: StageMesh.Source? = flags & 1 != 0 ? StageMesh.Source(fileName: sourceName, contentHash: flags & 2 != 0 ? hash : nil) : nil
        return StageMesh(id: MeshID(uuid), name: name, positions: positions, normals: normals, uvs: uvs, parts: parts, source: source)
    }
}

// MARK: - Little-endian byte writer / reader

struct ByteWriter {
    private(set) var data: Data

    init(capacity: Int) { data = Data(); data.reserveCapacity(capacity) }

    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func zeros(_ n: Int) { if n > 0 { data.append(contentsOf: [UInt8](repeating: 0, count: n)) } }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

    mutating func u32s(_ values: [UInt32]) {
        let le = values.map(\.littleEndian)
        le.withUnsafeBytes { data.append(contentsOf: $0) }
    }

    mutating func floats(_ values: [Float]) { u32s(values.map(\.bitPattern)) }
}

struct ByteReader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) { self.data = data; self.offset = 0 }

    var remaining: Int { data.count - offset }
    var isAtEnd: Bool { remaining == 0 }

    /// Throws unless `count × bytesEach` bytes are left (checked before any allocation).
    func require(_ count: Int, bytesEach: Int, _ what: String) throws {
        let (total, overflow) = count.multipliedReportingOverflow(by: bytesEach)
        guard !overflow, count >= 0, total <= remaining else {
            throw MeshBinary.FormatError("truncated: \(what) needs \(count) × \(bytesEach) bytes, \(remaining) left")
        }
    }

    mutating func skip(_ n: Int) throws {
        try require(n, bytesEach: 1, "padding")
        offset += n
    }

    mutating func bytes(_ n: Int) throws -> [UInt8] {
        try require(n, bytesEach: 1, "bytes")
        let start = data.startIndex + offset
        offset += n
        return [UInt8](data[start..<start + n])
    }

    mutating func string(_ n: Int) throws -> String {
        let b = try bytes(n)
        guard let s = String(validating: b, as: UTF8.self) else { throw MeshBinary.FormatError("invalid UTF-8 string") }
        return s
    }

    mutating func u16() throws -> UInt16 {
        try require(1, bytesEach: 2, "UInt16")
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self) }
        offset += 2
        return UInt16(littleEndian: v)
    }

    mutating func u32() throws -> UInt32 {
        try require(1, bytesEach: 4, "UInt32")
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        offset += 4
        return UInt32(littleEndian: v)
    }

    mutating func u32s(_ count: Int, _ what: String) throws -> [UInt32] {
        try require(count, bytesEach: 4, what)
        let start = offset
        let values = [UInt32](unsafeUninitializedCapacity: count) { buffer, initialized in
            data.withUnsafeBytes { raw in
                if count > 0 { UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[start..<start + count * 4])) }
            }
            initialized = count
        }
        offset += count * 4
        #if _endian(big)
        return values.map { UInt32(littleEndian: $0) }
        #else
        return values
        #endif
    }

    mutating func floats(_ count: Int, _ what: String) throws -> [Float] {
        try u32s(count, what).map { Float(bitPattern: $0) }
    }
}
