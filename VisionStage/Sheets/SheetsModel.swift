//
//  SheetsModel.swift
//  VisionStage
//
//  The sheet editor's state for one document window (card D3-01): which sheet and viewport are
//  selected, the display lists the page canvas draws (built off the main actor, kept while only
//  the sheets change, so dragging a viewport never rebuilds them), and every sheet edit as an
//  undoable command. Also makes the PDF for Print and Share. UI-free (tested in AppLogicTests).
//

import Foundation
import Observation
import simd
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport

@Observable
final class SheetsModel {
    let editor: StageEditor

    /// The sheets editor is shown (toolbar button, Sheets… menu command).
    var isSheetPresented = false
    var selectedSheetID: SheetID? { didSet { if selectedSheetID != oldValue { selectedViewportID = nil } } }
    var selectedViewportID: SheetViewportID?

    /// Display lists per projection and visibility, for the current model content.
    private(set) var lists: [ListKey: PlanDisplayList] = [:]
    private(set) var equipment: EquipmentTable?
    /// True while lists are being built.
    private(set) var isComputing = false

    nonisolated struct ListKey: Hashable, Sendable {
        var projection: PlanProjection
        var visibility: VisibilityOverrides
        init(_ viewport: SheetViewport) { projection = viewport.projection; visibility = viewport.visibility }
    }

    /// Waits this long after a model change before rebuilding.
    @ObservationIgnored var debounce: Duration = .milliseconds(150)
    @ObservationIgnored private var plotter: SheetPlotter?
    @ObservationIgnored private var demand = 0
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// A model change is waiting for its rebuild: set when one is scheduled, cleared only when a
    /// rebuilt result is applied, so a later sheet-only change (which cancels the pending task)
    /// still rebuilds instead of reusing the stale plotter and lists.
    @ObservationIgnored private var modelRebuildPending = false
    /// The sheets as the open viewport drag left them. The editor's ``StageEditor/document``
    /// only catches up when the drag ends (P0-09), so the page draws this meanwhile.
    private var dragSheetSet: SheetSet?

    init(editor: StageEditor) {
        self.editor = editor
    }

    /// The labels printed on sheets, in the app's language.
    static var strings: SheetStrings { SheetStrings.forLanguage(Bundle.main.preferredLocalizations.first) }
    /// Product outlines as the 3D view draws them.
    nonisolated static let products = RenderedProductGeometry(catalog: .bundled)

    // MARK: Sheets

    /// The sheets as drawn: the editor's copy, or the store's live one during a viewport drag.
    var sheetSet: SheetSet {
        let panel = editor.document.sheetSet   // read first, so views follow it once the drag ends
        if let dragSheetSet, editor.store.isCoalescing { return dragSheetSet }
        return panel
    }

    var sheets: [Sheet] { sheetSet.sheets }
    var titleBlock: TitleBlockInfo { sheetSet.titleBlock }

    /// The selected sheet, or the first one.
    var currentSheet: Sheet? {
        let set = sheetSet
        return selectedSheetID.flatMap(set.sheet) ?? set.sheets.first
    }

    var currentViewport: SheetViewport? {
        guard let id = selectedViewportID else { return nil }
        return currentSheet?.viewport(id)
    }

    // MARK: Demand and computing

    /// Someone shows sheets: build the lists now if needed and keep up with changes until ``release()``.
    func retain() {
        demand += 1
        if observer == nil {
            observer = editor.store.addChangeObserver { [weak self] event in self?.documentChanged(event.change) }
        }
        if plotter == nil { scheduleCompute(after: .zero, rebuildModel: true) } else { ensureLists() }
    }

    func release() {
        demand = max(0, demand - 1)
        if demand == 0, let observer {
            editor.store.removeChangeObserver(observer)
            self.observer = nil
            plotter = nil   // stale from now on
            modelRebuildPending = false
        }
    }

    /// Rebuilds everything now and waits (tests).
    func refresh() async {
        scheduleCompute(after: .zero, rebuildModel: true)
        await task?.value
    }

    /// Waits for pending work (tests).
    func waitForLists() async { await task?.value }

    private func documentChanged(_ change: DocumentChange) {
        guard demand > 0 else { return }
        // Sheet edits (moving, cropping, scaling a viewport) and event details (read live for the
        // title block) keep the lists.
        let onlySheets = change.added.isEmpty && change.removed.isEmpty && change.changed.isEmpty
            && change.tables.subtracting([.sheets, .info, .foreignData]).isEmpty
        if onlySheets {
            ensureLists()
        } else {
            scheduleCompute(after: debounce, rebuildModel: true)
        }
        if let id = selectedSheetID, editor.store.document.sheetSet.sheet(id) == nil { selectedSheetID = nil }
    }

