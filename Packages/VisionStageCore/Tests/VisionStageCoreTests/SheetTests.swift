import Foundation
import Testing
@testable import VisionStageCore

/// D3-01: sheets, viewports and title blocks in the document.
@Suite("Sheets and viewports")
struct SheetTests {
    private func sampleSheet(_ title: String = "Stage plan") -> Sheet {
        var sheet = Sheet(number: "A-101", title: title, revision: "B", paper: .iso(.a3), orientation: .landscape)
        sheet.viewports = [SheetViewport(name: "Top plan", projection: .top, scale: 50,
                                         cropMin: [-8, -4], cropMax: [8, 6], paperCenter: [210, 170])]
        return sheet
    }

    // MARK: Paper and scale

    @Test func paperSizesAndOrientation() {
        #expect(PaperSize.iso(.a3).portraitSize == SIMD2(297, 420))
        #expect(PaperSize.iso(.a0).portraitSize == SIMD2(841, 1189))
        #expect(PaperSize.ansi(.b).portraitSize == SIMD2(279.4, 431.8))
        #expect(PaperSize.custom(width: 600, height: 300).portraitSize == SIMD2(300, 600))
        let sheet = Sheet(paper: .iso(.a4), orientation: .landscape, margins: PaperMargins(all: 10))
        #expect(sheet.paperSize == SIMD2(297, 210))
        #expect(sheet.drawingArea.size == SIMD2(277, 190))
        #expect(sheet.viewportArea.size.y == 190 - Sheet.titleBlockHeight)
        #expect(PaperSize.standard.count == 10)
    }

    @Test func viewportMapsModelMetresToPaperMillimetres() {
        let v = SheetViewport(projection: .top, scale: 50, cropMin: [0, 0], cropMax: [10, 4], paperCenter: [100, 100])
        // 10 m at 1:50 = 200 mm.
        #expect(v.paperSize == SIMD2(200, 80))
        let a = v.paperPoint([0, 0]), b = v.paperPoint([1, 0])
        #expect(abs((b.x - a.x) - 20) < 1e-12)
        #expect(v.paperRect.origin == SIMD2(0, 60))
        #expect(v.modelPoint(v.paperPoint([3.5, 1.25])) == SIMD2(3.5, 1.25))
        #expect(DrawingScale.label(50) == "1:50")
        #expect(DrawingScale.label(12.5) == "1:12.5")
        #expect(v.label == "1:50")
    }

    @Test func viewportRejectsBadValues() {
        let v = SheetViewport(scale: -3, cropMin: [5, 5], cropMax: [0, 0], lineWeightScale: 0)
        #expect(v.scale == 50)
        #expect(v.cropMin == SIMD2(0, 0) && v.cropMax == SIMD2(5, 5))
        #expect(v.lineWeightScale == 1)
    }

    @Test func fittingPicksTheSmallestStandardScale() {
        // 30 m × 15 m on the viewport area of an A3 landscape sheet.
        let sheet = Sheet.fitting(modelBounds: ([-15, 0], [15, 15]), projection: .top)
        let v = try! #require(sheet.viewports.first)
        #expect(v.scale == 100)
        let area = sheet.viewportArea
        let rect = v.paperRect
        #expect(rect.origin.x >= area.origin.x - 1e-9 && rect.origin.y >= area.origin.y - 1e-9)
        #expect(rect.origin.x + rect.size.x <= area.origin.x + area.size.x + 1e-9)
        #expect(rect.origin.y + rect.size.y <= area.origin.y + area.size.y + 1e-9)
        #expect(v.cropMin.x <= -15 && v.cropMax.x >= 15)
        #expect(DrawingScale.fitting([1, 1], in: [400, 300]) == 20)
        #expect(DrawingScale.fitting([1500, 10], in: [400, 300]) == 5000)
    }

    // MARK: Title block

