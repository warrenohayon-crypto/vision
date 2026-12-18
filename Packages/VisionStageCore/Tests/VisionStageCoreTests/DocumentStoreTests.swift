import Foundation
import Observation
import Testing
@testable import VisionStageCore

@MainActor
@Suite("Document store")
struct DocumentStoreTests {
    let rig: StageDocument
    let deck: NodeID
    let light: NodeID

    init() throws {
        rig = try SampleDocuments.demoRig()
        deck = try #require(rig.id(named: "Main deck"))
        light = try #require(rig.id(named: "Work light"))
    }

    private func move(_ id: NodeID, x: Double) -> SetTransformsCommand {
        .setTransform(StageTransform(translation: SIMD3(x, 0, 0)), of: id)
    }

    @Test func applyUndoRedo() throws {
        let store = DocumentStore(document: rig)
        #expect(!store.canUndo && !store.canRedo && !store.isDirty)

        try store.apply(move(deck, x: 1))
        let afterMove = store.document
        try store.apply(DeleteNodesCommand([light]))
        #expect(store.undoActionName == "Delete")
        #expect(store.undoCount == 2)

        let undoChange = try #require(try store.undo())
        #expect(undoChange.added == [light])
        #expect(store.document == afterMove)
        #expect(store.redoActionName == "Delete")

        try store.undo()
        #expect(store.document == rig)
        #expect(!store.canUndo)
        #expect(try store.undo() == nil)

        try store.redo()
        try store.redo()
        #expect(store.document.node(light) == nil)
        #expect(try store.redo() == nil)
    }

