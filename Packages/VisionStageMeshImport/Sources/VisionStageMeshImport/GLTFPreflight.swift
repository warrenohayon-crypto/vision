import Foundation

/// Checks a glTF 2.0 file's JSON against its actual buffers before GLTFKit2 sees it (FIX-B).
///
/// GLTFKit2 trusts the file: `GLTFPackedDataForAccessor` copies `count × stride` bytes from
/// wherever an accessor points, sparse indices are written without a bounds check, a zero-length
/// buffer is read as if it held data, and its meshopt decoder `assert`s on a bad header (which
/// aborts the app; the release framework keeps its asserts). Every one of those crashed the app
/// from a 2 KB file in the review's fuzzing. So nothing reaches GLTFKit2 unless:
///
/// - every buffer has `byteLength ≥ 1` and its bytes are really there (GLB `BIN` chunk, `data:`
///   URI, or a file `resolve` returns); a meshopt fallback buffer may have no bytes;
/// - every buffer view lies inside its buffer, with a legal `byteStride`;
/// - every meshopt-compressed view (`EXT_meshopt_compression`) has its payload inside its source
///   buffer, a legal mode, stride, count and filter, `count × byteStride` within the view, and
///   the header byte GLTFKit2 asserts on;
/// - every accessor's elements (`byteOffset + stride × (count − 1) + elementSize`) lie inside its
///   view, and every sparse index (read from the buffer) is below the accessor's count;
/// - counts stay below ``maximumElementCount``.
///
/// All arithmetic is overflow-checked. This is always compiled (it needs no GLTFKit2), so it is
/// tested in every build.
public enum GLTFPreflight {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var reason: String
        public var description: String { reason }
    }

    /// Most elements one accessor may hold (16 M: far above any stage model, far below what
    /// would exhaust memory when GLTFKit2 materialises it).
    public static let maximumElementCount = 1 << 24

    /// Most bytes one accessor may unpack to (256 MB): an accessor without a buffer view is
    /// materialised as zeros, so its count alone must not exhaust memory.
    public static let maximumAccessorBytes = 1 << 28

    /// `data` is the `.glb` or `.gltf` file; `resolve` returns the bytes of an external buffer
    /// URI (relative to the file), or nil when it cannot be read. Throws ``Failure`` with the
    /// first problem found.
    public static func check(_ data: Data, resolve: (String) -> Data? = { _ in nil }) throws {
        let (json, bin) = try split(data)
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw fail("the JSON cannot be read") }
        try withoutActuallyEscaping(resolve) { try Checker(root: root, bin: bin, resolve: $0).run() }
    }

    static func fail(_ reason: String) -> Failure { Failure(reason: reason) }

    /// The JSON and, for a GLB, its `BIN` chunk.
    static func split(_ data: Data) throws -> (json: Data, bin: Data?) {
        let bytes = [UInt8](data.prefix(4))
        guard bytes == [0x67, 0x6C, 0x54, 0x46] else { return (data, nil) }   // "glTF": binary
        func u32(_ at: Int) -> Int? {
            guard at >= 0, at <= data.count - 4 else { return nil }
            let s = data.startIndex + at
            return Int(data[s]) | Int(data[s + 1]) << 8 | Int(data[s + 2]) << 16 | Int(data[s + 3]) << 24
        }
        guard let total = u32(8), total <= data.count, total >= 20 else { throw fail("the GLB header is truncated") }
        var offset = 12
        var json: Data?, bin: Data?
        while offset + 8 <= total {
            guard let length = u32(offset), let type = u32(offset + 4) else { break }
            let start = offset + 8
            guard length <= total - start else { throw fail("a GLB chunk runs past the end of the file") }
            let chunk = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + length))
            if type == 0x4E4F_534A, json == nil { json = chunk }        // "JSON"
            else if type == 0x004E_4942, bin == nil { bin = chunk }     // "BIN\0"
            offset = start + length
        }
        guard let json else { throw fail("the GLB has no JSON chunk") }
        return (json, bin)
    }

    /// A non-negative integer from JSON (no fractions, no huge values), or nil.
    static func int(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d >= 0, d <= 9_007_199_254_740_992, d == d.rounded(.towardZero) else { return nil }
        return Int(d)
    }

    static func add(_ values: Int...) -> Int? {
        var sum = 0
        for v in values {
            let (s, o) = sum.addingReportingOverflow(v)
            if o { return nil }
            sum = s
        }
        return sum
    }

    static func mul(_ a: Int, _ b: Int) -> Int? {
        let (p, o) = a.multipliedReportingOverflow(by: b)
        return o ? nil : p
    }

    static let componentSizes: [Int: Int] = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4]
    static let componentCounts: [String: Int] = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT2": 4, "MAT3": 9, "MAT4": 16]

    /// Bytes of one element, with the column padding the spec requires for small matrices.
    static func elementSize(type: String, componentSize: Int) -> Int? {
        switch (type, componentSize) {
        case ("MAT2", 1): return 8
        case ("MAT3", 1): return 12
        case ("MAT3", 2): return 24
        default: return componentCounts[type].map { $0 * componentSize }
        }
    }

    struct Checker {
        let root: [String: Any]
        let bin: Data?
        let resolve: (String) -> Data?

        func array(_ key: String) throws -> [[String: Any]] {
            guard let v = root[key] else { return [] }
            guard let a = v as? [[String: Any]] else { throw fail("“\(key)” is not a list of objects") }
            return a
        }

        func run() throws {
            let buffers = try array("buffers")
            let views = try array("bufferViews")
            let accessors = try array("accessors")

            // Buffers: declared length and real bytes (nil = a meshopt fallback without data).
            var bufferBytes: [Data?] = []
            for (i, b) in buffers.enumerated() {
                guard let length = int(b["byteLength"]), length >= 1 else { throw fail("buffer \(i) has no length") }
                let ext = (b["extensions"] as? [String: Any])?["EXT_meshopt_compression"] as? [String: Any]
                let isFallback = (ext?["fallback"] as? Bool) == true
                var bytes: Data?
                if let uri = b["uri"] {
                    guard let uri = uri as? String else { throw fail("buffer \(i) has an invalid uri") }
                    if uri.hasPrefix("data:") {
                        guard let comma = uri.firstIndex(of: ","), uri[..<comma].hasSuffix(";base64"),
                              let decoded = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else {
                            throw fail("buffer \(i) has an unreadable data URI")
                        }
                        bytes = decoded
                    } else {
                        bytes = resolve(uri)
                        if bytes == nil && !isFallback { throw fail("buffer \(i) (\(uri)) cannot be read") }
                    }
                } else if i == 0, let bin {
                    bytes = bin
                } else if !isFallback {
                    throw fail("buffer \(i) has no data")
                }
                if let bytes, bytes.count < length { throw fail("buffer \(i) declares \(length) bytes but holds \(bytes.count)") }
                bufferBytes.append(bytes.map { $0.prefix(length) })
            }
            func bufferLength(_ i: Int) -> Int { int(buffers[i]["byteLength"]) ?? 0 }

            // Buffer views.
            struct View { var buffer: Int; var offset: Int; var length: Int; var stride: Int?; var compressed: Bool }
            var parsed: [View] = []
            for (i, v) in views.enumerated() {
                guard let buffer = int(v["buffer"]), buffer < buffers.count else { throw fail("buffer view \(i) names no buffer") }
                let offset = v["byteOffset"] == nil ? 0 : int(v["byteOffset"])
                guard let offset, let length = int(v["byteLength"]), length >= 1,
                      let end = add(offset, length), end <= bufferLength(buffer) else {
                    throw fail("buffer view \(i) lies outside its buffer")
                }
                var stride: Int?
                if v["byteStride"] != nil {
                    guard let s = int(v["byteStride"]), (4...252).contains(s), s % 4 == 0 else { throw fail("buffer view \(i) has an invalid byteStride") }
                    stride = s
                }
                let ext = (v["extensions"] as? [String: Any])?["EXT_meshopt_compression"]
                if let ext {
                    guard let m = ext as? [String: Any] else { throw fail("buffer view \(i) has an invalid meshopt extension") }
                    try checkMeshopt(m, view: i, viewLength: length, buffers: buffers, bufferBytes: bufferBytes)
                } else if bufferBytes[buffer] == nil {
                    throw fail("buffer view \(i) reads a buffer that has no data")
                }
                parsed.append(View(buffer: buffer, offset: offset, length: length, stride: stride, compressed: ext != nil))
            }

            // Accessors.
            for (i, a) in accessors.enumerated() {
                guard let componentType = int(a["componentType"]), let componentSize = componentSizes[componentType],
                      let type = a["type"] as? String, let elementSize = elementSize(type: type, componentSize: componentSize) else {
                    throw fail("accessor \(i) has an invalid type")
                }
                guard let count = int(a["count"]), count >= 1, count <= maximumElementCount,
                      let total = mul(count, elementSize), total <= maximumAccessorBytes else { throw fail("accessor \(i) has an invalid count") }
                let offset = a["byteOffset"] == nil ? 0 : int(a["byteOffset"])
                guard let offset else { throw fail("accessor \(i) has an invalid byteOffset") }
                if a["bufferView"] != nil {
                    guard let vi = int(a["bufferView"]), vi < parsed.count else { throw fail("accessor \(i) names no buffer view") }
                    let view = parsed[vi]
                    let stride = view.stride ?? elementSize
                    // (Alignment is not checked: GLTFKit2 copies bytes, so a misaligned file reads fine.)
                    guard stride >= elementSize, let span = mul(stride, count - 1), let end = add(offset, span, elementSize), end <= view.length else {
                        throw fail("accessor \(i) reads past the end of buffer view \(vi)")
                    }
                } else if offset != 0 {
                    throw fail("accessor \(i) has an offset but no buffer view")
                }
                if let sparse = a["sparse"] {
                    try checkSparse(sparse, accessor: i, count: count, elementSize: elementSize, views: parsed.map { ($0.buffer, $0.offset, $0.length, $0.compressed) },
                                    bufferBytes: bufferBytes)
                }
            }
        }

        func checkMeshopt(_ m: [String: Any], view: Int, viewLength: Int, buffers: [[String: Any]], bufferBytes: [Data?]) throws {
            func bad(_ what: String) -> Failure { fail("buffer view \(view): meshopt \(what)") }
            guard let source = int(m["buffer"]), source < buffers.count, let bytes = bufferBytes[source] else { throw bad("source buffer has no data") }
            let offset = m["byteOffset"] == nil ? 0 : int(m["byteOffset"])
            guard let offset, let length = int(m["byteLength"]), length >= 1, let end = add(offset, length), end <= bytes.count else {
                throw bad("data lies outside its buffer")
            }
            guard let stride = int(m["byteStride"]), let count = int(m["count"]), count >= 1, count <= maximumElementCount,
                  let decoded = mul(stride, count), decoded <= viewLength else {
                throw bad("count × byteStride does not fit the view")
            }
            let filter = m["filter"] as? String ?? "NONE"
            let header = bytes[bytes.startIndex + offset]
            switch m["mode"] as? String {
            case "ATTRIBUTES":
                guard stride % 4 == 0, (4...256).contains(stride) else { throw bad("byteStride \(stride) is invalid for attributes") }
                guard header == 0xA0 else { throw bad("data does not start with a vertex header") }
                switch filter {
                case "NONE": break
                case "OCTAHEDRAL": guard stride == 4 || stride == 8 else { throw bad("octahedral filter needs byteStride 4 or 8") }
                case "QUATERNION": guard stride == 8 else { throw bad("quaternion filter needs byteStride 8") }
                case "EXPONENTIAL": break   // stride % 4 == 0, checked above
                default: throw bad("filter \(filter) is unknown")
                }
            case "TRIANGLES":
                guard stride == 2 || stride == 4, count % 3 == 0, filter == "NONE" else { throw bad("triangles need byteStride 2 or 4 and a count divisible by 3") }
                guard header == 0xE1 else { throw bad("data does not start with an index header") }
            case "INDICES":
                guard stride == 2 || stride == 4, filter == "NONE" else { throw bad("indices need byteStride 2 or 4") }
                guard header == 0xD1 else { throw bad("data does not start with an index sequence header") }
            default:
                throw bad("mode is unknown")
            }
        }

        func checkSparse(_ value: Any, accessor i: Int, count: Int, elementSize: Int, views: [(buffer: Int, offset: Int, length: Int, compressed: Bool)],
                         bufferBytes: [Data?]) throws {
            func bad(_ what: String) -> Failure { fail("accessor \(i): sparse \(what)") }
            guard let sparse = value as? [String: Any], let n = int(sparse["count"]), n >= 1, n <= count,
                  let indices = sparse["indices"] as? [String: Any], let values = sparse["values"] as? [String: Any] else {
                throw bad("data is invalid")
            }
            guard let iv = int(indices["bufferView"]), iv < views.count, let vv = int(values["bufferView"]), vv < views.count else {
                throw bad("data names no buffer view")
            }
            let indexOffset = indices["byteOffset"] == nil ? 0 : int(indices["byteOffset"])
            let valueOffset = values["byteOffset"] == nil ? 0 : int(values["byteOffset"])
            guard let indexType = int(indices["componentType"]), let indexSize = [5121: 1, 5123: 2, 5125: 4][indexType] else {
                throw bad("indices have an invalid type")
            }
            guard let indexOffset, let indexBytes = mul(n, indexSize), let indexEnd = add(indexOffset, indexBytes), indexEnd <= views[iv].length else {
                throw bad("indices read past their buffer view")
            }
            guard let valueOffset, let valueBytes = mul(n, elementSize), let valueEnd = add(valueOffset, valueBytes), valueEnd <= views[vv].length else {
                throw bad("values read past their buffer view")
            }
            // The index values themselves: GLTFKit2 writes element `index` without checking it.
            let view = views[iv]
            guard !view.compressed, let bytes = bufferBytes[view.buffer] else { throw bad("indices cannot be checked") }
            let base = bytes.startIndex + view.offset + indexOffset
            var previous = -1
            for k in 0..<n {
                let at = base + k * indexSize
                var index = 0
                for b in 0..<indexSize { index |= Int(bytes[at + b]) << (8 * b) }
                guard index < count, index > previous else { throw bad("index \(index) is out of range or out of order") }
                previous = index
            }
        }
    }
}