    /// Builds the lists a viewport needs that are missing (a new projection or visibility).
    private func ensureLists() {
        // A model rebuild is scheduled (or running): let it finish, debounce included, rather than
        // cancel it. It fills in what this change needs once it lands (see `scheduleCompute`).
        if modelRebuildPending { return }
        let sheets = editor.store.document.sheetSet.sheets
        let needed = Set(sheets.flatMap(\.viewports).filter { $0.content == .drawing }.map(ListKey.init))
        let needsTable = sheets.contains { $0.viewports.contains { $0.content == .equipmentTable } }
        if needed.isSubset(of: lists.keys), !needsTable || equipment != nil { return }
        scheduleCompute(after: .zero, rebuildModel: false)
    }

    private func scheduleCompute(after delay: Duration, rebuildModel requested: Bool) {
        if requested { modelRebuildPending = true }
        let rebuildModel = requested || modelRebuildPending
        generation += 1
        let gen = generation
        task?.cancel()
        isComputing = true
        // The store's document, not the panel copy: that one lags behind during a drag (a 3D drag's
        // last samples would otherwise never reach the sheets).
        let document = editor.store.document
        let strings = Self.strings
        let existing = rebuildModel ? nil : plotter
        let kept = rebuildModel ? [:] : lists
        let keptTable = rebuildModel ? nil : equipment
        let needed = Set(document.sheetSet.sheets.flatMap(\.viewports).filter { $0.content == .drawing }.map(ListKey.init))
        let needsTable = document.sheetSet.sheets.contains { $0.viewports.contains { $0.content == .equipmentTable } }
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            let built = await Task.detached(priority: .userInitiated) { () -> (SheetPlotter, [ListKey: PlanDisplayList], EquipmentTable?) in
                let plotter = existing ?? SheetPlotter(document: document, products: SheetsModel.products, strings: strings)
                var result = kept
                for key in needed where result[key] == nil {
                    result[key] = plotter.displayList(projection: key.projection, visibility: key.visibility)
                }
                let table = needsTable ? (keptTable ?? plotter.equipmentTable()) : keptTable
                return (plotter, result, table)
            }.value
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            if rebuildModel { self.modelRebuildPending = false }
            self.plotter = built.0
            self.lists = built.1
            self.equipment = built.2
            self.isComputing = false
            // Sheet changes made meanwhile may need lists this build wasn't asked for.
            if rebuildModel, self.demand > 0 { self.ensureLists() }
        }
    }

    // MARK: Drawing

    /// `sheet` ready to draw with the lists built so far (a viewport whose list is not ready yet
    /// draws only its frame and label).
    func prepared(_ sheet: Sheet) -> PreparedSheet {
        let viewports = sheet.viewports.map { vp in
            PreparedViewport(viewport: vp, list: vp.content == .drawing ? lists[ListKey(vp)] : nil,
                             table: vp.content == .equipmentTable ? equipment : nil)
        }
        return PreparedSheet(sheet: sheet, titleBlock: editor.document.resolvedTitleBlock(for: sheet), viewports: viewports,
                             strings: Self.strings)
    }

    /// The PDF of `sheets` (default: the current sheet, or an automatic one without sheets),
    /// built off the main actor from a snapshot.
    func pdfData(of sheets: [Sheet]? = nil) async -> Data {
        let document = editor.document
        let chosen = sheets ?? currentSheet.map { [$0] }
        let strings = Self.strings
        return await Task.detached(priority: .userInitiated) {
            let plotter = SheetPlotter(document: document, products: SheetsModel.products, strings: strings)
            let pages = plotter.prepare(chosen ?? [plotter.automaticSheet()])
            return PDFSheetExporter.pdf(pages, title: document.info.title)
        }.value
    }

    /// A file name for the PDF: the document title.
    var pdfFileName: String { ExportPipeline.fileName(title: editor.document.info.title, format: .pdfSheets) }

    /// A plotter for the current model: the kept one, or a fresh one when there is none or a model
    /// change hasn't been rebuilt yet (so new sheets and viewports fit the model as it is now).
    private func currentPlotter() -> SheetPlotter {
        if let plotter, !modelRebuildPending { return plotter }
        return SheetPlotter(document: editor.store.document, products: Self.products, strings: Self.strings)
    }

    /// The model bounds of `key`'s view: the built list's when it is current, else computed now.
    private func modelBounds(_ key: ListKey) -> (min: SIMD2<Double>, max: SIMD2<Double>)? {
        if !modelRebuildPending, let list = lists[key] { return list.bounds }
        return currentPlotter().modelBounds(projection: key.projection, visibility: key.visibility)
    }

    // MARK: Editing sheets

    /// Adds a sheet showing the whole top plan (A3 landscape) and selects it.
    func addSheet() {
        let document = editor.document
        var sheet = currentPlotter().automaticSheet()
        sheet.number = String(document.sheetSet.sheets.count + 1)
        sheet.title = String(localized: "sheets.newTitle", defaultValue: "Plan", comment: "Title of a new sheet.")
        sheet.viewports[0].name = String(localized: "sheets.topPlan", defaultValue: "Top plan", comment: "Name of a top-view viewport on a sheet.")
        guard let command = try? SetDocumentTablesCommand.addSheet(sheet, in: document, actionName: String(localized: "Add Sheet")) else { return }
        if editor.perform(command) { selectedSheetID = sheet.id }
    }

    func duplicateSheet(_ id: SheetID) {
        let document = editor.document
        guard var copy = document.sheetSet.sheet(id), let index = document.sheetSet.sheets.firstIndex(where: { $0.id == id }) else { return }
        copy.id = SheetID()
        copy.viewports = copy.viewports.map { var v = $0; v.id = SheetViewportID(); return v }
        copy.number = ""
        guard let command = try? SetDocumentTablesCommand.addSheet(copy, at: index + 1, in: document,
                                                                  actionName: String(localized: "Add Sheet")) else { return }
        if editor.perform(command) { selectedSheetID = copy.id }
    }

    func deleteSheet(_ id: SheetID) {
        guard let command = try? SetDocumentTablesCommand.removeSheet(id, in: editor.document,
                                                                     actionName: String(localized: "Delete Sheet")) else { return }
        editor.perform(command)
    }

    func moveSheets(fromOffsets source: IndexSet, toOffset destination: Int) {
        var set = editor.document.sheetSet
        // `move(fromOffsets:toOffset:)` without SwiftUI: take the items out, insert them before
        // whatever was at `destination`.
        let moving = source.compactMap { set.sheets.indices.contains($0) ? set.sheets[$0] : nil }
        let before = destination - source.filter { $0 < destination }.count
        set.sheets = set.sheets.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        set.sheets.insert(contentsOf: moving, at: min(max(before, 0), set.sheets.count))
        guard set != editor.document.sheetSet else { return }
        editor.perform(SetDocumentTablesCommand.setSheets(set, actionName: String(localized: "Reorder Sheets")))
    }

    /// Edits the current sheet (one undo step).
    func editSheet(_ id: SheetID, _ body: (inout Sheet) -> Void) {
        guard let command = try? SetDocumentTablesCommand.editSheet(id, in: editor.document,
                                                                   actionName: String(localized: "Edit Sheet"), body) else { return }
        guard command.edit.sheets != editor.document.sheetSet else { return }
        editor.perform(command)
    }

    func editTitleBlock(_ body: (inout TitleBlockInfo) -> Void) {
        let command = SetDocumentTablesCommand.editTitleBlock(in: editor.document, actionName: String(localized: "Edit Title Block"), body)
        guard command.edit.sheets != editor.document.sheetSet else { return }
        editor.perform(command)
    }

    // MARK: Editing viewports

    /// Adds a drawing viewport fitting `projection`'s content in the free area of the sheet.
    func addViewport(_ projection: PlanProjection, to sheetID: SheetID) {
        let document = editor.document
        guard let sheet = document.sheetSet.sheet(sheetID) else { return }
        let bounds = modelBounds(ListKey(SheetViewport(projection: projection)))
        let name = switch projection {
        case .top: String(localized: "sheets.topPlan", defaultValue: "Top plan", comment: "Name of a top-view viewport on a sheet.")
        case .front: String(localized: "sheets.frontElevation", defaultValue: "Front elevation", comment: "Name of a front-view viewport on a sheet.")
        case .side: String(localized: "sheets.sideElevation", defaultValue: "Side elevation", comment: "Name of a side-view viewport on a sheet.")
        }
        // Half the viewport area, offset from the last viewport so they don't sit exactly on top of each other.
        let area = sheet.viewportArea
        let half = (origin: area.origin + SIMD2(area.size.x / 2, 0), size: SIMD2(area.size.x / 2, area.size.y))
        let viewport = SheetViewport.fitting(modelBounds: bounds, projection: projection, name: name,
                                             in: sheet.viewports.isEmpty ? area : half)
        add(viewport, to: sheetID)
    }

    /// Adds the equipment table on the right of the sheet.
    func addEquipmentTable(to sheetID: SheetID) {
        guard let sheet = editor.document.sheetSet.sheet(sheetID) else { return }
        let area = sheet.viewportArea
        let size = SIMD2(min(160, area.size.x / 2), max(area.size.y - 20, 40))
        let viewport = SheetViewport(name: String(localized: "sheets.equipment", defaultValue: "Equipment", comment: "Name of the equipment-table viewport on a sheet."),
                                     content: .equipmentTable,
                                     paperCenter: area.origin + SIMD2(area.size.x - size.x / 2 - 4, area.size.y / 2),
                                     tableSize: size)
        add(viewport, to: sheetID)
    }

    private func add(_ viewport: SheetViewport, to sheetID: SheetID) {
        guard let command = try? SetDocumentTablesCommand.addViewport(viewport, to: sheetID, in: editor.document,
                                                                     actionName: String(localized: "Add Viewport")) else { return }
        if editor.perform(command) { selectedViewportID = viewport.id }
    }

    func deleteViewport(_ id: SheetViewportID, from sheetID: SheetID) {
        guard let command = try? SetDocumentTablesCommand.removeViewport(id, from: sheetID, in: editor.document,
                                                                        actionName: String(localized: "Delete Viewport")) else { return }
        if editor.perform(command), selectedViewportID == id { selectedViewportID = nil }
    }

    /// Edits a viewport as one undo step.
    func editViewport(_ id: SheetViewportID, on sheetID: SheetID, _ body: (inout SheetViewport) -> Void) {
        guard let command = try? SetDocumentTablesCommand.editViewport(id, on: sheetID, in: editor.document,
                                                                      actionName: String(localized: "Edit Viewport"), body),
              command.edit.sheets != editor.document.sheetSet else { return }
        editor.perform(command)
    }

    /// One sample of a drag on a viewport: all samples with `key` make one undo step, closed by
    /// ``endDrag(_:)``.
    func dragViewport(_ id: SheetViewportID, on sheetID: SheetID, key: AnyHashable, _ body: (inout SheetViewport) -> Void) {
        guard let command = try? SetDocumentTablesCommand.editViewport(id, on: sheetID, in: editor.document,
                                                                      actionName: String(localized: "Edit Viewport"), body) else { return }
        if editor.update(command, interaction: key) { dragSheetSet = editor.store.document.sheetSet }
    }

    func endDrag(_ key: AnyHashable) { editor.endInteraction(key); dragSheetSet = nil }
    func cancelDrag(_ key: AnyHashable) { editor.cancelInteraction(key); dragSheetSet = nil }

    /// Moves the viewport's crop so it shows the whole of its projection again, keeping its scale.
    func fitCropToModel(_ id: SheetViewportID, on sheetID: SheetID) {
        guard let vp = editor.document.sheetSet.sheet(sheetID)?.viewport(id), vp.content == .drawing,
              let bounds = modelBounds(ListKey(vp)) else { return }
        editViewport(id, on: sheetID) { v in
            v.setCrop(center: (bounds.min + bounds.max) / 2, size: (bounds.max - bounds.min) * 1.1)
        }
    }

    // MARK: Viewport geometry (paper millimetres)

    /// The viewport after dragging its body by `delta` millimetres.
    static func moved(_ start: SheetViewport, by delta: SIMD2<Double>) -> SheetViewport {
        var v = start
        v.paperCenter = start.paperCenter + delta
        return v
    }

    /// The viewport after dragging its bottom-right corner by `delta` millimetres, the top-left
    /// corner fixed. A drawing keeps its scale and the model stays put on paper (the crop grows or
    /// shrinks); a table changes size. At least 10 mm each way.
    static func resized(_ start: SheetViewport, by delta: SIMD2<Double>) -> SheetViewport {
        let rect = start.paperRect
        let topLeft = SIMD2(rect.origin.x, rect.origin.y + rect.size.y)
        let size = simd_max(SIMD2(rect.size.x + delta.x, rect.size.y - delta.y), SIMD2(repeating: 10))
        let center = SIMD2(topLeft.x + size.x / 2, topLeft.y - size.y / 2)
        var v = start
        switch start.content {
        case .drawing:
            v.setCrop(center: start.modelPoint(center), size: size / start.paperPerMetre)
        case .equipmentTable:
            v.tableSize = size
        }
        v.paperCenter = center
        return v
    }
}
