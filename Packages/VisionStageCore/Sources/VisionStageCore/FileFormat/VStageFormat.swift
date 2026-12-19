import Foundation

// MARK: - The `.vstage` package format (version 1)
//
// A `.vstage` document is a **package**: a directory that the app declares as a single file
// (see "Exposing it as one file" below). Version 1 holds:
//
//     MyShow.vstage/
//       manifest.json        format id and version, app version, display units, index of every
//                            binary file with its byte count and CRC-32
//       document.json        the StageDocument (synthesized Codable) with an EMPTY `meshes` table
//       meshes/<MESH-UUID>.vsmesh   one binary file per mesh (layout in MeshBinary.swift)
//       textures/<name>      texture files, referenced by StageMaterial.baseColorTexture / normalTexture
//       gdtf/<name>          GDTF files, referenced by GDTFFixtureType.fileName
//
// Determinism: the same package value always produces byte-identical files.
// - JSON is written with sorted keys and no pretty-printing (manifest.json is pretty-printed;
//   it is small and people read it). Tables are already arrays sorted by ID (F-02).
// - Dates use the default Codable form (seconds since 2001 as a JSON number), which keeps full
//   precision; ISO 8601 would drop fractional seconds and break the round trip.
// - The writer never stamps a save time or the core version; `modifiedAt` is the app's job.
// - Mesh files are named by mesh ID; manifest lists are sorted by path.
//
// Why `document.json` is JSON and not a binary encoding: a 10,000-node document is ~5.6 MB of
// JSON and encodes/decodes in well under a second (see the benchmark test), the bulk data
// (meshes) is already binary, JSON is diffable and debuggable, and migrations operate on the
// raw JSON tree (`VStageMigrations`), which a binary encoding would make much harder. If size
// becomes a problem, the next steps are a compact transform encoding (a format-version bump with
// a migration) and/or compressing document.json when the package is flattened for sharing.
//
// Exposing it as one file (app side, not in this platform-neutral package):
// - Declare an exported UTType, e.g. `com.weprods.visionstage.document`, with filename extension
//   `vstage`, conforming to `com.apple.package` (and `public.composite-content`). Finder, Files
//   and iCloud Drive then show and sync the directory as one document.
// - In the SwiftUI `FileDocument`/`ReferenceFileDocument`, map `VStageFileContents.files` onto a
//   directory `FileWrapper` (one nested directory wrapper per folder, one regular-file wrapper
//   per file) in `fileWrapper(configuration:)`, and back in `init(configuration:)` by walking
//   `fileWrappers`. `VStageReader.read(_:)` and `VStageWriter.fileContents(of:)` work on that
//   in-memory map, so no file-system access is needed inside the document type.
// - Sharing as a flat file (mail, AirDrop to non-Apple tools) would zip the package; that needs
//   a ZIP dependency and is out of scope for the core.

/// Constants of the `.vstage` format.
public enum VStageFormat {
    /// The format version this build writes. Older versions are migrated on read
    /// (``VStageMigrations``); newer ones are refused.
    public static let currentVersion = 1
    /// Value of the manifest's `format` key.
    public static let formatIdentifier = "com.weprods.visionstage.package"
    public static let fileExtension = "vstage"
    /// The UTType identifier the app should declare (exported, conforming to `com.apple.package`).
    public static let typeIdentifier = "com.weprods.visionstage.document"

    public static let manifestPath = "manifest.json"
    public static let documentPath = "document.json"
    public static let meshesDirectory = "meshes"
    public static let texturesDirectory = "textures"
    public static let gdtfDirectory = "gdtf"
    public static let meshFileExtension = "vsmesh"

    static func meshPath(for id: MeshID) -> String { "\(meshesDirectory)/\(id.uuidString).\(meshFileExtension)" }

