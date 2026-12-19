//
//  PatchModel.swift
//  VisionStage
//
//  The patch sheet's state for one document window (card L1-02): the `PatchIndex`, rebuilt off
//  the main actor after each document change (debounced; stale results dropped), the table's
//  search, filter and sort, and the table selection kept in step with the editor's selection.
//  Only computes while someone shows patch data (the sheet, or the inspector on a fixture):
//  see ``retain()``. Foundation, Observation and VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import Observation
import VisionStageCore

@Observable
final class PatchModel {
    let editor: StageEditor

    /// The latest index; nil until the first computation finishes.
    private(set) var index: PatchIndex?
    /// True while a newer index is being computed.
    private(set) var isComputing = false

    /// Table rows after search and filter, in the current sort order.
    private(set) var displayedRows: [PatchRow] = []

    var searchText = "" { didSet { if searchText != oldValue { updateDisplayed() } } }
    var onlyProblems = false { didSet { if onlyProblems != oldValue { updateDisplayed() } } }
    /// The table's sort; empty means fixture ID, then document order.
    var sortOrder: [KeyPathComparator<PatchRow>] = [] { didSet { if sortOrder != oldValue { resort() } } }

    /// Selected rows. Selecting rows selects the first one's fixture in the editor.
    var selection: Set<PatchEntry.ID> = [] {
        didSet { if !isSyncingSelection, selection != oldValue { pushSelectionToEditor() } }
    }
    /// A row the table should scroll to (set when the selection comes from elsewhere).
    var scrollTarget: PatchEntry.ID?

    /// The patch sheet is shown (toolbar button, Patch… menu command, ⇧⌘P).
    var isSheetPresented = false

    /// Waits this long after a change before recomputing, so a burst of edits computes once.
    @ObservationIgnored var debounce: Duration = .milliseconds(120)

    @ObservationIgnored private var sortedRows: [PatchRow] = []
    @ObservationIgnored private var demand = 0
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isSyncingSelection = false

    init(editor: StageEditor) {
        self.editor = editor
    }

    // MARK: Demand

    /// Someone shows patch data: compute now if stale, and keep up with changes until ``release()``.
    func retain() {
        demand += 1
        observeDocument()
        if isStale || index == nil { scheduleCompute(after: .zero) }
    }

    func release() {
        demand = max(0, demand - 1)
    }

    // MARK: Computing

    /// Rebuilds the index now and waits for it (tests, and Retry after an error).
    func refresh() async {
        scheduleCompute(after: .zero)
        await task?.value
    }