    @Test func titleBlockFallsBackToTheDocument() {
        var doc = StageDocument(info: DocumentInfo(title: "Summer Festival"))
        doc.foreignData[StageDocument.eventVenueKey] = "Main Field"
        doc.foreignData[StageDocument.eventDateKey] = "2027-07-12T00:00:00Z"
        var sheet = sampleSheet()
        sheet.number = ""
        doc.sheets = SheetSet(sheets: [Sheet(title: "Cover"), sheet], titleBlock: TitleBlockInfo(drawnBy: "EE"))
        let block = doc.resolvedTitleBlock(for: sheet)
        #expect(block.project == "Summer Festival")
        #expect(block.venue == "Main Field")
        #expect(block.date == "2027-07-12")
        #expect(block.drawnBy == "EE")
        #expect(block.sheetNumber == "2")
        #expect(block.sheetTitle == "Stage plan")
        #expect(block.revision == "B")
        #expect(block.scale == "1:50")
        // Own text wins.
        doc.sheets?.titleBlock.project = "Pitch"
        #expect(doc.resolvedTitleBlock(for: sheet).project == "Pitch")
        // Mixed scales.
        sheet.viewports.append(SheetViewport(scale: 20))
        #expect(sheet.scaleText == "As shown")
    }

    @Test func oversizedLogoIsDropped() {
        let big = Data(count: TitleBlockInfo.maxLogoBytes + 1)
        #expect(TitleBlockInfo(logo: big).logo == nil)
        let doc = StageDocument()
        var edited = doc
        _ = try? SetDocumentTablesCommand.editTitleBlock(in: doc) { $0.logo = big }.apply(to: &edited)
        #expect(edited.sheets == nil)
    }

    // MARK: Storage

    @Test func emptySetIsNotEncoded() throws {
        let doc = StageDocument()
        let json = try jsonString(doc)
        #expect(!json.contains("sheets"))
        var edited = doc
        _ = try SetDocumentTablesCommand.setSheets(SheetSet()).apply(to: &edited)
        #expect(edited == doc)
    }

    @Test func sheetsRoundTripThroughTheFileFormat() throws {
        var doc = StageDocument(info: DocumentInfo(title: "Round trip"))
        let layer = DesignLayer(name: "Stage")
        doc.layers = [layer]
        var sheet = sampleSheet()
        sheet.margins = PaperMargins(top: 12, bottom: 8, left: 15, right: 9)
        sheet.viewports[0].visibility = VisibilityOverrides(layers: [layer.id: false])
        sheet.viewports[0].lineWeightScale = 1.5
        sheet.viewports.append(SheetViewport(name: "Front", projection: .front, scale: 25, showsNorthArrow: false))
        sheet.viewports.append(SheetViewport(name: "Equipment", content: .equipmentTable, tableSize: [120, 90]))
        let custom = Sheet(number: "A-102", title: "Elevations", paper: .custom(width: 500, height: 700), orientation: .portrait)
        let logo = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        doc.sheets = SheetSet(sheets: [sheet, custom, Sheet(paper: .ansi(.d))],
                              titleBlock: TitleBlockInfo(project: "Pitch", venue: "Arena", date: "12 July", drawnBy: "EE", logo: logo))
        let package = VStagePackage(document: doc)
        let read = try VStageReader().read(try VStageWriter(appVersion: "test").fileContents(of: package))
        #expect(read.problems == [])
        #expect(read.document.sheets == doc.sheets)
        #expect(read.document.sheetSet.sheets.map(\.title) == ["Stage plan", "Elevations", ""])
        #expect(read.document.sheetSet.titleBlock.logo == logo)
        // Deterministic.
        #expect(try jsonString(doc) == jsonString(try jsonRoundTrip(doc)))
    }

    // MARK: Commands