    /// A resource name is a single path component: not empty, no `/` or `\`, not `.`/`..`, not hidden.
    public static func isValidResourceName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.hasPrefix(".") && !name.contains("\0")
    }

    /// Longest resource name (UTF-8 bytes) the writer stores: file systems refuse names over 255
    /// bytes, and a name that cannot be written would make every save fail.
    public static let maxResourceNameBytes = 255

    /// A valid resource name short enough to write (see ``maxResourceNameBytes``).
    public static func isStorableResourceName(_ name: String) -> Bool {
        isValidResourceName(name) && name.utf8.count <= maxResourceNameBytes
    }

    /// The name a GDTF file is stored under in `gdtf/`, for its ``GDTFFixtureType/fileName``.
    ///
    /// In memory, GDTF bytes stay keyed by `fileName`, which is the file's MVR `GDTFSpec` and can be
    /// anything a file wrote there (`fixtures/Robin MegaPointe.gdtf`, `..\\x`, a 300-character
    /// name). The exporter needs that text back unchanged, and the fixture type's ID derives from it,
    /// so the document keeps it; only the package file name is made safe, here, and
    /// ``VStageReader`` maps it back through the document's fixture types.
    ///
    /// A name that is already storable is used as is, so every package written before this
    /// existed reads the same. Any other name becomes its unsafe characters replaced by `_`,
    /// leading dots dropped, shortened, plus `~` and the CRC-32 of the original text, so two specs
    /// that differ only in the replaced characters (`a/x.gdtf`, `a\\x.gdtf`) still get different names.
    public static func gdtfResourceName(forFileName fileName: String) -> String {
        if isStorableResourceName(fileName) { return fileName }
        var base = fileName.lowercased().hasSuffix(".gdtf") ? String(fileName.dropLast(5)) : fileName
        base = String(base.map { $0 == "/" || $0 == "\\" || $0 == "\0" ? "_" : $0 })
        while base.hasPrefix(".") { base.removeFirst() }
        var short = ""
        for c in base {
            guard short.utf8.count + String(c).utf8.count <= 120 else { break }
            short.append(c)
        }
        if short.isEmpty { short = "gdtf" }
        return "\(short)~\(CRC32.hex(Data(fileName.utf8))).gdtf"
    }
}

/// Everything a `.vstage` package holds: the document plus the files it references by name.
public struct VStagePackage: Sendable, Equatable {
    public var document: StageDocument
    /// Texture files by name (the name stored in ``StageMaterial/baseColorTexture`` etc.).
    public var textures: [String: Data]
    /// GDTF files by name (``GDTFFixtureType/fileName``).
    public var gdtfFiles: [String: Data]

    public init(document: StageDocument, textures: [String: Data] = [:], gdtfFiles: [String: Data] = [:]) {
        self.document = document; self.textures = textures; self.gdtfFiles = gdtfFiles
    }
}

/// The package as an in-memory map of relative path (`meshes/….vsmesh`) to bytes. This is what
/// maps onto a directory `FileWrapper`; ``VStageWriter`` and ``VStageReader`` also put it on disk.
public struct VStageFileContents: Sendable, Equatable {
    public var files: [String: Data]
    /// Resources ``VStageWriter`` left out because their name cannot be stored (`textures/../x`,
    /// or two GDTF specs that map to one file name), as `directory/name`. The rest of the package
    /// is written; the app should tell the user these files were not saved.
    public var skippedResources: [String]

    public init(files: [String: Data] = [:], skippedResources: [String] = []) {
        self.files = files; self.skippedResources = skippedResources
    }

    public var sortedPaths: [String] { files.keys.sorted() }
    public var totalByteCount: Int { files.values.reduce(0) { $0 + $1.count } }
}

/// `manifest.json`.
public struct VStageManifest: Sendable, Equatable, Codable {
    /// A binary file listed in the manifest.
    public struct FileEntry: Sendable, Equatable, Codable {
        /// The mesh ID (for meshes) or resource name (for textures and GDTF files).
        public var name: String
        /// Path relative to the package root.
        public var path: String
        public var byteCount: Int
        /// CRC-32 (IEEE) of the file, 8 lower-case hex digits.
        public var crc32: String

        public init(name: String, path: String, byteCount: Int, crc32: String) {
            self.name = name; self.path = path; self.byteCount = byteCount; self.crc32 = crc32
        }
    }

    public var format: String
    public var formatVersion: Int
    /// Version of the app that wrote the file (informational).
    public var appVersion: String
    /// Copy of the document's display units, so a browser can show them without parsing the document.
    /// The document's own value is authoritative.
    public var units: DocumentUnits
    public var document: String
    public var meshes: [FileEntry]
    public var textures: [FileEntry]
    public var gdtf: [FileEntry]

