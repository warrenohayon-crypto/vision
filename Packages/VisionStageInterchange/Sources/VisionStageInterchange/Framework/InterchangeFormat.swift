import Foundation

/// A file format VisionStage can read or write, with what is needed to recognise it.
///
/// Formats are plain values. ``knownFormats`` lists every format the roadmap plans for, so
/// detection is consistent before each importer exists; an importer or exporter declares which
/// of them it handles (see ``Importer/formats``).
public struct InterchangeFormat: Sendable, Hashable, Identifiable, CustomStringConvertible {
    /// Stable lowercase identifier, e.g. `mvr`, `dxf`, `glb`. Used in reports and settings.
    public var id: String
    /// User-facing name, e.g. "My Virtual Rig (MVR)".
    public var name: String
    /// File extensions without the dot, lowercase. The first one is used when exporting.
    public var fileExtensions: [String]
    /// Content signatures ("magic"); empty for formats that have none (OBJ).
    public var signatures: [FormatSignature]

    public init(id: String, name: String, fileExtensions: [String], signatures: [FormatSignature] = []) {
        self.id = id; self.name = name
        self.fileExtensions = fileExtensions.map { $0.lowercased() }
        self.signatures = signatures
    }

    public var description: String { id }

    /// The preferred extension for exported files.
    public var preferredExtension: String? { fileExtensions.first }

    public func matchesExtension(of fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return !ext.isEmpty && fileExtensions.contains(ext)
    }
}

/// A content signature: a byte or text pattern near the start of a file, and how much it proves.
public struct FormatSignature: Sendable, Hashable {
    public enum Pattern: Sendable, Hashable {
        /// Exact bytes at a byte offset.
        case bytes([UInt8], offset: Int)
        /// Text at the start of the file, after an optional UTF-8 byte-order mark and leading
        /// ASCII whitespace.
        case textPrefix(String, caseSensitive: Bool)
        /// The first non-empty lines, each trimmed of whitespace, equal these (ASCII DXF writes
        /// `  0` / `SECTION` with varying indentation and line endings).
        case textLines([String])
        /// Text anywhere in the probed header (e.g. `<COLLADA` after an XML prolog).
        case textContains(String, caseSensitive: Bool)
    }

    /// How much a match proves on its own.
    public enum Strength: Int, Sendable, Hashable, Comparable {
        /// A generic container shared by several formats (ZIP holds MVR, GDTF and USDZ). Counts
        /// only together with a matching extension.
        case container = 1
        /// Often present but not unique (ASCII STL `solid`, 3DS chunk `MM`).
        case weak = 2
        /// Identifies the format by itself (`glTF`, `PXR-USDC`, `Kaydara FBX Binary`).
        case strong = 3

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var pattern: Pattern
    public var strength: Strength

    public init(_ pattern: Pattern, strength: Strength) {
        self.pattern = pattern; self.strength = strength
    }

    public static func bytes(_ bytes: [UInt8], at offset: Int = 0, strength: Strength) -> FormatSignature {
        FormatSignature(.bytes(bytes, offset: offset), strength: strength)
    }

    public static func ascii(_ text: String, at offset: Int = 0, strength: Strength) -> FormatSignature {
        FormatSignature(.bytes(Array(text.utf8), offset: offset), strength: strength)
    }

    public static func textPrefix(_ text: String, caseSensitive: Bool = true, strength: Strength) -> FormatSignature {
        FormatSignature(.textPrefix(text, caseSensitive: caseSensitive), strength: strength)
    }

    public static func textLines(_ lines: [String], strength: Strength) -> FormatSignature {
        FormatSignature(.textLines(lines), strength: strength)
    }

    public static func textContains(_ text: String, caseSensitive: Bool = true, strength: Strength) -> FormatSignature {
        FormatSignature(.textContains(text, caseSensitive: caseSensitive), strength: strength)
    }

    /// The ZIP local-file-header signature, shared by MVR, GDTF and USDZ.
    public static let zip = FormatSignature.bytes([0x50, 0x4B, 0x03, 0x04], strength: .container)

    /// Whether `header` (the first bytes of a file) matches.
    public func matches(_ header: HeaderText) -> Bool {
        switch pattern {
        case let .bytes(bytes, offset):
            guard offset >= 0, header.bytes.count >= offset + bytes.count else { return false }
            return header.bytes[offset..<(offset + bytes.count)].elementsEqual(bytes)
        case let .textPrefix(text, caseSensitive):
            let body = header.trimmedText
            return caseSensitive ? body.hasPrefix(text) : body.lowercased().hasPrefix(text.lowercased())
        case let .textLines(lines):
            let first = header.firstNonEmptyLines(lines.count)
            return first == lines
        case let .textContains(text, caseSensitive):
            return caseSensitive ? header.text.contains(text) : header.text.lowercased().contains(text.lowercased())
        }
    }
}

/// The probed start of a file as bytes and as (lossy) text, computed once per detection.
public struct HeaderText: Sendable {
    public let bytes: [UInt8]
    /// The header decoded as UTF-8 with invalid sequences replaced.
    public let text: String
    /// `text` without a byte-order mark and leading ASCII whitespace.
    public let trimmedText: Substring

