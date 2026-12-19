//
//  ImportExportController.swift
//  VisionStage
//
//  The state of the Import and Export commands of one document window (card I-08). The views
//  only show it; every step lives here and in the pipelines, so it can be driven on a Mac by
//  AppLogicTests. Foundation and Observation only.
//

import Foundation
import Observation
import VisionStageCore
import VisionStageInterchange

@Observable
final class ImportExportController {
    enum ImportStage {
        case idle
        /// The file is open and its format known; the options sheet is showing.
        case options(ImportRequest, ImportSettings)
        case running(ImportRequest)
        /// The import ran; its report and what the merge will do are showing.
        case review(PreparedImport, ImportReportSummary)
        /// The import was merged into the document (one undo step).
        case done(ImportReportSummary)
        case failed(String)
    }

    enum ExportStage {
        case idle
        case choosing
        case running(InterchangeFormat)
        case done(ExportedFile, ImportReportSummary)
        case failed(String)
    }

    let editor: StageEditor
    let registry: FormatRegistry

    /// Shows the system file picker.
    var isPickingFile = false
    private(set) var importStage: ImportStage = .idle
    private(set) var exportStage: ExportStage = .idle
    /// 0…1 of the running import or export.
    private(set) var progress: Double = 0

    @ObservationIgnored private var access: SecurityScopedAccess?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The store revision the import under review was planned against. The document can change
    /// while the review shows (undo, the 3D space, another window): Apply plans again then, so
    /// "no changes" and "keep existing" are decided on the document as it is.
    @ObservationIgnored private var plannedRevision: Int?

    init(editor: StageEditor, registry: FormatRegistry = AppInterchange.registry) {
        self.editor = editor
        self.registry = registry
    }

    // MARK: Import

    /// The formats the file picker accepts.
    var importableFormats: [InterchangeFormat] { registry.importableFormats }

    var isImportSheetPresented: Bool {
        if case .idle = importStage { return false }
        return true
    }

    func beginImport() {
        guard !isBusy else { return }
        isPickingFile = true
    }

