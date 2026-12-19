//
//  StageEditor.swift
//  VisionStage
//
//  The editing state of one open document (card F-08): its `DocumentStore`, the selection, the
//  bridge from the store's undo history to the window's `UndoManager`, and the copy of the
//  document the control panel reads. Foundation and Observation only, so it can be checked on
//  a Mac.
//

import Foundation
import Observation
import VisionStageCore

@Observable
final class StageEditor {
    /// The document and its command history. The 3D renderer follows it directly.
    let store: DocumentStore

    /// The document as the control panel shows it. Updated after every change, except the
    /// samples of an open interaction (a 3D drag): those update the 3D view only, and the panel
    /// catches up when the drag ends or is cancelled (P0-09). Views read this, never
    /// `store.document`, so a drag doesn't re-render the panel on every frame.
    private(set) var document: StageDocument
    /// Mirrors of the store's history, refreshed with ``document``.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isDirty = false

    /// The selected scene node (P0-05: selection by ID). Cleared when the node goes away.
    var selectedID: NodeID? {
        didSet { if selectedID != oldValue { onSelectionChange?(selectedID) } }
    }

    /// The last command that failed, for an alert.
    var errorMessage: String?

    /// True while a client presentation runs (P3-02): commands, drags and undo or redo (the
    /// window's buttons, and the undo manager: Edit menu, ⌘Z, the iPad's gestures) leave the
    /// document alone, so nobody can change things in front of a client. An undo or redo the
    /// undo manager carries out meanwhile is recorded as skipped and put back when the lock ends,
    /// so its history stays in step with the store's.
    var isEditingLocked = false {
        didSet { if oldValue && !isEditingLocked { restoreSkippedHistory() } }
    }
    /// Undo-manager steps skipped while locked, oldest first: true for an undo, false for a redo.
    @ObservationIgnored private var skippedHistory: [Bool] = []

