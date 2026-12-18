import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

nonisolated enum Paths {
    /// The repository root (this file is AppLogicTests/Tests/AppLogicTests/Support.swift).
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// A fixture of the mesh-import package (I-06): two 1 m cubes, 3 × 1 × 1 m in all.
    static func meshFixture(_ name: String) -> URL {
        root.appendingPathComponent("Packages/VisionStageMeshImport/Tests/VisionStageMeshImportTests/Fixtures/\(name)")
    }

    /// The official MVR sample (`basic_gdtf.mvr` from github.com/mvrdevelopment/spec), not
    /// committed: `VISIONSTAGE_MVR_SAMPLES=<folder> swift test`.
    static var mvrSample: URL? {
        guard let folder = ProcessInfo.processInfo.environment["VISIONSTAGE_MVR_SAMPLES"], !folder.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).appendingPathComponent("basic_gdtf.mvr")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func temporaryFile(_ name: String, contents: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AppLogicTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }
}

/// An editor on a document with one layer, wired to an undo manager like a document window.
@MainActor
func makeEditor(_ document: StageDocument? = nil) -> (StageEditor, UndoManager) {
    var doc = document ?? StageDocument()
    if document == nil { doc.layers = [DesignLayer(name: "Calque 1")] }
    let editor = StageEditor(document: doc)
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    editor.undoManager = undoManager
    return (editor, undoManager)
}

@MainActor
func grouped<T>(_ undoManager: UndoManager, _ body: () -> T) -> T {
    undoManager.beginUndoGrouping()
    defer { undoManager.endUndoGrouping() }
    return body()
}

// MARK: - A fake format, to check threading, cancellation and the registry-driven export picker

nonisolated extension InterchangeFormat {
    static let probe = InterchangeFormat(id: "probe", name: "Probe", fileExtensions: ["probe"],
                                         signatures: [.ascii("PROBE", strength: .strong)])
}

/// `Thread.isMainThread` is unavailable in async code; a synchronous helper may read it.
nonisolated func isOnMainThread() -> Bool { Thread.isMainThread }

/// Records where it ran. With `slow`, loops until cancelled.
nonisolated final class ProbeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _ranOnMainThread: [Bool] = []
    var ranOnMainThread: [Bool] { lock.withLock { _ranOnMainThread } }
    func record(_ main: Bool) { lock.withLock { _ranOnMainThread.append(main) } }
}

nonisolated struct ProbeImporter: Importer {
    var formats: [InterchangeFormat] { [.probe] }
    var log: ProbeLog
    var slow = false

    func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                    progress: ProgressReporter) async throws -> ImportResult {
        log.record(isOnMainThread())
        if slow {
            while true {
                try progress.report(0.5, phase: "Waiting")
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        var fragment = StageDocument()
        try fragment.add(StageNode(id: NodeID(UUID(uuidString: "6F1E3C0A-0000-4000-8000-000000000001")!), name: "Probe", kind: .group))
        var report = ImportReport(formatID: format.id, sourceName: url.lastPathComponent)
        report.converted("group")
        report.lost("light", message: "Light not supported")
        try progress.report(1, phase: "Done")
        return ImportResult(fragment: fragment, report: report)
    }
}

nonisolated struct ProbeExporter: Exporter {
    var formats: [InterchangeFormat] { [.probe] }
    var log: ProbeLog

    func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        log.record(isOnMainThread())
        let ids = scope.sceneNodeIDs(in: document)
        let names = ids.compactMap { document.node($0)?.name }
        try ("PROBE\n" + names.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        var report = ExportReport(formatID: format.id, sourceName: url.lastPathComponent)
        report.converted("node", count: ids.count)
        return report
    }
}