    public init(_ data: Data) {
        bytes = Array(data)
        text = String(decoding: bytes, as: UTF8.self)
        var t = Substring(text)
        if t.first == "\u{FEFF}" { t = t.dropFirst() }
        trimmedText = t.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
    }

    func firstNonEmptyLines(_ count: Int) -> [String] {
        var result: [String] = []
        for line in trimmedText.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            result.append(trimmed)
            if result.count == count { break }
        }
        return result
    }
}

// MARK: - Known formats

extension InterchangeFormat {
    /// MVR scene exchange (ZIP with `GeneralSceneDescription.xml`). I-02, I-03.
    public static let mvr = InterchangeFormat(id: "mvr", name: "My Virtual Rig (MVR)", fileExtensions: ["mvr"], signatures: [.zip])
    /// GDTF fixture type (ZIP with `description.xml`). I-02, I-03.
    public static let gdtf = InterchangeFormat(id: "gdtf", name: "GDTF Fixture Type", fileExtensions: ["gdtf"], signatures: [.zip])
    /// AutoCAD DXF, ASCII or binary. I-04, I-05.
    public static let dxf = InterchangeFormat(
        id: "dxf", name: "AutoCAD DXF", fileExtensions: ["dxf"],
        signatures: [.textLines(["0", "SECTION"], strength: .strong),
                     .textLines(["999"], strength: .weak),
                     .ascii("AutoCAD Binary DXF", strength: .strong)])
    /// AutoCAD DWG (R13 and later start with `AC10`/`AC1012` …). I-09, only with ODA.
    public static let dwg = InterchangeFormat(id: "dwg", name: "AutoCAD DWG", fileExtensions: ["dwg"],
                                              signatures: [.ascii("AC10", strength: .strong)])
    /// Binary glTF. I-06, I-07.
    public static let glb = InterchangeFormat(id: "glb", name: "glTF Binary (GLB)", fileExtensions: ["glb"],
                                              signatures: [.ascii("glTF", strength: .strong)])
    /// JSON glTF (with `.bin` and image files next to it). I-06, I-07.
    public static let gltf = InterchangeFormat(id: "gltf", name: "glTF", fileExtensions: ["gltf"],
                                               signatures: [.textContains("\"asset\"", strength: .weak)])
    /// Zipped USD package. I-06, I-07.
    public static let usdz = InterchangeFormat(id: "usdz", name: "USDZ", fileExtensions: ["usdz"], signatures: [.zip])
    /// USD, binary crate or ASCII. I-06.
    public static let usd = InterchangeFormat(
        id: "usd", name: "Universal Scene Description", fileExtensions: ["usd", "usdc", "usda"],
        signatures: [.ascii("PXR-USDC", strength: .strong), .textPrefix("#usda", strength: .strong)])
    /// Wavefront OBJ (no signature; unitless). I-06, I-07.
    public static let obj = InterchangeFormat(id: "obj", name: "Wavefront OBJ", fileExtensions: ["obj"])
    /// STL, ASCII (`solid`) or binary (no signature; binary headers may also start with `solid`). Unitless.
    public static let stl = InterchangeFormat(id: "stl", name: "STL", fileExtensions: ["stl"],
                                              signatures: [.textPrefix("solid", caseSensitive: false, strength: .weak)])
    /// Stanford PLY. Unitless.
    public static let ply = InterchangeFormat(id: "ply", name: "Stanford PLY", fileExtensions: ["ply"],
                                              signatures: [.ascii("ply\n", strength: .strong), .ascii("ply\r\n", strength: .strong)])
    /// Autodesk FBX, binary or ASCII (through Assimp, R-03).
    public static let fbx = InterchangeFormat(
        id: "fbx", name: "Autodesk FBX", fileExtensions: ["fbx"],
        signatures: [.ascii("Kaydara FBX Binary", strength: .strong), .textPrefix("; FBX", strength: .strong)])
    /// Autodesk 3DS (main chunk 0x4D4D). Unitless; 1 unit = 1 mm inside MVR.
    public static let threeDS = InterchangeFormat(id: "3ds", name: "3D Studio (3DS)", fileExtensions: ["3ds"],
                                                  signatures: [.bytes([0x4D, 0x4D], strength: .weak)])
    /// COLLADA.
    public static let dae = InterchangeFormat(id: "dae", name: "COLLADA", fileExtensions: ["dae"],
                                              signatures: [.textContains("<COLLADA", strength: .strong)])
    /// IFC (STEP physical file). Later phases (R-05).
    public static let ifc = InterchangeFormat(id: "ifc", name: "IFC", fileExtensions: ["ifc"],
                                              signatures: [.textPrefix("ISO-10303-21", strength: .strong)])

    /// Every format on the roadmap, in a stable order (used to break detection ties).
    public static let knownFormats: [InterchangeFormat] = [
        .mvr, .gdtf, .dxf, .dwg, .glb, .gltf, .usdz, .usd, .obj, .stl, .ply, .fbx, .threeDS, .dae, .ifc,
    ]
}
