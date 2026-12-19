import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// FIX-C: bugs an independent review found where features meet (review-01 findings).
@MainActor
@Suite("Feature seams (FIX-C)")
struct SheetsSeamTests {
    /// Review #3: the page draws ``SheetsModel/currentSheet``; it must follow a viewport drag while
    /// it runs, not jump when it ends.
    @Test func viewportFrameFollowsTheDragWhileDragging() throws {
        let (editor, undoManager) = makeEditor(try SampleDocuments.festivalDemo())
        let model = SheetsModel(editor: editor)
        grouped(undoManager) { model.addSheet() }
        let sheet = try #require(model.currentSheet)
        let start = sheet.viewports[0]
        model.dragViewport(start.id, on: sheet.id, key: "k") { $0 = SheetsModel.moved(start, by: SIMD2(30, 0)) }
        #expect(editor.store.document.sheetSet.sheet(sheet.id)?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(30, 0))
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(30, 0),
                "the page still draws the viewport at its start position mid-drag")
        grouped(undoManager) { model.endDrag("k") }
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(30, 0))

        // A cancelled drag puts the frame back.
        model.dragViewport(start.id, on: sheet.id, key: "c") { $0 = SheetsModel.moved(start, by: SIMD2(0, 50)) }
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(0, 50))
        model.cancelDrag("c")
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter + SIMD2(30, 0))
        undoManager.undo()
        #expect(model.currentSheet?.viewport(start.id)?.paperCenter == start.paperCenter)
    }

    /// Review #5: a sheet-only change inside the debounce after a model edit must not cancel the
    /// model rebuild (the canvas kept showing the pre-edit model), and a viewport added then fits
    /// the model as it is now.
    @Test func aSheetEditRightAfterAModelEditStillRebuilds() async throws {
        let (editor, undoManager) = makeEditor(try SampleDocuments.festivalDemo())
        let model = SheetsModel(editor: editor)
        model.debounce = .milliseconds(300)
        grouped(undoManager) { model.addSheet() }
        let sheet = try #require(model.currentSheet)
        model.retain()
        defer { model.release() }
        await model.refresh()
        let topKey = SheetsModel.ListKey(sheet.viewports[0])
        let before = try #require(model.lists[topKey])
        let frontBefore = SheetPlotter(document: editor.document, products: SheetsModel.products, strings: SheetsModel.strings)
            .modelBounds(projection: .front)

        // Model edit: move everything 20 m along x (the plan and the elevation change).
        let ids = editor.document.sceneRootIDs
        let move = try #require(Drafting.translateCommand(ids, by: SIMD3(20, 0, 0), in: editor.document))
        #expect(grouped(undoManager) { editor.perform(move) })
        // Inside the debounce: a sheet-only change that needs a new list.
        grouped(undoManager) { model.addViewport(.front, to: sheet.id) }
        await model.waitForLists()
        try await Task.sleep(for: .milliseconds(500))
        await model.waitForLists()

        let plotter = SheetPlotter(document: editor.document, products: SheetsModel.products, strings: SheetsModel.strings)
        let fresh = plotter.displayList(projection: .top, visibility: topKey.visibility)
        let shown = try #require(model.lists[topKey])
        let b0 = try #require(before.bounds), b1 = try #require(fresh.bounds), shownBounds = try #require(shown.bounds)
        #expect(abs(b1.min.x - b0.min.x - 20) < 1e-6, "the edit must move the plan for this test to mean anything")
        #expect(abs(shownBounds.min.x - b1.min.x) < 1e-6, "sheet canvas still shows the pre-edit model")

        // The new front elevation was fitted to the moved model, not the old one.
        let front = try #require(model.currentSheet?.viewports.first { $0.projection == .front })
        let frontNow = try #require(plotter.modelBounds(projection: .front))
        let frontOld = try #require(frontBefore)
        #expect(abs(front.cropCenter.x - (frontNow.min.x + frontNow.max.x) / 2) < 1e-6)
        #expect(abs(front.cropCenter.x - (frontOld.min.x + frontOld.max.x) / 2) > 1)
    }
}

@MainActor
@Suite("LED wall content size (FIX-C)")
struct LEDWallContentSizeTests {
    /// Review #4: a picked video is size-checked before it is read, and read off the main actor.
    @Test func oversizedContentIsRefusedWithoutReadingIt() async throws {
        let small = try Paths.temporaryFile("pattern.png", contents: Data(repeating: 7, count: 1_000))
        let data = try await StageEditor.readLEDWallContent(at: small, limit: 1_000)
        #expect(data.count == 1_000)
        await #expect(throws: StageEditor.LEDWallContentError.tooLarge(bytes: 1_000, limit: 999)) {
            _ = try await StageEditor.readLEDWallContent(at: small, limit: 999)
        }

        // A sparse 600 MB file (no disk space used): refused at the default limit from its size alone.
        let huge = try Paths.temporaryFile("show.mov", contents: Data())
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 600_000_000)
        try handle.close()
        defer { try? FileManager.default.removeItem(at: huge) }
        do {
            _ = try await StageEditor.readLEDWallContent(at: huge)
            Issue.record("a 600 MB file was accepted")
        } catch let error as StageEditor.LEDWallContentError {
            #expect(error == .tooLarge(bytes: 600_000_000, limit: StageEditor.maxLEDWallContentBytes))
            #expect(error.localizedDescription.contains("500"))
        }
    }
}