    /// The document window's undo manager. Every undo step of the store is registered on it once,
    /// so the system's Undo/Redo and the document's edited state (autosave) follow the store.
    /// Setting another one (or nil: the window closed, or File › Revert gave it a new document)
    /// takes this editor's steps off the old one, which would otherwise undo a document nobody
    /// shows or saves. The manager keeps as many steps as the store (``DocumentStore/undoLimit``),
    /// so Undo is never offered for a step the store has already dropped.
    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet {
            guard oldValue !== undoManager else { return }
            oldValue?.removeAllActions(withTarget: self)
            skippedHistory.removeAll()
            undoManager?.levelsOfUndo = store.undoLimit
        }
    }
    /// Called when the selection changes (the 3D view moves its label and outline).
    @ObservationIgnored var onSelectionChange: ((NodeID?) -> Void)?

    /// The open interaction's key and action name, once it has applied a change: its undo step is
    /// registered on the undo manager when it ends, so a cancelled one leaves nothing behind.
    @ObservationIgnored private var openInteraction: (key: AnyHashable, actionName: String)?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    /// The document and save point before the open interaction's first sample: what a save
    /// writes while it runs (see ``saveSource``). Cleared when it ends or is cancelled.
    @ObservationIgnored private var interactionBase: (document: StageDocument, savePoint: DocumentStore.SavePoint)?
    /// Called on the main actor whenever ``saveSource`` may have changed (the document file keeps
    /// a copy for saves that start off the main actor).
    @ObservationIgnored var onSaveSourceChange: (() -> Void)?

    /// The original `.gdtf` files the document's fixture types came from, by
    /// ``GDTFFixtureType/fileName`` (card I-08b): those of the opened package, then every file an
    /// import brought in. Additive and outside the undo history: what is saved and exported is
    /// chosen by ``gdtfFiles(for:)``, so undoing an import drops its files from the next save
    /// without forgetting them for redo.
    @ObservationIgnored private(set) var gdtfLibrary: [String: Data] { didSet { onSaveSourceChange?() } }
    /// The files of the opened package, written back whether or not a fixture type names them.
    @ObservationIgnored private let openedGDTFNames: Set<String>

    /// The package's resource files (`textures/`) by name: those of the opened package, then
    /// every image or video given to an LED wall (card D1-02). Additive and outside the undo
    /// history, like ``gdtfLibrary``; ``resourceFiles(for:)`` chooses what is saved.
    @ObservationIgnored var resourceLibrary: [String: Data] { didSet { onSaveSourceChange?() } }
    /// The resource files of the opened package, written back whether or not a wall names them.
    @ObservationIgnored let openedResourceNames: Set<String>
    /// Where ``resourceURL(_:)`` writes resource files for the renderer, made on first use.
    @ObservationIgnored var resourceCacheFolder: URL?

    init(store: DocumentStore, gdtfFiles: [String: Data] = [:], resources: [String: Data] = [:]) {
        self.store = store
        gdtfLibrary = gdtfFiles
        openedGDTFNames = Set(gdtfFiles.keys)
        resourceLibrary = resources
        openedResourceNames = Set(resources.keys)
        document = store.document
        observer = store.addChangeObserver { [weak self] _ in self?.storeChanged() }
        refresh()
    }

    convenience init(document: StageDocument, gdtfFiles: [String: Data] = [:], resources: [String: Data] = [:]) {
        self.init(store: DocumentStore(document: document), gdtfFiles: gdtfFiles, resources: resources)
    }

    // MARK: GDTF files

    /// Keeps the original bytes of imported GDTF files. A file with the same name as one already
    /// held replaces it: the newest import wins (its fixture types were upserted with it).
    func addGDTFFiles(_ files: [String: Data]) {
        gdtfLibrary.merge(files) { _, new in new }
    }

    /// The GDTF files that belong in `document`'s package or MVR export: every file of the opened
    /// package, plus each held file a fixture type of `document` names. A file only an undone
    /// import referenced is left out, so nothing dangling is saved.
    func gdtfFiles(for document: StageDocument) -> [String: Data] {
        Self.gdtfFiles(for: document, library: gdtfLibrary, opened: openedGDTFNames)
    }

    /// ``gdtfFiles(for:)`` on any thread, from a copy of the library.
    nonisolated static func gdtfFiles(for document: StageDocument, library: [String: Data], opened: Set<String>) -> [String: Data] {
        var names = opened
        for type in document.fixtureTypes.values where !type.fileName.isEmpty { names.insert(type.fileName) }
        return pick(names, from: library)
    }

    // MARK: Saving

    /// Everything a save needs, as values: built on the main actor, encoded on any thread.
    nonisolated struct SaveSource: Sendable {
        var document: StageDocument
        var savePoint: DocumentStore.SavePoint
        var gdtfLibrary: [String: Data]
        var openedGDTFNames: Set<String>
        var resourceLibrary: [String: Data]
        var openedResourceNames: Set<String>

        /// The package to write, stamped with the save time (the writer never stamps times, F-03).
        func package(modifiedAt: Date = Date()) -> VStagePackage {
            var doc = document
            doc.info.modifiedAt = modifiedAt
            return VStagePackage(document: doc,
                                 textures: StageEditor.resourceFiles(for: doc, library: resourceLibrary, opened: openedResourceNames),
                                 gdtfFiles: StageEditor.gdtfFiles(for: doc, library: gdtfLibrary, opened: openedGDTFNames))
        }
    }

    /// What a save writes now. During an open interaction (a drag) that is the document as it was
    /// before it, with that state's save point: an autosave then can't write a position the drag
    /// may still cancel and mark it saved (the drag adds its undo step, and makes the document
    /// edited, only when it ends).
    var saveSource: SaveSource {
        let base = store.isCoalescing ? interactionBase : nil
        return SaveSource(document: base?.document ?? store.document,
                          savePoint: base?.savePoint ?? store.savePoint,
                          gdtfLibrary: gdtfLibrary, openedGDTFNames: openedGDTFNames,
                          resourceLibrary: resourceLibrary, openedResourceNames: openedResourceNames)
    }

    // MARK: Commands

    /// Applies one command as its own undo step. Returns false (and sets ``errorMessage``) if it failed.
    @discardableResult
    func perform(_ command: any DocumentCommand) -> Bool {
        guard !isEditingLocked else { return false }
        // The store closes an open interaction when another command arrives: register it first.
        closeInteraction()
        let actionName = CommandNames.localized(command.actionName)
        do {
            _ = try store.apply(command)
        } catch {
            errorMessage = String(localized: "\(actionName): \(String(describing: error))", comment: "An edit that failed: the edit’s name, then the reason.")
            return false
        }
        registerUndoStep(actionName)
        return true
    }

    // MARK: Interactions (drags)

    /// Applies one sample of an interaction. All samples with the same `key` form one undo step,
    /// registered when ``endInteraction(_:)`` runs; ``cancelInteraction(_:)`` reverts them.
    @discardableResult
    func update(_ command: any DocumentCommand, interaction key: AnyHashable) -> Bool {
        guard !isEditingLocked else { return false }
        if let open = openInteraction, open.key != key { closeInteraction() }
        let actionName = CommandNames.localized(command.actionName)
        let opening = openInteraction == nil
        if opening { interactionBase = (store.document, store.savePoint) }
        do {
            _ = try store.apply(command, coalescingKey: key)
        } catch {
            if opening { interactionBase = nil }
            errorMessage = String(localized: "\(actionName): \(String(describing: error))", comment: "An edit that failed: the edit’s name, then the reason.")
            return false
        }
        if opening { openInteraction = (key, actionName) }
        return true
    }

    /// Ends the interaction `key` (if it changed anything): one undo step, and the panel updates.
    func endInteraction(_ key: AnyHashable) {
        guard openInteraction?.key == key else { return }
        closeInteraction()
    }

    /// Reverts the interaction `key` without leaving an undo or redo step.
    func cancelInteraction(_ key: AnyHashable) {
        guard openInteraction?.key == key else { return }
        openInteraction = nil
        interactionBase = nil
        if store.isCoalescing { _ = try? store.cancelCoalescing() }
        refresh()
    }

    private func closeInteraction() {
        guard let open = openInteraction else { return }
        openInteraction = nil
        interactionBase = nil
        store.endCoalescing()
        registerUndoStep(open.actionName)
        refresh()
    }

    // MARK: Undo and redo

    /// Undoes through the undo manager when it has the step (so both stay in step), else directly.
    func undo() {
        guard !isEditingLocked else { return }
        closeInteraction()
        if let undoManager, undoManager.canUndo {
            undoManager.undo()
        } else {
            _ = try? store.undo()
        }
    }

    func redo() {
        guard !isEditingLocked else { return }
        closeInteraction()
        if let undoManager, undoManager.canRedo {
            undoManager.redo()
        } else {
            _ = try? store.redo()
        }
    }

    private func registerUndoStep(_ actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.undoFromManager(actionName) }
        undoManager.setActionName(actionName)
    }

    /// Runs inside `UndoManager.undo()`: what it registers becomes the redo action.
    private func undoFromManager(_ actionName: String) {
        if isEditingLocked {
            // Leave the store alone; the redo stack gets a twin that puts this step back.
            skippedHistory.append(true)
            undoManager?.registerUndo(withTarget: self) { $0.unskipUndo(actionName) }
            undoManager?.setActionName(actionName)
            return
        }
        closeInteraction()
        guard (try? store.undo()) != nil else { return }
        undoManager?.registerUndo(withTarget: self) { $0.redoFromManager(actionName) }
        undoManager?.setActionName(actionName)
    }

    /// Runs inside `UndoManager.redo()`: what it registers becomes the undo action again.
    private func redoFromManager(_ actionName: String) {
        if isEditingLocked {
            skippedHistory.append(false)
            undoManager?.registerUndo(withTarget: self) { $0.unskipRedo(actionName) }
            undoManager?.setActionName(actionName)
            return
        }
        closeInteraction()
        guard (try? store.redo()) != nil else { return }
        undoManager?.registerUndo(withTarget: self) { $0.undoFromManager(actionName) }
        undoManager?.setActionName(actionName)
    }

    /// Runs as a redo of an undo skipped while locked: the undo step goes back, the store is untouched.
    private func unskipUndo(_ actionName: String) {
        if skippedHistory.last == true { skippedHistory.removeLast() }
        undoManager?.registerUndo(withTarget: self) { $0.undoFromManager(actionName) }
        undoManager?.setActionName(actionName)
    }

    /// Runs as an undo of a redo skipped while locked: the redo step goes back, the store is untouched.
    private func unskipRedo(_ actionName: String) {
        if skippedHistory.last == false { skippedHistory.removeLast() }
        undoManager?.registerUndo(withTarget: self) { $0.redoFromManager(actionName) }
        undoManager?.setActionName(actionName)
    }

    /// When the lock ends, undoes the undo manager's skipped steps, newest first, so its history
    /// matches the store's again.
    private func restoreSkippedHistory() {
        guard let undoManager else { skippedHistory.removeAll(); return }
        while let last = skippedHistory.last {
            let count = skippedHistory.count
            if last {
                guard undoManager.canRedo else { break }
                undoManager.redo()
            } else {
                guard undoManager.canUndo else { break }
                undoManager.undo()
            }
            if skippedHistory.count == count { break }   // not one of ours: stop rather than loop
        }
        skippedHistory.removeAll()
    }

    // MARK: Saving

    /// Records that the state captured at `savePoint` was written.
    func markSaved(at savePoint: DocumentStore.SavePoint) {
        store.markSaved(at: savePoint)
        refresh()
    }

    // MARK: Change handling

    private func storeChanged() {
        if let id = selectedID, !store.document.isInScene(id) { selectedID = nil }
        if !store.isCoalescing { refresh() }
    }

    private func refresh() {
        document = store.document
        canUndo = store.canUndo
        canRedo = store.canRedo
        isDirty = store.isDirty
        onSaveSourceChange?()
    }
}
