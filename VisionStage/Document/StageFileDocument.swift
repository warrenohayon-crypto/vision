//
//  StageFileDocument.swift
//  VisionStage
//
//  The `.vstage` document for `DocumentGroup` (card F-08): reads and writes the package format of
//  VisionStageCore (F-03) through a directory `FileWrapper`, and owns the document's editor.
//

import SwiftUI
import Combine
import UniformTypeIdentifiers
import VisionStageCore

extension UTType {
    /// A VisionStage document: a `.vstage` package (a folder shown as one file). Declared as an
    /// exported type in `Info.plist`.
    nonisolated static let visionStageDocument = UTType(exportedAs: VStageFormat.typeIdentifier, conformingTo: .package)
}

/// One open `.vstage` document.
///
/// **Threads.** SwiftUI creates, reads and writes documents off the main actor, so the reading
/// and writing parts here are `nonisolated` and work on `Sendable` values only. The editor (and
/// its `@MainActor` `DocumentStore`) is created on the main actor the first time a view asks for
/// it. `snapshot` copies the document on the main actor; called on another thread it takes the
/// copy the editor keeps up to date (``StageEditor/onSaveSourceChange``) instead of waiting for
/// the main actor, which could deadlock if the main thread waits for that save. The copy is
/// encoded in `fileWrapper(snapshot:configuration:)`, off the main actor.
///
/// **Edited state.** SwiftUI marks the document edited, and autosaves it, from the window's
/// `UndoManager`; ``StageEditor`` registers each step of the store's history on it.
nonisolated final class StageFileDocument: ReferenceFileDocument, @unchecked Sendable {
    // @unchecked: `editorStorage` is only touched on the main actor; everything else is immutable.

    static var readableContentTypes: [UTType] { [.visionStageDocument] }

    /// What `fileWrapper(snapshot:configuration:)` encodes: the package (with the save time) and
    /// the store state it came from, to mark that state saved.
    struct Snapshot: Sendable {
        var package: VStagePackage
        var savePoint: DocumentStore.SavePoint
    }

    /// The package as it was opened. Its textures and GDTF files are written back on save.
    private let opened: VStagePackage
    /// Problems the reader found (missing files, validation issues). The document is still usable.
    let readProblems: [VStageReadProblem]

    @MainActor private var editorStorage: StageEditor?
    /// The editor's ``StageEditor/saveSource``, refreshed on the main actor after every change,
    /// for saves that start on another thread.
    private let latestSaveSource = LockedValue<StageEditor.SaveSource?>(nil)

    /// The document's editor (store, selection, undo bridge). Created on first use.
    @MainActor var editor: StageEditor {
        if let editorStorage { return editorStorage }
        let editor = StageEditor(document: opened.document, gdtfFiles: opened.gdtfFiles, resources: opened.textures)
        editorStorage = editor
        let latest = latestSaveSource
        editor.onSaveSourceChange = { [weak editor] in
            guard let editor else { return }
            latest.set(editor.saveSource)
        }
        latest.set(editor.saveSource)
        return editor
    }

    init(package: VStagePackage, readProblems: [VStageReadProblem] = []) {
        self.opened = package
        self.readProblems = readProblems
    }

    /// A new, empty document with one design layer.
    static func empty() -> StageFileDocument {
        var doc = StageDocument(info: DocumentInfo(title: String(localized: "New Event"), createdAt: Date()),
                                units: DocumentUnits(displayUnit: .meter, displayPrecision: 2))
        doc.layers = [DesignLayer(name: StageEditor.defaultLayerName)]
        return StageFileDocument(package: VStagePackage(document: doc))
    }

    /// A new document holding the demo rig (`SampleDocuments.showcaseDemoPackage()`, DEMO-02: truss
    /// grid on hoists, patched moving heads, deck, LED wall with its test pattern, line arrays,
    /// looks and cues, presentation views, a sheet and power circuits), its names in the language
    /// the UI runs in (CONTENT-01: English stage terms, French in French). The UI language is the
    /// first of the app's localizations matching the user's languages, as `ReportText` reads it.
    static func demo(language: String = Bundle.main.preferredLocalizations.first ?? "en") throws -> StageFileDocument {
        let package = try SampleDocuments.showcaseDemoPackage(createdAt: Date(),
                                                              language: SampleLanguage(languageIdentifier: language))
        return StageFileDocument(package: package)
    }

    // MARK: Reading

    init(configuration: ReadConfiguration) throws {
        let result = try Self.read(configuration.file)
        opened = result.package
        readProblems = result.problems
    }

    /// Reads a `.vstage` package from its folder wrapper (the same path on every platform).
    static func read(_ wrapper: FileWrapper) throws -> VStageReadResult {
        let contents: VStageFileContents
        do {
            contents = try VStageFileWrapper.contents(of: wrapper)
        } catch {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            return try VStageReader().read(contents)
        } catch {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedFailureReasonErrorKey: "\(error)"])
        }
    }

    // MARK: Writing

    func snapshot(contentType: UTType) throws -> Snapshot {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { makeSnapshot() }
        }
        if let source = latestSaveSource.value {
            return Snapshot(package: source.package(), savePoint: source.savePoint)
        }
        // No editor yet: no window has shown the document, so the main thread isn't waiting on
        // a save of it.
        return DispatchQueue.main.sync { MainActor.assumeIsolated { makeSnapshot() } }
    }

    /// The package to save: the editor's document (as it was before an open drag, see
    /// ``StageEditor/saveSource``), the opened textures with the LED wall content the document
    /// names (D1-02), and the GDTF files the document needs (those of the opened package and of
    /// its imports, I-08b).
    @MainActor func makeSnapshot() -> Snapshot {
        let source = editor.saveSource
        return Snapshot(package: source.package(), savePoint: source.savePoint)
    }

    /// What a save started off the main actor writes (tests).
    func backgroundSnapshot() -> Snapshot? {
        latestSaveSource.value.map { Snapshot(package: $0.package(), savePoint: $0.savePoint) }
    }

    /// The folder wrapper of `package` as a `.vstage` (the same path on every platform).
    static func wrapper(for package: VStagePackage) throws -> FileWrapper {
        let contents = try VStageWriter(appVersion: appVersion).fileContents(of: package)
        return VStageFileWrapper.wrapper(for: contents)
    }

    func fileWrapper(snapshot: Snapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = try Self.wrapper(for: snapshot.package)
        let savePoint = snapshot.savePoint
        Task { @MainActor in self.editor.markSaved(at: savePoint) }
        return wrapper
    }

    static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }()
}

/// A value shared between threads behind a lock.
nonisolated final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
}