    @Test func newCommandClearsRedo() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1))
        try store.undo()
        #expect(store.canRedo)
        try store.apply(move(deck, x: 2))
        #expect(!store.canRedo)
    }

    @Test func failedCommandChangesNothing() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1))
        try store.undo()
        let revision = store.revision
        #expect(throws: DocumentError.self) { try store.apply(DeleteNodesCommand([NodeID()])) }
        #expect(store.document == rig)
        #expect(store.canRedo, "a failed command does not clear redo")
        #expect(store.undoCount == 0)
        #expect(store.revision == revision)
    }

    // MARK: Coalescing

    @Test func dragCoalescesIntoOneStep() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(light, x: -1))
        let beforeDrag = store.document
        for i in 1...120 { try store.apply(move(deck, x: Double(i) * 0.01), coalescingKey: "drag-1") }
        #expect(store.undoCount == 2)
        #expect(store.isCoalescing)
        let dragEntry = try #require(storeEntrySteps(store))
        #expect(dragEntry == 1, "coalescible samples merge into one step")
        let finalDoc = store.document

        try store.undo()
        #expect(store.document == beforeDrag)
        #expect(!store.isCoalescing)
        try store.redo()
        #expect(store.document == finalDoc)
    }

    @Test func coalescingMixedCommandsStillUndoesExactly() throws {
        let store = DocumentStore(document: rig)
        let key = "gesture"
        try store.apply(move(deck, x: 1), coalescingKey: key)
        try store.apply(SetLayerCommand(rig.layer(named: "Lighting")!.id, of: [deck]), coalescingKey: key)
        try store.apply(move(deck, x: 2), coalescingKey: key)
        try store.apply(move(light, x: 3), coalescingKey: key)
        #expect(store.undoCount == 1)
        #expect(storeEntrySteps(store) == 3)
        let final = store.document
        try store.undo()
        #expect(store.document == rig)
        try store.redo()
        #expect(store.document == final)
    }

    @Test func coalescingEndsOnEndKeyChangeOrPlainCommand() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1), coalescingKey: "a")
        try store.apply(move(deck, x: 2), coalescingKey: "a")
        store.endCoalescing()
        try store.apply(move(deck, x: 3), coalescingKey: "a")
        #expect(store.undoCount == 2)
        try store.apply(move(deck, x: 4), coalescingKey: "b")
        #expect(store.undoCount == 3)
        try store.apply(move(deck, x: 5))
        try store.apply(move(deck, x: 6), coalescingKey: "b")
        #expect(store.undoCount == 5)
        #expect(store.undoActionName == "Move")
    }

    @Test func cancelRevertsTheOpenInteraction() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(light, x: 7))
        let before = store.document
        for i in 1...10 { try store.apply(move(deck, x: Double(i)), coalescingKey: "drag") }
        var events: [DocumentStore.Origin] = []
        store.addChangeObserver { events.append($0.origin) }
        let change = try #require(try store.cancelCoalescing())
        #expect(change.changed == [deck])
        #expect(store.document == before)
        #expect(!store.canRedo)
        #expect(store.undoCount == 1)
        #expect(events == [.cancel])
        #expect(try store.cancelCoalescing() == nil)
    }

    // MARK: Dirty flag

    @Test func dirtyTracksTheSavedState() throws {
        let store = DocumentStore(document: rig)
        #expect(!store.isDirty)
        try store.apply(move(deck, x: 1))
        #expect(store.isDirty)
        try store.undo()
        #expect(!store.isDirty, "back at the saved state")
        try store.redo()
        #expect(store.isDirty)
        store.markSaved()
        #expect(!store.isDirty)
        try store.undo()
        #expect(store.isDirty)
        try store.apply(move(deck, x: 2))
        #expect(store.isDirty, "the saved state is no longer reachable")
        try store.undo()
        #expect(store.isDirty)
    }

    @Test func autosaveSavePointKeepsLaterEditsDirty() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1))
        let point = store.savePoint
        let snapshot = store.document          // encoded off the main actor in the app
        try store.apply(move(deck, x: 2))      // the user keeps editing meanwhile
        store.markSaved(at: point)
        #expect(store.isDirty)
        try store.undo()
        #expect(!store.isDirty)
        #expect(store.document == snapshot)
    }

    @Test func coalescingIntoTheSavedStepMakesItDirty() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1), coalescingKey: "drag")
        store.markSaved()
        try store.apply(move(deck, x: 2), coalescingKey: "drag")
        #expect(store.isDirty)
    }

    @Test func replaceDocumentResetsHistory() throws {
        let store = DocumentStore(document: rig)
        try store.apply(move(deck, x: 1))
        var events: [DocumentStore.ChangeEvent] = []
        store.addChangeObserver { events.append($0) }
        store.replaceDocument(StageDocument(), isSaved: true)
        #expect(!store.canUndo && !store.isDirty)
        #expect(events.first?.origin == .replace)
        #expect(events.first?.change.removed.count == rig.nodeCount)
        store.replaceDocument(rig, isSaved: false)
        #expect(store.isDirty, "an unsaved import is dirty")
        #expect(events.last?.change.added.count == rig.nodeCount)
    }

    @Test func undoLimitDropsOldestSteps() throws {
        let store = DocumentStore(document: rig, undoLimit: 3)
        for i in 1...5 { try store.apply(move(deck, x: Double(i))) }
        #expect(store.undoCount == 3)
        store.markSaved()
        while store.canUndo { try store.undo() }
        #expect(store.document.node(deck)?.transform.translation == SIMD3(2, 0, 0))
        #expect(store.isDirty)
        while store.canRedo { try store.redo() }
        #expect(!store.isDirty)
        store.clearHistory()
        #expect(!store.canUndo && !store.canRedo && !store.isDirty)
    }

    // MARK: Observation and observers

    @Test func observersGetEveryChangeInOrder() throws {
        let store = DocumentStore(document: rig)
        var events: [DocumentStore.ChangeEvent] = []
        let token = store.addChangeObserver { events.append($0) }
        try store.apply(DeleteNodesCommand([light]))
        try store.undo()
        try store.redo()
        #expect(events.map(\.origin) == [.apply, .undo, .redo])
        #expect(events.map(\.revision) == [1, 2, 3])
        #expect(events[0].change.removed == [light])
        #expect(events[1].change.added == [light])
        #expect(events.allSatisfy { $0.actionName == "Delete" })
        #expect(store.lastEvent?.revision == 3)
        store.removeChangeObserver(token)
        try store.undo()
        #expect(events.count == 3)
    }

    @Test func coalescedEventsCarryTheStepName() throws {
        let store = DocumentStore(document: rig)
        var names: [String] = []
        store.addChangeObserver { names.append($0.actionName) }
        try store.apply(SetTransformsCommand.setTransform(.identity, of: deck, actionName: "Drag"), coalescingKey: 1)
        try store.apply(SetTransformsCommand.setTransform(.identity, of: deck, actionName: "Other"), coalescingKey: 1)
        #expect(names == ["Drag", "Drag"])
    }

    @Test func observationTrackingFires() throws {
        let store = DocumentStore(document: rig)
        let documentChanged = Flag(), historyChanged = Flag()
        withObservationTracking { _ = store.document } onChange: { documentChanged.set() }
        withObservationTracking { _ = store.canUndo } onChange: { historyChanged.set() }
        try store.apply(move(deck, x: 1))
        #expect(documentChanged.value)
        #expect(historyChanged.value)
    }

    /// Number of steps in the top undo entry (white-box check that coalescible samples merge).
    private func storeEntrySteps(_ store: DocumentStore) -> Int? {
        Mirror(reflecting: store).children.first { $0.label == "undoStack" }
            .flatMap { $0.value as? [DocumentStore.Entry] }?.last?.steps.count
    }
}

/// A thread-safe boolean for observation callbacks (which are `@Sendable`).
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    func set() { lock.withLock { stored = true } }
    var value: Bool { lock.withLock { stored } }
}
