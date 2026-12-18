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
    var result: ImportResult
    /// The merge, with its new layer's ID fixed, so redo recreates the same layer.
    var command: ImportMergeCommand
    /// What the merge will do to the document it was planned against.
    var summary: MergeSummary
    /// Re-importing an unchanged file: nothing to apply.
    var isNoOp: Bool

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
        let options = settings.importOptions()
        let result = try await registry.importFile(at: request.url, format: request.format, options: options, progress: progress)
        try Task.checkCancellation()
        var command = ImportMergeCommand(result, options: options, sourceName: request.fileName)
        command.actionName = "Importer \(request.fileName)"
        let plan = try command.plan(for: document)
        return PreparedImport(request: request, settings: settings, result: result, command: command,
                              summary: plan.summary, isNoOp: plan.isNoOp)
    }

    /// Merges the import into the editor's document as one undo step (registered on the window's
    /// undo manager). Returns false, with the editor's error message set, if the merge failed.
    @MainActor
    static func apply(_ prepared: PreparedImport, to editor: StageEditor) -> Bool {
        editor.perform(prepared.command)
    }

    /// A French message for a failed import or export.
    static func message(for error: any Error) -> String {
        guard let error = error as? InterchangeError else {
            return (error as NSError).localizedDescription
        }
        switch error {
        case .unrecognizedFormat(let file):
            return "« \(file) » n’est pas un format de fichier que VisionStage sait ouvrir."
        case .noImporter(let id):
            return "Cette version de l’app ne sait pas importer les fichiers \(id.uppercased())."
        case .noExporter(let id):
            return "Cette version de l’app ne sait pas exporter en \(id.uppercased())."
        case let .unreadable(file, reason):
            return "« \(file) » n’a pas pu être lu : \(reason)"
        case let .malformed(file, reason):
            return "« \(file) » est endommagé ou n’est pas un fichier valide : \(reason)"
        case .unsupported(let what):
            return "Non pris en charge : \(what)"
        }
    }
}
