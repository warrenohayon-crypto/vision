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

    /// The document window's undo manager. Every undo step of the store is registered on it once,
    /// so the system's Undo/Redo and the document's edited state (autosave) follow the store.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Called when the selection changes (the 3D view moves its label and outline).
    @ObservationIgnored var onSelectionChange: ((NodeID?) -> Void)?

    /// The open interaction's key and action name, once it has applied a change: its undo step is
    /// registered on the undo manager when it ends, so a cancelled one leaves nothing behind.
    @ObservationIgnored private var openInteraction: (key: AnyHashable, actionName: String)?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?

    init(store: DocumentStore) {
        self.store = store
        document = store.document
        observer = store.addChangeObserver { [weak self] _ in self?.storeChanged() }
        refresh()
    }

    convenience init(document: StageDocument) {
        self.init(store: DocumentStore(document: document))
    }

    // MARK: Commands

    /// Applies one command as its own undo step. Returns false (and sets ``errorMessage``) if it failed.
    @discardableResult
    func perform(_ command: any DocumentCommand) -> Bool {
        // The store closes an open interaction when another command arrives: register it first.
        closeInteraction()
        do {
            _ = try store.apply(command)
        } catch {
            errorMessage = "\(command.actionName) : \(error)"
            return false
        }
        registerUndoStep(command.actionName)
        return true
    }

    // MARK: Interactions (drags)

    /// Applies one sample of an interaction. All samples with the same `key` form one undo step,
    /// registered when ``endInteraction(_:)`` runs; ``cancelInteraction(_:)`` reverts them.
    @discardableResult
    func update(_ command: any DocumentCommand, interaction key: AnyHashable) -> Bool {
        if let open = openInteraction, open.key != key { closeInteraction() }
        do {
            _ = try store.apply(command, coalescingKey: key)
        } catch {
            errorMessage = "\(command.actionName) : \(error)"
            return false
        }
        if openInteraction == nil { openInteraction = (key, command.actionName) }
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
        if store.isCoalescing { _ = try? store.cancelCoalescing() }
        refresh()
    }

    private func closeInteraction() {
        guard let open = openInteraction else { return }
        openInteraction = nil
        store.endCoalescing()
        registerUndoStep(open.actionName)
        refresh()
    }

    // MARK: Undo and redo

    /// Undoes through the undo manager when it has the step (so both stay in step), else directly.
    func undo() {
        closeInteraction()
        if let undoManager, undoManager.canUndo {
            undoManager.undo()
        } else {
            _ = try? store.undo()
        }
    }

    func redo() {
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
        closeInteraction()
        guard (try? store.undo()) != nil else { return }
        undoManager?.registerUndo(withTarget: self) { $0.redoFromManager(actionName) }
        undoManager?.setActionName(actionName)
    }

    /// Runs inside `UndoManager.redo()`: what it registers becomes the undo action again.
    private func redoFromManager(_ actionName: String) {
        closeInteraction()
        guard (try? store.redo()) != nil else { return }
        undoManager?.registerUndo(withTarget: self) { $0.undoFromManager(actionName) }
        undoManager?.setActionName(actionName)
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
    }
}
