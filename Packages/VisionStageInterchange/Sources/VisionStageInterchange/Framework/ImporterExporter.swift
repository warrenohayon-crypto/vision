import Foundation
import VisionStageCore

/// Reads one or more formats into a ``StageDocument`` fragment.
///
/// Contract for implementers (I-02, I-04, I-06 …):
/// - **Never touch the user's document.** Return a fragment plus a report; the app previews it,
///   then places it with ``ImportMergeCommand`` (one undo step).
/// - **Normalize yourself.** The fragment must be in model space (metres, right-handed, Z up).
///   Decide the source space per asset with ``ImportOptions/resolveSourceSpace(fileUnit:fileUpAxis:fallback:)``
///   (which applies the user's overrides) and convert with ``CoordinateConversion``. Put
///   ``ResolvedSourceSpace/notes`` into the report.
/// - **Keep stable IDs.** Reuse source UUIDs (MVR) as node, layer and class IDs; derive IDs
///   for formats without them with ``DeterministicID``, so re-importing a changed file updates
///   nodes instead of duplicating them.
/// - **Pack big-coordinate meshes in double first** (``MeshRecentring/pack(_:threshold:)``).
/// - **Report everything** you convert, approximate or drop (``InterchangeReport``).
/// - **Be cancellable.** Call `progress.report` or `progress.checkCancellation()` regularly; it
///   throws `CancellationError`, which you let propagate.
/// - Throw ``InterchangeError`` for files you cannot read at all; anything partial goes in the report.
public protocol Importer: Sendable {
    /// The formats this importer reads (one importer may cover several, e.g. Model I/O).
    var formats: [InterchangeFormat] { get }

    /// Reads the file at `url` (sibling files such as `.mtl` or `.bin` may be read too).
    func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                    progress: ProgressReporter) async throws -> ImportResult
}

/// What an importer returns: the content and what happened to it.
public struct ImportResult: Sendable {
    /// The imported content as a standalone document (its own layers, classes, meshes, symbols).
    /// Its `info` and `units` are ignored by the merge.
    public var fragment: StageDocument
    public var report: ImportReport
    /// The original bytes of the GDTF files the fragment's fixture types were read from, keyed by
    /// ``GDTFFixtureType/fileName`` (the same key as `VStagePackage.gdtfFiles`). The merge does not
    /// carry them: the app copies them into its package, so an MVR export can embed each unchanged
    /// GDTF byte for byte (the MVR spec requires an unchanged GDTF to be kept as is).
    public var gdtfFiles: [String: Data]

    public init(fragment: StageDocument, report: ImportReport, gdtfFiles: [String: Data] = [:]) {
        self.fragment = fragment; self.report = report; self.gdtfFiles = gdtfFiles
    }
}

/// Writes a document (or part of it) to one or more formats.
///
/// Exporters convert from model space into the format's space with
/// ``CoordinateConversion/inverse`` and report what the format cannot hold.
public protocol Exporter: Sendable {
    var formats: [InterchangeFormat] { get }

    func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport
}

/// What to export.
public enum ExportScope: Sendable, Hashable {
    /// All scene content.
    case document
    /// These nodes with their descendants (a selection).
    case nodes([NodeID])

    /// The scene nodes to export, in document (pre-order) order, each once. Unknown IDs and
    /// symbol content are ignored (symbol content is exported through the instances that place it).
    public func sceneNodeIDs(in document: StageDocument) -> [NodeID] {
        switch self {
        case .document:
            return document.sceneNodeIDs()
        case .nodes(let ids):
            let selected = Set(ids)
            var result: [NodeID] = []
            for id in document.sceneNodeIDs() {
                if selected.contains(id) || document.ancestorIDs(of: id).contains(where: selected.contains) { result.append(id) }
            }
            return result
        }
    }
}

public struct ExportOptions: Sendable, Hashable {
    /// The space to write in; nil = the format's native space (glTF metres Y-up, MVR mm Z-up).
    /// Unitless formats (OBJ, STL) need this from the user.
    public var targetSpace: SourceSpace?
    /// Include hidden nodes, layers and classes.
    public var includeHidden: Bool
    /// Format-specific settings, keyed `<format id>.<name>`.
    public var formatSettings: [String: String]
    /// The document's GDTF files by ``GDTFFixtureType/fileName`` (the app passes
    /// `VStagePackage.gdtfFiles`). The MVR exporter embeds them unchanged.
    public var gdtfFiles: [String: Data]

    public init(targetSpace: SourceSpace? = nil, includeHidden: Bool = false, formatSettings: [String: String] = [:],
                gdtfFiles: [String: Data] = [:]) {
        self.targetSpace = targetSpace; self.includeHidden = includeHidden; self.formatSettings = formatSettings
        self.gdtfFiles = gdtfFiles
    }
}

/// Failures that stop an import or export entirely. (Partial problems go in the report;
/// cancellation is `CancellationError`.)
public enum InterchangeError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No known format matches the file's extension or content.
    case unrecognizedFormat(fileName: String)
    /// The format is known but no importer or exporter for it is registered.
    case noImporter(formatID: String)
    case noExporter(formatID: String)
    /// The file could not be read (permissions, missing, I/O).
    case unreadable(fileName: String, reason: String)
    /// The file is not valid for its format (truncated, corrupt, wrong signature).
    case malformed(fileName: String, reason: String)
    /// A feature the importer cannot handle at all (an encrypted archive, a newer major version).
    case unsupported(String)

    public var description: String {
        switch self {
        case .unrecognizedFormat(let f): "“\(f)” is not a file format VisionStage can open."
        case .noImporter(let id): "No importer is available for \(id) files."
        case .noExporter(let id): "No exporter is available for \(id) files."
        case let .unreadable(f, reason): "“\(f)” could not be read: \(reason)"
        case let .malformed(f, reason): "“\(f)” is damaged or not a valid file: \(reason)"
        case .unsupported(let s): "Not supported: \(s)"
        }
    }
}
