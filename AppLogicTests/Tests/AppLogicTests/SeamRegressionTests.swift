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
        let frontViewport = try #require(model.currentSheet?.viewports.first { $0.projection == .front })
        let frontKey = SheetsModel.ListKey(frontViewport)
        #expect(model.lists[frontKey] != nil, "the new viewport's list was built after the rebuild")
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

@MainActor
@Suite("Document swap and undo manager (FIX-C)")
struct DocumentSwapTests {
    /// Review: File › Revert or a newer version from iCloud gives the window a new
    /// StageFileDocument. The window hands its undo manager to the new editor (what ContentView's
    /// `attach` does) and rebuilds its controllers for it: the old editor's steps must leave the
    /// undo manager, and edits must land in the document that is saved.
    @Test func swappingTheDocumentMovesTheUndoManagerToTheNewEditor() throws {
        let old = StageFileDocument(package: VStagePackage(document: try SampleDocuments.festivalDemo()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        old.editor.undoManager = undo
        #expect(undo.levelsOfUndo == old.editor.store.undoLimit)
        grouped(undo) { old.editor.addDeck(DeckParameters()) }
        #expect(undo.canUndo)

        // Revert: the window gets a new document read from disk.
        let wrapper = try StageFileDocument.wrapper(for: old.makeSnapshot().package)
        let new = StageFileDocument(package: try StageFileDocument.read(wrapper).package)
        old.editor.undoManager = nil
        new.editor.undoManager = undo
        #expect(!undo.canUndo, "the old editor's steps would undo a document nobody shows or saves")

        // A controller made for the new window edits the new editor; its step undoes there.
        let sheets = SheetsModel(editor: new.editor)
        grouped(undo) { sheets.addSheet() }
        #expect(new.makeSnapshot().package.document.sheetSet.sheets.count == old.editor.store.document.sheetSet.sheets.count + 1)
        #expect(undo.canUndo)
        undo.undo()
        #expect(new.editor.store.document.sheetSet == old.editor.store.document.sheetSet)
    }

    /// Review: the window's undo manager kept every step while the store keeps 500, so Undo stayed
    /// enabled and did nothing past the store's limit.
    @Test func undoManagerKeepsAsManyStepsAsTheStore() throws {
        let (editor, _) = makeEditor()
        editor.store.undoLimit = 3
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        #expect(undo.levelsOfUndo == 3)
        var states = [editor.store.document]
        for _ in 0..<5 {
            grouped(undo) { editor.addDeck(DeckParameters()) }
            states.append(editor.store.document)
        }
        var undone = 0
        while undo.canUndo { undo.undo(); undone += 1 }
        #expect(undone == 3)
        #expect(editor.store.document == states[2])
        #expect(!editor.store.canUndo)
    }
}

/// Review #6, #7: the import review is planned on a copy; the document can change before Apply.
@MainActor
@Suite("Import review vs later edits (FIX-C)")
struct ImportReviewStalenessTests {
    /// "Keep existing" must keep the object as it is at Apply, not as it was when planned.
    @Test func keepExistingKeepsAnEditMadeDuringReview() async throws {
        let (editor, undoManager) = makeEditor(try SampleDocuments.demoRig())
        let controller = ImportExportController(editor: editor)
        var (entries, _, _) = try await exportMVR(controller)
        let sceneEntry = entries.removeValue(forKey: "GeneralSceneDescription.xml")
        let scene = try #require(sceneEntry)
        let xml = String(decoding: scene, as: UTF8.self)
        let stripped = xml.replacingOccurrences(of: #"<Data provider="VisionStage"[\s\S]*?</Data>"#, with: "", options: .regularExpression)
        let url = try Paths.temporaryFile("demo-elsewhere.mvr", contents: Synth.mvr(xml: stripped, files: entries))
        let (prepared, _) = try await review(controller, url)
        let kind: ReimportImpact.Kind = prepared.impact.count(.parametricToGeometry) > 0 ? .parametricToGeometry : .parametricParameters
        controller.setSkipped(kind, true)
        let id = try #require(prepared.impact.nodes[kind]?.first)

        #expect(grouped(undoManager) {
            editor.perform(EditNodeCommand(id, actionName: "Edit") { node in
                guard case .parametric(var p) = node.kind else { return }
                p.parameters["review.edited"] = .int(42)
                node.kind = .parametric(p)
            })
        })
        let edited = try #require(editor.store.document.node(id)?.kind)
        #expect(grouped(undoManager) { controller.applyImport() })
        #expect(editor.store.document.node(id)?.kind == edited, "keep existing restored the planned copy's kind")
    }

    /// A re-import that changed nothing when planned must still merge if the document changed since.
    @Test func aStaleNoOpStillMerges() async throws {
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let (editor, undoManager) = makeEditor()
        let controller = ImportExportController(editor: editor)
        _ = try await review(controller, url)
        #expect(grouped(undoManager) { controller.applyImport() })
        controller.cancelImport()
        let (again, _) = try await review(controller, url)
        #expect(again.isNoOp)
        let ids = editor.document.sceneRootIDs
        #expect(grouped(undoManager) { editor.perform(DeleteNodesCommand(ids, actionName: "Delete")) })
        #expect(editor.store.document.sceneRootIDs.isEmpty)
        #expect(grouped(undoManager) { controller.applyImport() })
        #expect(!editor.store.document.sceneRootIDs.isEmpty, "stale “no changes”: the re-import added nothing")
    }

    /// The same, with the edit made while the import runs off the main actor.
    @Test func anEditDuringTheImportRunIsSeenAtApply() async throws {
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let (editor, undoManager) = makeEditor()
        let controller = ImportExportController(editor: editor)
        _ = try await review(controller, url)
        #expect(grouped(undoManager) { controller.applyImport() })
        controller.cancelImport()
        controller.open(url)
        guard case let .options(_, settings) = controller.importStage else { Issue.record("no options"); return }
        controller.runImport(settings)
        let ids = editor.document.sceneRootIDs
        #expect(grouped(undoManager) { editor.perform(DeleteNodesCommand(ids, actionName: "Delete")) })
        await controller.waitForTask()
        guard case .review = controller.importStage else { Issue.record("no review"); return }
        #expect(grouped(undoManager) { controller.applyImport() })
        #expect(!editor.store.document.sceneRootIDs.isEmpty)
    }
}

@MainActor
@Suite("Saving during a drag, off the main thread (FIX-C)")
struct SaveSnapshotTests {
    /// Review: an autosave during an open 3D drag wrote the mid-drag position and marked it saved;
    /// a cancelled drag then left the document clean with the cancelled position on disk.
    @Test func anAutosaveDuringADragWritesThePreDragState() throws {
        let file = StageFileDocument(package: VStagePackage(document: try SampleDocuments.festivalDemo()))
        let editor = file.editor
        let undo = UndoManager(); undo.groupsByEvent = false
        editor.undoManager = undo
        let before = editor.store.document
        let id = before.sceneRootIDs[0]
        let move = try #require(Drafting.translateCommand([id], by: SIMD3(3, 0, 0), in: before))
        editor.update(move, interaction: "drag")
        #expect(editor.store.document != before)

        let snapshot = file.makeSnapshot()
        var saved = snapshot.package.document
        saved.info.modifiedAt = before.info.modifiedAt
        #expect(saved == before, "the autosave wrote the mid-drag state")
        let background = try #require(file.backgroundSnapshot())
        #expect(background.savePoint == snapshot.savePoint)
        editor.markSaved(at: snapshot.savePoint)

        // A second autosave in the same drag (after the first one finished) still writes the
        // pre-drag state, on the main thread and off it.
        editor.update(try #require(Drafting.translateCommand([id], by: SIMD3(1, 0, 0), in: editor.store.document)), interaction: "drag")
        for again in [file.makeSnapshot(), try #require(file.backgroundSnapshot())] {
            var doc = again.package.document
            doc.info.modifiedAt = before.info.modifiedAt
            #expect(doc == before, "a later autosave in the same drag wrote the mid-drag state")
            #expect(again.savePoint == snapshot.savePoint)
        }

        // Cancelled: back to what is on disk, clean.
        editor.cancelInteraction("drag")
        #expect(editor.store.document == before)
        #expect(!editor.store.isDirty)

        // Finished: one undo step, edited, and the next save writes the move.
        editor.update(move, interaction: "drag2")
        grouped(undo) { editor.endInteraction("drag2") }
        #expect(editor.store.isDirty)
        #expect(undo.canUndo)
        #expect(file.makeSnapshot().package.document.node(id)?.transform == editor.store.document.node(id)?.transform)
    }

    /// Review: `snapshot` blocked on the main thread when called from another thread. That path
    /// now reads the copy the editor keeps current: every change, GDTF and LED files included.
    @Test func theBackgroundCopyFollowsEveryChange() throws {
        let file = StageFileDocument(package: VStagePackage(document: try SampleDocuments.festivalDemo()))
        let editor = file.editor
        editor.addLEDWall(LEDWallParameters(columns: 2, rows: 2))
        let wall = try #require(editor.selectedID)
        let name = try #require(editor.setLEDWallContent(wall, data: Data([1, 2, 3]), fileName: "p.png"))
        editor.addGDTFFiles(["extra.gdtf": Data([9])])
        let main = file.makeSnapshot()
        let background = try #require(file.backgroundSnapshot())
        var a = main.package.document, b = background.package.document
        a.info.modifiedAt = nil; b.info.modifiedAt = nil
        #expect(a == b)
        #expect(background.savePoint == main.savePoint)
        #expect(background.package.textures[name] == Data([1, 2, 3]))
        #expect(background.package.textures == main.package.textures)
        #expect(background.package.gdtfFiles == main.package.gdtfFiles)
    }
}

/// The review's round trip (ZZReviewUndoTests): one edit per feature, saved through
/// makeSnapshot and the folder wrapper, read back equal, then undone and redone exactly through
/// the window's undo manager.
@MainActor
@Suite("Every feature undoes and round-trips (FIX-C)")
struct FeatureRoundTripTests {
    @Test func everyFeatureUndoesAndRedoesExactlyAndRoundTrips() throws {
        let file = StageFileDocument(package: VStagePackage(document: try SampleDocuments.festivalDemo()))
        let editor = file.editor
        let undo = UndoManager(); undo.groupsByEvent = false; editor.undoManager = undo
        var states = [editor.store.document]
        func step(_ name: String, _ body: () -> Void) {
            let r = editor.store.revision
            grouped(undo) { body() }
            #expect(editor.store.revision != r, "step \(name) did nothing")
            states.append(editor.store.document)
        }
        step("deck") { editor.addDeck(DeckParameters()) }
        let deck = try #require(editor.selectedID)
        step("editDeck") { editor.editDeck(deck) { $0.height = 0.8 } }
        step("wall") { editor.addLEDWall(LEDWallParameters(columns: 4, rows: 3)) }
        let wall = try #require(editor.selectedID)
        step("content") { _ = editor.setLEDWallContent(wall, data: Data([1, 2, 3, 4]), fileName: "a/b:c.png") }
        step("linearray") { editor.addLineArray(LineArrayParameters()) }
        let sheets = SheetsModel(editor: editor)
        step("sheet") { sheets.addSheet() }
        let sheetID = try #require(sheets.currentSheet?.id)
        step("viewport") { sheets.addViewport(.front, to: sheetID) }
        step("view") { _ = editor.addViewpoint(pose: editor.defaultViewpointPose(), scale: .fullSize) }
        step("option") { _ = editor.addOption() }
        step("channels") { _ = editor.setChannelCount("some-product", 12) }
        step("circuit") { _ = editor.addCircuit() }
        step("wll") { _ = editor.setPowerOverride(1234, of: wall) }
        let patched = editor.store.document.fixtures().first { $0.fixture.patch?.addresses.contains { $0.address > 0 } == true }
        if let fixture = patched?.node.id {
            step("patch") { _ = editor.unpatch([fixture]) }
        }

        // Save, reopen: everything is kept, resource files included.
        let snapshot = file.makeSnapshot()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-\(UUID().uuidString).vstage")
        defer { try? FileManager.default.removeItem(at: url) }
        try StageFileDocument.wrapper(for: snapshot.package).write(to: url, options: .atomic, originalContentsURL: nil)
        let read = try StageFileDocument.read(try FileWrapper(url: url))
        #expect(read.problems.isEmpty, "\(read.problems)")
        var a = read.package.document, b = snapshot.package.document
        a.info.modifiedAt = nil; b.info.modifiedAt = nil
        #expect(a == b)
        #expect(read.package.textures == snapshot.package.textures)
        #expect(!read.package.textures.isEmpty)
        let content = try #require(editor.ledWall(of: wall)?.content)
        #expect(StageFileDocument(package: read.package).editor.resourceLibrary[content] == Data([1, 2, 3, 4]))

        // Undo to the start, then redo, comparing every state.
        for i in stride(from: states.count - 1, to: 0, by: -1) {
            undo.undo()
            if editor.store.document != states[i - 1] { Issue.record("undo to state \(i - 1) differs") }
        }
        #expect(!undo.canUndo)
        for i in 1..<states.count {
            undo.redo()
            if editor.store.document != states[i] { Issue.record("redo to state \(i) differs") }
        }
    }
}
