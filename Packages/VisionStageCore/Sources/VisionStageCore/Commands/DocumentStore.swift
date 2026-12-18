import Foundation
import Observation

/// Owns the open ``StageDocument``: applies commands, keeps undo and redo history, coalesces
/// drags into one undo step, tracks unsaved changes, and reports every change as a
/// ``DocumentChange`` so renderers can update incrementally.
///
/// ## Why a `@MainActor` class and not an actor
/// - SwiftUI views, gestures and RealityKit entity updates all run on the main actor on visionOS,
///   macOS and iPadOS. A main-actor store is read synchronously from `body` and from gesture
///   handlers; an actor would need `await` for every read, so a view could not render the current
///   document, and drag samples could interleave or land a frame late.
/// - Renderers must apply each diff before the next frame and in order; synchronous observer
///   callbacks on the main actor give that for free.
/// - The expensive work is not editing (commands touch a few nodes) but encoding and importing.
///   ``StageDocument`` is a `Sendable` value with copy-on-write storage, so autosave takes
///   ``document`` (an O(1) copy) plus ``savePoint`` and encodes on a background task, then calls
///   ``markSaved(at:)`` back on the main actor. Commands are `Sendable` too, so they can later be
///   sent to collaborators or produced by background scripts and applied here.
///
/// It conforms to `Observation.Observable` (written by hand, no SwiftUI import), so SwiftUI views
/// that read ``document``, ``canUndo`` or ``isDirty`` update automatically.
@MainActor
public final class DocumentStore: Observable {
    /// Why a change happened.
    public enum Origin: Sendable, Equatable {
        case apply, undo, redo
        /// ``cancelCoalescing()`` reverted an unfinished interaction.
        case cancel
        /// ``replaceDocument(_:isSaved:)`` swapped the whole document (open, revert): rebuild everything.
        case replace
    }

    /// One change, delivered to observers after the document has been updated.
    public struct ChangeEvent: Sendable {
        public let change: DocumentChange
        public let origin: Origin
        public let actionName: String
        public let revision: Int
    }

    /// Identifies a document state, for saving: see ``savePoint`` and ``markSaved(at:)``.
    public struct SavePoint: Hashable, Sendable {
        fileprivate let stateID: Int
    }

    public struct ObserverToken: Hashable, Sendable {
        fileprivate let id: Int
    }

    struct Step {
        var forward: any DocumentCommand
        var inverse: any DocumentCommand
    }

    struct Entry {
        /// The state the document is in after this entry; changes when a coalesced step is added.
        var stateID: Int
        var actionName: String
        var steps: [Step]
        var change: DocumentChange
    }

    // MARK: State

    private let registrar = ObservationRegistrar()
    private var storedDocument: StageDocument
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []
    /// State ID of the document below the bottom undo entry.
    private var baseStateID = 0
    private var savedStateID: Int? = 0
    private var lastStateID = 0
    private var openCoalescingKey: AnyHashable?
    private var storedRevision = 0
    private var storedLastEvent: ChangeEvent?
    private var observers: [Int: @MainActor (ChangeEvent) -> Void] = [:]
    private var lastObserverID = 0

    /// Maximum number of undo steps kept (at least 1).
    public var undoLimit: Int {
        didSet { withHistoryMutation { trimHistory() } }
    }

    public init(document: StageDocument = StageDocument(), undoLimit: Int = 500) {
        self.storedDocument = document
        self.undoLimit = undoLimit
    }

    // MARK: Observed properties

    /// The current document. Reading it is O(1) (copy-on-write).
    public var document: StageDocument {
        registrar.access(self, keyPath: \.document)
        return storedDocument
    }

    /// Increases with every change (apply, undo, redo, cancel, replace). Useful to schedule autosave.
    public var revision: Int {
        registrar.access(self, keyPath: \.document)
        return storedRevision
    }

    /// The most recent change event.
    public var lastEvent: ChangeEvent? {
        registrar.access(self, keyPath: \.document)
        return storedLastEvent
    }

