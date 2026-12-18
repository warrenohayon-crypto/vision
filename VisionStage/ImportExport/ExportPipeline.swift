//
//  ExportPipeline.swift
//  VisionStage
//
//  The steps of an export, without UI (card I-08). The formats offered are exactly the registry's
//  exporters, so MVR (I-03), USDZ and glTF (I-07) appear once they are registered in
//  `AppInterchange`. The file is written to a temporary folder, then shared or saved by the UI.
//  Checked on the Mac by AppLogicTests.
//

import Foundation
import VisionStageCore
import VisionStageInterchange

/// A written export, ready for the share sheet or the save panel.
nonisolated struct ExportedFile: Sendable {
    var url: URL
    var format: InterchangeFormat
    var report: ExportReport
    /// Files written beside the main one (an OBJ's `.mtl`), in name order. They must travel with it.
    var companions: [URL] = []
    var fileName: String { url.lastPathComponent }
    /// The main file first, then its companions.
    var allURLs: [URL] { [url] + companions }
}

nonisolated enum ExportPipeline {
    /// The formats the user can export to, in registry order.
    static func formats(in registry: FormatRegistry) -> [InterchangeFormat] {
        registry.exportableFormats
    }

    /// A file name for the document in `format`: the event title, without characters that file
    /// systems reject.
    static func fileName(title: String, format: InterchangeFormat) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        var base = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "VisionStage" }
        guard let ext = format.preferredExtension else { return base }
        return base + "." + ext
    }

    /// Writes the export into a new temporary folder, off the main actor.
    @concurrent
    static func run(_ document: StageDocument, scope: ExportScope = .document, format: InterchangeFormat,
                    registry: FormatRegistry, options: ExportOptions = ExportOptions(),
                    progress: ProgressReporter = .none) async throws -> ExportedFile {
        guard registry.exporter(for: format) != nil else { throw InterchangeError.noExporter(formatID: format.id) }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(title: document.info.title, format: format))
        do {
            let report = try await registry.exportFile(document, scope: scope, to: url, format: format,
                                                       options: options, progress: progress)
            let written = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let companions = written.filter { $0.lastPathComponent != url.lastPathComponent }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            return ExportedFile(url: url, format: format, report: report, companions: companions)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Deletes an export's temporary folder once it has been shared or saved.
    static func discard(_ file: ExportedFile) {
        try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
    }
}