    private func observeDocument() {
        guard !isObserving else { return }
        isObserving = true
        withObservationTracking { _ = editor.document } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.documentChanged() }
        }
    }

    private func documentChanged() {
        isObserving = false
        isStale = true
        guard demand > 0 else { return }   // observed again on the next retain()
        observeDocument()
        scheduleCompute(after: debounce)
    }

    private func scheduleCompute(after delay: Duration) {
        generation += 1
        let gen = generation
        task?.cancel()
        isComputing = true
        isStale = false
        let document = editor.document
        let names = Self.productNames
        let unnamed = String(localized: "patch.unnamed", defaultValue: "Unnamed Fixture", comment: "Patch sheet: a fixture with neither name nor fixture ID.")
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            let built = await Task.detached(priority: .userInitiated) {
                PatchIndex(document: document, productNames: names, unnamed: unnamed)
            }.value
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            self.apply(built)
        }
    }

    private func apply(_ built: PatchIndex) {
        index = built
        isComputing = false
        // Drop selected rows that are gone (a fixture deleted, a break removed).
        let existing = Set(built.rows.map(\.id))
        let kept = selection.intersection(existing)
        if kept != selection { syncingSelection { selection = kept } }
        resort()
        // First index: select the editor's fixture (it may have been chosen before the sheet opened).
        if selection.isEmpty { editorSelectionChanged(editor.selectedID) }
    }

    /// Catalog product names by ID, for the Type column (main-actor app names, passed to the
    /// background build).
    @ObservationIgnored private static var cachedProductNames: [String: String]?
    static var productNames: [String: String] {
        if let cachedProductNames { return cachedProductNames }
        let names = Dictionary(ProductCatalog.bundled.products.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        cachedProductNames = names
        return names
    }

    // MARK: Sort and filter

    private func resort() {
        var rows = index?.rows ?? []
        let order = sortOrder
        if order.isEmpty {
            rows.sort(by: PatchRow.defaultOrder)
        } else {
            rows.sort { a, b in
                for c in order {
                    switch c.compare(a, b) {
                    case .orderedAscending: return true
                    case .orderedDescending: return false
                    case .orderedSame: continue
                    }
                }
                return a.order < b.order
            }
        }
        sortedRows = rows
        updateDisplayed()
    }

    private func updateDisplayed() {
        let words = searchText.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let problems = onlyProblems
        if words.isEmpty && !problems {
            displayedRows = sortedRows
            return
        }
        displayedRows = sortedRows.filter { row in
            if problems && !row.hasIssues { return false }
            return words.allSatisfy { row.searchText.contains($0) }
        }
    }

    // MARK: Selection

    /// The selected fixtures, once each, in the table's order (hidden rows included).
    var selectedNodeIDs: [NodeID] {
        guard !selection.isEmpty else { return [] }
        var seen: Set<NodeID> = []
        return sortedRows.compactMap { row in
            selection.contains(row.id) && seen.insert(row.nodeID).inserted ? row.nodeID : nil
        }
    }

    /// Every fixture of the document, in the table's order (for actions with nothing selected).
    var allNodeIDs: [NodeID] {
        var seen: Set<NodeID> = []
        return sortedRows.compactMap { seen.insert($0.nodeID).inserted ? $0.nodeID : nil }
    }

    /// The editor's selection changed (3D view, scene list): select that fixture's rows.
    func editorSelectionChanged(_ id: NodeID?) {
        guard let id, let index else { return }
        if selection.contains(where: { $0.slot.nodeID == id }) { return }
        let rows = index.rowIDs(of: [id])
        syncingSelection { selection = rows }
        scrollTarget = index.rowsByNode[id]?.first.map { index.rows[$0].id }
    }

    /// Selects the rows of the given fixtures (an issue tapped, a universe bar tapped), and the
    /// first one in the editor. Clears the search if it would hide them.
    func select(nodes: [NodeID]) {
        guard let index, let first = nodes.first else { return }
        let rows = index.rowIDs(of: nodes)
        if !searchText.isEmpty, !displayedRows.contains(where: { rows.contains($0.id) }) { searchText = "" }
        syncingSelection { selection = rows }
        if editor.selectedID != first { editor.selectedID = first }
        scrollTarget = index.rowsByNode[first]?.first.map { index.rows[$0].id }
    }

    /// Selects every row of the given kind (menu "Select Unpatched", "Select Problems").
    func selectRows(where predicate: (PatchRow) -> Bool) {
        selection = Set(sortedRows.filter(predicate).map(\.id))
    }

    private func pushSelectionToEditor() {
        guard !selection.isEmpty else { return }
        let nodes = Set(selection.map(\.slot.nodeID))
        if let current = editor.selectedID, nodes.contains(current) { return }
        // The first selected row, in the table's order.
        let first = displayedRows.first { selection.contains($0.id) }?.nodeID ?? nodes.min()
        if let first, editor.document.isInScene(first) { editor.selectedID = first }
    }

    private func syncingSelection(_ body: () -> Void) {
        isSyncingSelection = true
        body()
        isSyncingSelection = false
    }

    // MARK: Inspector

    /// The patch issues of one fixture, as sentences (empty until computed).
    func issueSentences(for nodeID: NodeID) -> [(severity: PatchIssue.Severity, text: String)] {
        guard let index else { return [] }
        let namer = index.namer
        return index.issues(for: nodeID).map { ($0.severity, PatchIssueText.sentence($0, names: namer)) }
    }
}