    public var canUndo: Bool { accessHistory(); return !undoStack.isEmpty }
    public var canRedo: Bool { accessHistory(); return !redoStack.isEmpty }
    /// For "Undo <name>" menu items.
    public var undoActionName: String? { accessHistory(); return undoStack.last?.actionName }
    public var redoActionName: String? { accessHistory(); return redoStack.last?.actionName }
    public var undoCount: Int { accessHistory(); return undoStack.count }
    public var redoCount: Int { accessHistory(); return redoStack.count }
    /// True while a coalescing interaction (a drag) is open.
    public var isCoalescing: Bool { accessHistory(); return openCoalescingKey != nil }

    /// True when the document differs from the last saved state. Undoing back to the saved state
    /// makes it clean again.
    public var isDirty: Bool { accessHistory(); return savedStateID != currentStateID }

    /// The current state, to pass to ``markSaved(at:)`` once a save of this state has finished.
    public var savePoint: SavePoint { accessHistory(); return SavePoint(stateID: currentStateID) }

    private var currentStateID: Int { undoStack.last?.stateID ?? baseStateID }
    /// Key path observed by the history accessors.
    private var history: Int { 0 }

    // MARK: Editing

    /// Applies a command and records it for undo. On failure the document and history are unchanged.
    ///
    /// Pass the same `coalescingKey` for every sample of one interaction (for example the drag's
    /// gesture ID): they form one undo step until ``endCoalescing()``, an undo or redo, or a command
    /// with another key. Consecutive coalescible commands (``CoalescibleCommand``) are merged, so a
    /// long drag keeps one step, not one per frame.
    @discardableResult
    public func apply(_ command: any DocumentCommand, coalescingKey: AnyHashable? = nil) throws -> DocumentChange {
        let applied = try mutateDocument { try command.apply(to: &$0) }
        let step = Step(forward: command, inverse: applied.inverse)
        var actionName = command.actionName
        withHistoryMutation {
            redoStack.removeAll()
            if let key = coalescingKey, key == openCoalescingKey, var top = undoStack.popLast() {
                Self.append(step, to: &top.steps)
                top.change.formThen(applied.change)
                top.stateID = makeStateID()
                actionName = top.actionName
                undoStack.append(top)
            } else {
                openCoalescingKey = coalescingKey
                undoStack.append(Entry(stateID: makeStateID(), actionName: command.actionName, steps: [step], change: applied.change))
                trimHistory()
            }
        }
        publish(applied.change, origin: .apply, actionName: actionName)
        return applied.change
    }

    /// Closes the current coalescing interaction; the next command starts a new undo step.
    public func endCoalescing() {
        guard openCoalescingKey != nil else { return }
        withHistoryMutation { openCoalescingKey = nil }
    }

    /// Reverts the open coalescing interaction (e.g. a drag cancelled with Escape) and drops it
    /// from history without making it redoable. Returns nil if no interaction is open.
    @discardableResult
    public func cancelCoalescing() throws -> DocumentChange? {
        guard openCoalescingKey != nil, let entry = undoStack.last else { return nil }
        let applied = try mutateDocument { try Self.undoCommand(for: entry).apply(to: &$0) }
        withHistoryMutation {
            openCoalescingKey = nil
            undoStack.removeLast()
        }
        publish(applied.change, origin: .cancel, actionName: entry.actionName)
        return applied.change
    }

    /// Undoes the last step. Returns its change, or nil if there is nothing to undo.
    @discardableResult
    public func undo() throws -> DocumentChange? {
        endCoalescing()
        guard let entry = undoStack.last else { return nil }
        let applied = try mutateDocument { try Self.undoCommand(for: entry).apply(to: &$0) }
        withHistoryMutation {
            undoStack.removeLast()
            redoStack.append(entry)
        }
        publish(applied.change, origin: .undo, actionName: entry.actionName)
        return applied.change
    }

    /// Redoes the last undone step. Returns its change, or nil if there is nothing to redo.
    @discardableResult
    public func redo() throws -> DocumentChange? {
        endCoalescing()
        guard let entry = redoStack.last else { return nil }
        let applied = try mutateDocument { try CompositeCommand(entry.actionName, entry.steps.map(\.forward)).apply(to: &$0) }
        withHistoryMutation {
            redoStack.removeLast()
            undoStack.append(entry)
        }
        publish(applied.change, origin: .redo, actionName: entry.actionName)
        return applied.change
    }

