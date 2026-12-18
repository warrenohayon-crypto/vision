import Foundation
import VisionStageCore

/// One candidate format for a file, from ``FormatRegistry/detect(fileName:header:)``.
public struct FormatMatch: Sendable, Equatable {
    public var format: InterchangeFormat
    /// Higher is better. Strong signature 4, extension 2, weak signature 1, container signature 1
    /// (only with the extension). A file whose content contradicts its extension scores 1.
    public var score: Int
    public var extensionMatched: Bool
    /// The strongest signature that matched, if any.
    public var signatureStrength: FormatSignature.Strength?
    /// The extension says this format but the content has none of its signatures
    /// (e.g. a `.glb` without the `glTF` magic, a `.mvr` that is not a ZIP).
    public var contentContradictsExtension: Bool
}

/// The formats, importers and exporters available to the app, and format detection.
///
/// A plain value, so tests and the app can each build their own: the app registers the real
/// importers at launch (`registry.register(MVRImporter())` …).
public struct FormatRegistry: Sendable {
    /// All formats the registry can detect, in tie-break order.
    public private(set) var formats: [InterchangeFormat]
    public private(set) var importers: [any Importer]
    public private(set) var exporters: [any Exporter]

    /// How many bytes ``detect(url:)`` reads.
    public static let headerLength = 4096

    public init(formats: [InterchangeFormat] = InterchangeFormat.knownFormats,
                importers: [any Importer] = [], exporters: [any Exporter] = []) {
        self.formats = []
        self.importers = []
        self.exporters = []
        for format in formats { add(format) }
        for importer in importers { register(importer) }
        for exporter in exporters { register(exporter) }
    }

    /// Adds a format, or replaces the one with the same ID (keeping its position).
    public mutating func add(_ format: InterchangeFormat) {
        if let i = formats.firstIndex(where: { $0.id == format.id }) { formats[i] = format } else { formats.append(format) }
    }

    /// Registers an importer (and its formats). A later importer for the same format wins.
    public mutating func register(_ importer: any Importer) {
        for format in importer.formats { add(format) }
        importers.append(importer)
    }

    /// Registers an exporter (and its formats). A later exporter for the same format wins.
    public mutating func register(_ exporter: any Exporter) {
        for format in exporter.formats { add(format) }
        exporters.append(exporter)
    }

    public func format(id: String) -> InterchangeFormat? { formats.first { $0.id == id } }

    public func importer(for format: InterchangeFormat) -> (any Importer)? {
        importers.last { $0.formats.contains { $0.id == format.id } }
    }

    public func exporter(for format: InterchangeFormat) -> (any Exporter)? {
        exporters.last { $0.formats.contains { $0.id == format.id } }
    }

    /// Formats that can be imported, in registry order (for the file picker).
    public var importableFormats: [InterchangeFormat] { formats.filter { importer(for: $0) != nil } }
    public var exportableFormats: [InterchangeFormat] { formats.filter { exporter(for: $0) != nil } }

    // MARK: Detection

    /// Ranks the formats a file may be, best first; empty if none fits.
    ///
    /// Content beats the extension: a DWG renamed to `.dxf` is detected as DWG. A container
    /// signature (ZIP) only counts with the extension, because MVR, GDTF and USDZ share it.
    public func detect(fileName: String, header: Data) -> [FormatMatch] {
        let probe = HeaderText(header)
        var matches: [(FormatMatch, Int)] = []
        for (order, format) in formats.enumerated() {
            let ext = format.matchesExtension(of: fileName)
            let matched = format.signatures.filter { $0.matches(probe) }.map(\.strength).max()
            var score = ext ? 2 : 0
            switch matched {
            case .strong?: score += 4
            case .weak?: score += 1
            case .container?: if ext { score += 1 }
            case nil: break
            }
            let definitive = format.signatures.contains { $0.strength != .weak }
            let contradicts = ext && matched == nil && definitive && !header.isEmpty
            if contradicts { score = 1 }
            guard score > 0 else { continue }
            matches.append((FormatMatch(format: format, score: score, extensionMatched: ext, signatureStrength: matched,
                                        contentContradictsExtension: contradicts), order))
        }
        return matches.sorted { ($0.0.score, -$0.1) > ($1.0.score, -$1.1) }.map(\.0)
    }

    /// Reads the start of the file and ranks its formats. A directory (a package) is matched by
    /// extension only.
    public func detect(url: URL) throws -> [FormatMatch] {
        detect(fileName: url.lastPathComponent, header: try Self.readHeader(of: url))
    }

    /// The best format for a file that has an importer.
    /// Throws ``InterchangeError/unrecognizedFormat(fileName:)`` or ``InterchangeError/noImporter(formatID:)``.
    public func importFormat(for url: URL) throws -> InterchangeFormat {
        let matches = try detect(url: url)
        guard let top = matches.first else { throw InterchangeError.unrecognizedFormat(fileName: url.lastPathComponent) }
        let best = matches.filter { $0.score == top.score }
        guard let match = best.first(where: { importer(for: $0.format) != nil }) else {
            throw InterchangeError.noImporter(formatID: top.format.id)
        }
        return match.format
    }

    static func readHeader(of url: URL) throws -> Data {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: "the file does not exist")
        }
        if isDirectory.boolValue { return Data() }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try handle.read(upToCount: headerLength) ?? Data()
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
    }

    // MARK: Running

    /// Detects the format (unless given), runs its importer, then finishes the result
    /// (``ImportFinisher``: mesh recentring, bounds, scale check, validation).
    /// Does not touch any document; place the result with ``ImportMergeCommand``.
    public func importFile(at url: URL, format: InterchangeFormat? = nil, options: ImportOptions = ImportOptions(),
                           progress: ProgressReporter = .none) async throws -> ImportResult {
        let chosen = try format ?? importFormat(for: url)
        guard let importer = importer(for: chosen) else { throw InterchangeError.noImporter(formatID: chosen.id) }
        try progress.report(0, phase: "Reading \(url.lastPathComponent)")
        var result = try await importer.importFile(at: url, format: chosen, options: options, progress: progress.subrange(0...0.95))
        try progress.report(0.95, phase: "Finishing")
        try ImportFinisher.finish(&result, options: options)
        try progress.report(1, phase: "Done")
        return result
    }

    /// Exports with the exporter for `format`, or for the format matching the URL's extension.
    public func exportFile(_ document: StageDocument, scope: ExportScope = .document, to url: URL,
                           format: InterchangeFormat? = nil, options: ExportOptions = ExportOptions(),
                           progress: ProgressReporter = .none) async throws -> ExportReport {
        let chosen: InterchangeFormat
        if let format {
            chosen = format
        } else if let byExtension = formats.first(where: { $0.matchesExtension(of: url.lastPathComponent) && exporter(for: $0) != nil }) {
            chosen = byExtension
        } else {
            throw InterchangeError.unrecognizedFormat(fileName: url.lastPathComponent)
        }
        guard let exporter = exporter(for: chosen) else { throw InterchangeError.noExporter(formatID: chosen.id) }
        return try await exporter.export(document, scope: scope, to: url, format: chosen, options: options, progress: progress)
    }
}