    /// The file picker's result.
    func filePicked(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            if let url = urls.first { open(url) }
        case .failure(let error as CocoaError) where error.code == .userCancelled:
            break
        case .failure(let error):
            importStage = .failed(ImportPipeline.message(for: error))
        }
    }

    /// Starts accessing the file and detects its format, then shows the options.
    func open(_ url: URL) {
        releaseFile()
        let access = SecurityScopedAccess(url)
        do {
            let request = try ImportPipeline.detect(url, registry: registry)
            self.access = access
            importStage = .options(request, ImportSettings.defaults(for: request.format, fileName: request.fileName))
        } catch {
            access.stop()
            importStage = .failed(ImportPipeline.message(for: error))
        }
    }

    /// Runs the import with the chosen settings, off the main actor, then shows the review.
    func runImport(_ settings: ImportSettings) {
        guard case .options(let request, _) = importStage else { return }
        importStage = .running(request)
        progress = 0
        // The store's document (the panel copy lags during a drag) and its revision.
        let document = editor.store.document
        let revision = editor.store.revision
        let registry = registry
        task = Task {
            let feed = ProgressFeed()
            // `where isBusy`: a finished stream still delivers its buffered value, which must not
            // overwrite the final 1.
            let watcher = Task { for await update in feed.updates where self.isBusy { self.progress = update.fractionCompleted } }
            defer { feed.finish(); watcher.cancel() }
            do {
                let prepared = try await ImportPipeline.run(request, settings: settings, document: document,
                                                            registry: registry, progress: feed.reporter)
                progress = 1
                plannedRevision = revision
                importStage = .review(prepared, ImportReportSummary(prepared))
            } catch is CancellationError {
                importStage = .idle
            } catch {
                importStage = .failed(ImportPipeline.message(for: error))
            }
            releaseFile()
            task = nil
        }
    }

    /// Merges the reviewed import into the document as one undo step.
    @discardableResult
    func applyImport() -> Bool {
        guard case .review(var prepared, var summary) = importStage else { return false }
        if plannedRevision != editor.store.revision {
            // Edited since the plan: plan again on the document as it is now.
            do {
                prepared = try ImportPipeline.replan(prepared, skipping: prepared.skipped, document: editor.store.document)
                summary = ImportReportSummary(prepared)
            } catch {
                importStage = .failed(ImportPipeline.message(for: error))
                return false
            }
        }
        if prepared.isNoOp {
            _ = ImportPipeline.apply(prepared, to: editor)  // keeps its GDTF files; changes nothing else
            importStage = .idle
            return true
        }
        guard ImportPipeline.apply(prepared, to: editor) else {
            importStage = .failed(editor.errorMessage ?? String(localized: "The import couldn’t be added to the document."))
            editor.errorMessage = nil
            return false
        }
        importStage = .done(summary)
        return true
    }

    /// Keeps (or stops keeping) the existing objects of one re-import loss kind as they are, and
    /// shows the import planned again.
    func setSkipped(_ kind: ReimportImpact.Kind, _ skip: Bool) {
        guard case .review(let prepared, _) = importStage else { return }
        var skipped = prepared.skipped
        if skip { skipped.insert(kind) } else { skipped.remove(kind) }
        guard skipped != prepared.skipped else { return }
        do {
            let again = try ImportPipeline.replan(prepared, skipping: skipped, document: editor.store.document)
            plannedRevision = editor.store.revision
            importStage = .review(again, ImportReportSummary(again))
        } catch {
            importStage = .failed(ImportPipeline.message(for: error))
        }
    }

    /// Cancels a running import, or closes the sheet at any other stage without changing the document.
    func cancelImport() {
        task?.cancel()
        if case .running = importStage { return }  // the task returns to .idle when it stops
        releaseFile()
        importStage = .idle
    }

    /// Waits for the running import or export (tests).
    func waitForTask() async {
        await task?.value
    }

    private func releaseFile() {
        access?.stop()
        access = nil
    }

    // MARK: Export

    /// The formats the export picker offers: every registered exporter, nothing else.
    var exportableFormats: [InterchangeFormat] { ExportPipeline.formats(in: registry) }

    var isExportSheetPresented: Bool {
        if case .idle = exportStage { return false }
        return true
    }

    func beginExport() {
        guard !isBusy else { return }
        exportStage = .choosing
    }

    /// Writes the export to a temporary file, then shows the share and save buttons.
    func runExport(_ format: InterchangeFormat, selectionOnly: Bool = false) {
        guard case .choosing = exportStage else { return }
        let scope: ExportScope = selectionOnly ? editor.selectedID.map { .nodes([$0]) } ?? .document : .document
        exportStage = .running(format)
        progress = 0
        let document = editor.document
        let registry = registry
        // The original GDTF files, embedded byte for byte by the MVR exporter (I-08b).
        let options = ExportOptions(gdtfFiles: editor.gdtfFiles(for: document))
        task = Task {
            let feed = ProgressFeed()
            // `where isBusy`: a finished stream still delivers its buffered value, which must not
            // overwrite the final 1.
            let watcher = Task { for await update in feed.updates where self.isBusy { self.progress = update.fractionCompleted } }
            defer { feed.finish(); watcher.cancel() }
            do {
                let file = try await ExportPipeline.run(document, scope: scope, format: format, registry: registry,
                                                        options: options, progress: feed.reporter)
                let summary = ImportReportSummary(report: file.report, fileName: file.fileName, formatName: format.name,
                                                  summary: nil, isNoOp: false)
                progress = 1
                exportStage = .done(file, summary)
            } catch is CancellationError {
                exportStage = .choosing
            } catch {
                exportStage = .failed(ImportPipeline.message(for: error))
            }
            task = nil
        }
    }

    func cancelExport() {
        task?.cancel()
        if case .running = exportStage { return }
        if case .done(let file, _) = exportStage { ExportPipeline.discard(file) }
        exportStage = .idle
    }

    // MARK: State

    var isBusy: Bool {
        if case .running = importStage { return true }
        if case .running = exportStage { return true }
        return false
    }
}
