import Foundation
import PDFKit
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

// Card D3-01: the sheet editor's UI-free logic (adding sheets and viewports, drags as one undo
// step, resize keeping the model in place, display lists kept while only sheets change, PDF for
// Print) and the PDF Sheets exporter in the app's registry.

@MainActor
@Suite("Sheets model")
struct SheetsModelTests {
    private func festival() throws -> (StageEditor, UndoManager) {
        makeEditor(try SampleDocuments.festivalDemo())
    }

    @Test func pdfSheetsIsAnExportFormat() {
        #expect(AppInterchange.registry.exportableFormats.map(\.id).contains("pdf-sheets"))
    }

    @Test func addSheetFitsTheTopPlanAndUndoes() throws {
        let (editor, undoManager) = try festival()
        let model = SheetsModel(editor: editor)
        grouped(undoManager) { model.addSheet() }
        let sheet = try #require(model.currentSheet)
        #expect(model.selectedSheetID == sheet.id)
        #expect(sheet.viewports.count == 1)
        #expect(sheet.viewports[0].projection == .top)
        #expect(DrawingScale.standard.contains(sheet.viewports[0].scale))
        grouped(undoManager) { model.addViewport(.front, to: sheet.id) }
        grouped(undoManager) { model.addEquipmentTable(to: sheet.id) }
        #expect(model.currentSheet?.viewports.map(\.content) == [.drawing, .drawing, .equipmentTable])
        #expect(model.currentViewport?.content == .equipmentTable)
        undoManager.undo(); undoManager.undo(); undoManager.undo()
        #expect(editor.document.sheets == nil)
    }

    @Test func sheetsReorderLikeAListMove() throws {
        let (editor, undoManager) = try festival()
        let model = SheetsModel(editor: editor)
        for _ in 0..<3 { grouped(undoManager) { model.addSheet() } }
        let ids = model.sheets.map(\.id)
        grouped(undoManager) { model.moveSheets(fromOffsets: IndexSet(integer: 0), toOffset: 3) }
        #expect(model.sheets.map(\.id) == [ids[1], ids[2], ids[0]])
        grouped(undoManager) { model.moveSheets(fromOffsets: IndexSet([1, 2]), toOffset: 0) }
        #expect(model.sheets.map(\.id) == [ids[2], ids[0], ids[1]])
        undoManager.undo(); undoManager.undo()
        #expect(model.sheets.map(\.id) == ids)
    }

    @Test func aViewportDragIsOneUndoStep() throws {
        let (editor, undoManager) = try festival()
        let model = SheetsModel(editor: editor)
        grouped(undoManager) { model.addSheet() }
        let sheet = try #require(model.currentSheet)
        let start = sheet.viewports[0]
        let key = "drag"
        for step in 1...6 {
            model.dragViewport(start.id, on: sheet.id, key: key) { $0 = SheetsModel.moved(start, by: SIMD2(Double(step), -Double(step))) }
        }
        grouped(undoManager) { model.endDrag(key) }
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(6, -6))
        undoManager.undo()
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter)
    }

    @Test func resizingKeepsTheScaleAndTheModelInPlace() {
        let v = SheetViewport(projection: .top, scale: 50, cropMin: [0, 0], cropMax: [10, 4], paperCenter: [100, 100])
        let r = SheetsModel.resized(v, by: SIMD2(20, -10))
        #expect(r.scale == 50)
        #expect(r.paperSize == SIMD2(220, 90))
        // The top-left corner is fixed, and a model point stays on the same paper point.
        #expect(abs(r.paperRect.origin.x - v.paperRect.origin.x) < 1e-9)
        #expect(abs((r.paperRect.origin.y + r.paperSize.y) - (v.paperRect.origin.y + v.paperSize.y)) < 1e-9)
        let p = SIMD2<Double>(3, 2)
        #expect(simd_length(r.paperPoint(p) - v.paperPoint(p)) < 1e-9)
        // Never smaller than 10 mm.
        #expect(SheetsModel.resized(v, by: SIMD2(-500, 500)).paperSize == SIMD2(10, 10))
    }

    @Test func listsAreKeptWhileOnlySheetsChange() async throws {
        let (editor, undoManager) = try festival()
        let model = SheetsModel(editor: editor)
        model.debounce = .zero
        grouped(undoManager) { model.addSheet() }
        model.retain()
        defer { model.release() }
        await model.refresh()
        let sheet = try #require(model.currentSheet)
        let key = SheetsModel.ListKey(sheet.viewports[0])
        let list = try #require(model.lists[key])
        #expect(list.items.count > 20)
        // Moving the viewport keeps the list (no rebuild).
        grouped(undoManager) { model.editViewport(sheet.viewports[0].id, on: sheet.id) { $0.paperCenter.x += 10 } }
        await model.waitForLists()
        #expect(model.lists[key]?.items.count == list.items.count)
        #expect(model.prepared(model.currentSheet!).viewports[0].list != nil)
        // A new projection builds its list.
        grouped(undoManager) { model.addViewport(.side, to: sheet.id) }
        await model.waitForLists()
        let side = try #require(model.currentSheet?.viewports.last)
        #expect(model.lists[SheetsModel.ListKey(side)] != nil)
    }

    @Test func printDataIsTheCurrentSheetOrAnAutomaticOne() async throws {
        let (editor, undoManager) = try festival()
        let model = SheetsModel(editor: editor)
        let automatic = try #require(PDFDocument(data: await model.pdfData()))
        #expect(automatic.pageCount == 1)
        grouped(undoManager) { model.addSheet() }
        grouped(undoManager) { model.addSheet() }
        let current = try #require(PDFDocument(data: await model.pdfData()))
        #expect(current.pageCount == 1)
        let all = try #require(PDFDocument(data: await model.pdfData(of: model.sheets)))
        #expect(all.pageCount == 2)
        #expect(model.pdfFileName.hasSuffix(".pdf"))
    }
}