    // MARK: Whole document

    /// Replaces the document (open, revert, import as new) and clears history.
    /// `isSaved` marks the new document as matching its file.
    public func replaceDocument(_ document: StageDocument, isSaved: Bool = true) {
        let old = storedDocument
        mutateDocument { $0 = document }
        withHistoryMutation {
            undoStack.removeAll()
            redoStack.removeAll()
            openCoalescingKey = nil
            baseStateID = makeStateID()
            savedStateID = isSaved ? baseStateID : nil
        }
        let oldIDs = Set(old.nodes.ids), newIDs = Set(document.nodes.ids)
        let change = DocumentChange(added: newIDs.subtracting(oldIDs), removed: oldIDs.subtracting(newIDs),
                                    changed: oldIDs.intersection(newIDs), tables: .all)
        publish(change, origin: .replace, actionName: "")
    }

    /// Forgets undo and redo history; the document and its saved state are unchanged.
    public func clearHistory() {
        withHistoryMutation {
            baseStateID = currentStateID
            undoStack.removeAll()
            redoStack.removeAll()
            openCoalescingKey = nil
        }
    }

    /// Records that `savePoint` (default: the current state) has been written to disk.
    /// Pass the save point captured when the save started, so edits made while an autosave was
    /// encoding keep the document dirty.
    public func markSaved(at savePoint: SavePoint? = nil) {
        withHistoryMutation { savedStateID = savePoint?.stateID ?? currentStateID }
    }

    // MARK: Observers

    /// Calls `handler` after every change, in order, on the main actor (for renderers).
    @discardableResult
    public func addChangeObserver(_ handler: @escaping @MainActor (ChangeEvent) -> Void) -> ObserverToken {
        lastObserverID += 1
        observers[lastObserverID] = handler
        return ObserverToken(id: lastObserverID)
    }

    public func removeChangeObserver(_ token: ObserverToken) {
        observers[token.id] = nil
    }

    // MARK: Internals

    private static func undoCommand(for entry: Entry) -> CompositeCommand {
        CompositeCommand(entry.actionName, entry.steps.reversed().map(\.inverse))
    }

    /// Appends a step, merging it into the previous one when both commands are coalescible.
    private static func append(_ step: Step, to steps: inout [Step]) {
        if let last = steps.last,
           let forward = last.forward as? any CoalescibleCommand,
           let mergedForward = forward.coalesced(with: step.forward),
           let laterInverse = step.inverse as? any CoalescibleCommand,
           // Inverse of (a then b) is inverse(b) then inverse(a).
           let mergedInverse = laterInverse.coalesced(with: last.inverse) {
            steps[steps.count - 1] = Step(forward: mergedForward, inverse: mergedInverse)
        } else {
            steps.append(step)
        }
    }

    private func makeStateID() -> Int {
        lastStateID += 1
        return lastStateID
    }

    private func trimHistory() {
        let limit = max(1, undoLimit)
        guard undoStack.count > limit else { return }
        let dropped = undoStack.prefix(undoStack.count - limit)
        baseStateID = dropped.last!.stateID
        undoStack.removeFirst(dropped.count)
    }

    private func mutateDocument<T>(_ body: (inout StageDocument) throws -> T) rethrows -> T {
        try registrar.withMutation(of: self, keyPath: \.document) { try body(&storedDocument) }
    }

    private func accessHistory() {
        registrar.access(self, keyPath: \.history)
    }

    private func withHistoryMutation(_ body: () -> Void) {
        registrar.withMutation(of: self, keyPath: \.history, body)
    }

    private func publish(_ change: DocumentChange, origin: Origin, actionName: String) {
        let event = registrar.withMutation(of: self, keyPath: \.document) { () -> ChangeEvent in
            storedRevision += 1
            let event = ChangeEvent(change: change, origin: origin, actionName: actionName, revision: storedRevision)
            storedLastEvent = event
            return event
        }
        for key in observers.keys.sorted() { observers[key]?(event) }
    }
}
