//
//  ImportPipeline.swift
//  VisionStage
//
//  The steps of an import, without UI (card I-08): open the picked file, detect its format, run
//  the importer off the main actor with progress, plan the merge against the document, and apply
//  it as one undo step. Checked on the Mac by AppLogicTests.
//

import Foundation
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageInterchange

/// Access to a file picked outside the app's container (`fileImporter` hands out
/// security-scoped URLs). Held from the pick until the import ends, then stopped once.
nonisolated final class SecurityScopedAccess: @unchecked Sendable {
    // @unchecked: `isActive` is only read and written under `lock`.
    let url: URL
    private let lock = NSLock()
    private var isActive: Bool

    init(_ url: URL) {
        self.url = url
        // False for URLs that need no scope (inside the container, or in tests): nothing to stop.
        isActive = url.startAccessingSecurityScopedResource()
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        isActive = false
        url.stopAccessingSecurityScopedResource()
    }

    deinit { stop() }
}

/// A picked file whose format is known, before its options are chosen.
nonisolated struct ImportRequest: Sendable, Equatable {
    var url: URL
    /// The original file name. Deterministic IDs are derived from it, so a re-import of the same
    /// file updates its objects instead of duplicating them.
    var fileName: String
    var format: InterchangeFormat
}

/// An import that ran and is ready to be merged.
nonisolated struct PreparedImport: Sendable {
    var request: ImportRequest
    var settings: ImportSettings
    /// What the importer returned, unchanged (re-planning with other skipped kinds starts from it).
    var result: ImportResult
    /// The merge, with its new layer's ID fixed, so redo recreates the same layer.
    var command: ImportMergeCommand
    /// What the merge will do to the document it was planned against.
    var summary: MergeSummary
    /// Re-importing an unchanged file: nothing to apply.
    var isNoOp: Bool
    /// What the import would lose by replacing existing nodes (a re-import of an exported MVR),
    /// before any kind is skipped.
    var impact: ReimportImpact
    /// The kinds of ``impact`` whose existing nodes keep what they are.
    var skipped: Set<ReimportImpact.Kind>
    /// The original GDTF files to keep with the document: the import's, less those of fixture
    /// types dropped by ``skipped``.
    var gdtfFiles: [String: Data]
    /// The centring offset this import uses, and whether it came from a previous import.
    var originOffset: SIMD3<Double>?
    var reusedStoredOrigin: Bool

    var report: ImportReport { result.report }
}

/// A coalescing progress channel: the importer reports from any thread as often as it likes; the
/// UI reads only the newest value.
nonisolated struct ProgressFeed: Sendable {
    let updates: AsyncStream<InterchangeProgress>
    let reporter: ProgressReporter
    private let continuation: AsyncStream<InterchangeProgress>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: InterchangeProgress.self, bufferingPolicy: .bufferingNewest(1))
        updates = stream
        self.continuation = continuation
        reporter = ProgressReporter { continuation.yield($0) }
    }

    func finish() { continuation.finish() }
}