    @Test func sheetCommandsUndoAndRedo() throws {
        var doc = StageDocument()
        let one = sampleSheet("One"), two = sampleSheet("Two")
        let added = try checkApplyUndoRedo(SetDocumentTablesCommand.addSheet(one, in: doc), on: doc)
        #expect(added.change.tables == .sheets)
        doc = added.after
        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.addSheet(two, at: 0, in: doc), on: doc).after
        #expect(doc.sheetSet.sheets.map(\.title) == ["Two", "One"])

        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.editSheet(one.id, in: doc) {
            $0.paper = .iso(.a1); $0.orientation = .portrait; $0.id = SheetID()
        }, on: doc).after
        #expect(doc.sheetSet.sheet(one.id)?.paperSize == SIMD2(594, 841))

        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.moveSheet(two.id, to: 9, in: doc), on: doc).after
        #expect(doc.sheetSet.sheets.map(\.id) == [one.id, two.id])

        let vp = SheetViewport(name: "Side", projection: .side, scale: 100)
        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.addViewport(vp, to: one.id, in: doc), on: doc).after
        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.editViewport(vp.id, on: one.id, in: doc) {
            $0.scale = 200; $0.paperCenter = [50, 60]; $0.cropMin = [4, 4]; $0.cropMax = [0, 0]
        }, on: doc).after
        let edited = try #require(doc.sheetSet.sheet(one.id)?.viewport(vp.id))
        #expect(edited.scale == 200 && edited.paperCenter == SIMD2(50, 60) && edited.cropMin == SIMD2(0, 0))

        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.removeViewport(vp.id, from: one.id, in: doc), on: doc).after
        #expect(doc.sheetSet.sheet(one.id)?.viewport(vp.id) == nil)

        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.removeSheet(two.id, in: doc), on: doc).after
        doc = try checkApplyUndoRedo(SetDocumentTablesCommand.removeSheet(one.id, in: doc), on: doc).after
        #expect(doc.sheets == nil)

        #expect(throws: SheetError.unknownSheet(one.id)) { try SetDocumentTablesCommand.removeSheet(one.id, in: doc) }
        #expect(throws: SheetError.unknownViewport(vp.id)) {
            try SetDocumentTablesCommand.removeViewport(vp.id, from: two.id, in: added.after.applyingSheets([two]))
        }
    }

    @MainActor @Test func viewportDragCoalescesIntoOneUndoStep() throws {
        let sheet = sampleSheet()
        var doc = StageDocument()
        doc.sheets = SheetSet(sheets: [sheet])
        let store = DocumentStore(document: doc)
        let vp = sheet.viewports[0].id
        for step in 1...5 {
            try store.apply(SetDocumentTablesCommand.editViewport(vp, on: sheet.id, in: store.document) {
                $0.paperCenter += SIMD2(Double(step), 0)
            }, coalescingKey: "drag")
        }
        store.endCoalescing()
        #expect(store.document.sheetSet.sheet(sheet.id)?.viewport(vp)?.paperCenter == SIMD2(225, 170))
        try store.undo()
        #expect(store.document == doc)
    }

    @Test func viewportVisibilityOverridesApplyToACopy() throws {
        var doc = StageDocument()
        let a = DesignLayer(name: "A"), b = DesignLayer(name: "B", isVisible: false)
        doc.layers = [a, b]
        let cls = StageClass(name: "Lighting")
        doc.classes.upsert(cls)
        let copy = doc.applyingVisibility(VisibilityOverrides(layers: [a.id: false, b.id: true], classes: [cls.id: false]))
        #expect(copy.layer(a.id)?.isVisible == false && copy.layer(b.id)?.isVisible == true)
        #expect(copy.classes[cls.id]?.isVisible == false)
        #expect(doc.layer(a.id)?.isVisible == true)
    }
}

private extension StageDocument {
    func applyingSheets(_ sheets: [Sheet]) -> StageDocument {
        var copy = self
        copy.sheets = SheetSet(sheets: sheets)
        return copy
    }
}