    public init(format: String = VStageFormat.formatIdentifier, formatVersion: Int = VStageFormat.currentVersion, appVersion: String,
                units: DocumentUnits, document: String = VStageFormat.documentPath,
                meshes: [FileEntry] = [], textures: [FileEntry] = [], gdtf: [FileEntry] = []) {
        self.format = format; self.formatVersion = formatVersion; self.appVersion = appVersion; self.units = units
        self.document = document; self.meshes = meshes; self.textures = textures; self.gdtf = gdtf
    }

    private enum CodingKeys: String, CodingKey { case format, formatVersion, appVersion, units, document, meshes, textures, gdtf }

    /// Lenient about the optional parts (file lists, units, app version) so hand-made packages load.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        units = try c.decodeIfPresent(DocumentUnits.self, forKey: .units) ?? DocumentUnits()
        document = try c.decodeIfPresent(String.self, forKey: .document) ?? VStageFormat.documentPath
        meshes = try c.decodeIfPresent([FileEntry].self, forKey: .meshes) ?? []
        textures = try c.decodeIfPresent([FileEntry].self, forKey: .textures) ?? []
        gdtf = try c.decodeIfPresent([FileEntry].self, forKey: .gdtf) ?? []
    }
}

/// Errors that stop a package from being written or read at all. Everything recoverable is a
/// ``VStageReadProblem`` instead.
public enum VStageError: Error, Equatable, Sendable {
    case missingManifest
    case unreadableManifest(String)
    case unsupportedFormat(String)
    /// The file was written by a newer app; this build cannot read it safely.
    case newerFormatVersion(Int)
    /// No registered migration from this version to the next.
    case noMigration(fromVersion: Int)
    case migrationFailed(fromVersion: Int, String)
    case missingDocument(String)
    case unreadableDocument(String)
    case invalidResourceName(String)
    case cannotEncode(String)
    case fileSystem(String)
}

/// A problem found while reading a package that did not stop the read. The document is returned
/// with whatever could be loaded; the app shows these (and may refuse to save over the file).
public enum VStageReadProblem: Sendable, Equatable, Hashable {
    /// A `StageDocument.validate()` issue.
    case validation(ValidationIssue)
    /// A file listed in the manifest is not in the package.
    case missingFile(String)
    case checksumMismatch(String)
    case unreadableMesh(path: String, reason: String)
    /// A mesh file whose ID differs from its manifest entry, or a manifest mesh entry whose name is no UUID.
    case meshIDMismatch(path: String)
    /// The same mesh ID appears twice (manifest and/or inline in document.json). The first one wins.
    case duplicateMesh(MeshID)
    /// A file in the package that the manifest does not list; it is ignored.
    case unlistedFile(String)
    /// A texture or GDTF file named by the document but not in the package (`textures/x`, `gdtf/y`).
    case missingResource(String)
    /// A manifest entry with an unsafe name (path separators, `..`); it is skipped.
    case invalidResourceName(String)
    /// A value outside ``ModelLimits`` (not finite, absurdly large, nested too deep) that was
    /// repaired so the document can be drawn (review-01).
    case repaired(NumberRepair)
}

/// The result of ``VStageReader/read(_:)``.
public struct VStageReadResult: Sendable, Equatable {
    public var package: VStagePackage
    public var manifest: VStageManifest
    /// Empty means the package and the document are clean.
    public var problems: [VStageReadProblem]
    /// The format version found in the file, before migration.
    public var originalFormatVersion: Int

    public var document: StageDocument { package.document }
    public var wasMigrated: Bool { originalFormatVersion != VStageFormat.currentVersion }
    public var validationIssues: [ValidationIssue] {
        problems.compactMap { if case .validation(let issue) = $0 { issue } else { nil } }
    }
}

// MARK: - CRC-32

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            table.withUnsafeBufferPointer { t in
                for byte in raw { crc = t[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func hex(_ data: Data) -> String {
        let s = String(checksum(data), radix: 16)
        return String(repeating: "0", count: 8 - s.count) + s
    }
}

// MARK: - JSON coders

enum VStageJSON {
    static func encoder(pretty: Bool) -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "+inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "+inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }
}