nonisolated enum ImportPipeline {
    /// The types the file picker accepts: one per extension of every importable format. MVR and
    /// GDTF have no system type, so they get the type the system assigns to their extension.
    static func contentTypes(for formats: [InterchangeFormat]) -> [UTType] {
        var types: [UTType] = []
        for ext in formats.flatMap(\.fileExtensions) {
            guard let type = UTType(filenameExtension: ext), !types.contains(type) else { continue }
            types.append(type)
        }
        return types
    }

    /// The format of a picked file, by content and extension, among the formats that have an importer.
    static func detect(_ url: URL, registry: FormatRegistry) throws -> ImportRequest {
        let format = try registry.importFormat(for: url)
        return ImportRequest(url: url, fileName: url.lastPathComponent, format: format)
    }

    /// Runs the importer and plans the merge against `document`, off the main actor. Throws
    /// `CancellationError` when the calling task is cancelled.
    @concurrent
    static func run(_ request: ImportRequest, settings: ImportSettings, document: StageDocument,
                    registry: FormatRegistry, progress: ProgressReporter = .none) async throws -> PreparedImport {
        let settings = settings.validated(against: document)
        let result = try await registry.importFile(at: request.url, format: request.format, options: settings.importOptions(),
                                                   progress: progress)
        try Task.checkCancellation()
        return try prepare(request, settings: settings, result: result, document: document)
    }

    /// Plans the merge of an import's result into `document`:
    /// - with a centring option, the offset is the one stored by the previous import of the same
    ///   file (if ``ImportSettings/reuseStoredOrigin``), else computed from the import's bounds,
    ///   and it is stored in the document by the merge;
    /// - the existing nodes of the `skipping` kinds keep what they are (``ReimportImpact``).
    static func prepare(_ request: ImportRequest, settings: ImportSettings, result: ImportResult, document: StageDocument,
                        skipping: Set<ReimportImpact.Kind> = []) throws -> PreparedImport {
        var options = settings.importOptions()
        var fragment = result.fragment
        var gdtfFiles = result.gdtfFiles

        var originOffset: SIMD3<Double>?
        var reused = false
        if settings.origin != .keep {
            let key = ImportOriginMemory.key(origin: settings.origin, formatID: request.format.id, fileName: request.fileName)
            let offset: SIMD3<Double>
            if settings.reuseStoredOrigin, let stored = ImportOriginMemory.decode(document.foreignData[key]) {
                offset = stored
                reused = true
            } else {
                offset = ImportOriginMemory.centringOffset(of: fragment, onFloor: settings.origin == .centreOnFloor)
            }
            options.originAlignment = .translate(offset)
            fragment.foreignData[key] = ImportOriginMemory.encode(offset)
            originOffset = offset
        }

        let impact = ReimportImpact(document: document, fragment: fragment)
        let skipping = skipping.intersection(impact.kinds)
        try impact.keepExisting(skipping, in: &fragment, gdtfFiles: &gdtfFiles, document: document)

        let command = ImportMergeCommand(fragment: fragment, options: options, sourceName: request.fileName,
                                         actionName: String(localized: "Import \(request.fileName)"))
        let plan = try command.plan(for: document)
        return PreparedImport(request: request, settings: settings, result: result, command: command,
                              summary: plan.summary, isNoOp: plan.isNoOp, impact: impact, skipped: skipping,
                              gdtfFiles: gdtfFiles, originOffset: originOffset, reusedStoredOrigin: reused)
    }

    /// The same import, planned again against `document` with other kinds skipped.
    static func replan(_ prepared: PreparedImport, skipping: Set<ReimportImpact.Kind>, document: StageDocument) throws -> PreparedImport {
        try prepare(prepared.request, settings: prepared.settings, result: prepared.result, document: document, skipping: skipping)
    }

    /// Merges the import into the editor's document as one undo step (registered on the window's
    /// undo manager), and keeps its original GDTF files with the document. Returns false, with
    /// the editor's error message set, if the merge failed.
    ///
    /// A no-op import changes nothing but still hands over its GDTF files: a document imported
    /// before the files were kept gets them this way, and saves them with its next change.
    @MainActor
    static func apply(_ prepared: PreparedImport, to editor: StageEditor) -> Bool {
        if !prepared.isNoOp {
            guard editor.perform(prepared.command) else { return false }
        }
        editor.addGDTFFiles(prepared.gdtfFiles)
        return true
    }

    /// A message for a failed import or export, in the UI language.
    static func message(for error: any Error) -> String {
        guard let error = error as? InterchangeError else {
            return (error as NSError).localizedDescription
        }
        switch error {
        case .unrecognizedFormat(let file):
            return String(localized: "“\(file)” isn’t a file format VisionStage can open.")
        case .noImporter(let id):
            return String(localized: "This version of the app can’t import \(id.uppercased()) files.")
        case .noExporter(let id):
            return String(localized: "This version of the app can’t export to \(id.uppercased()).")
        case let .unreadable(file, reason):
            return String(localized: "“\(file)” couldn’t be read: \(reason)")
        case let .malformed(file, reason):
            return String(localized: "“\(file)” is damaged or isn’t a valid file: \(reason)")
        case .unsupported(let what):
            return String(localized: "Not supported: \(ReportText.localized(what))")
        }
    }
}
