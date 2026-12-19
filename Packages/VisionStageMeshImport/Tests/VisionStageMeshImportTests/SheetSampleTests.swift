import Foundation
import PDFKit
import Testing
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport

/// D3-01: the festival demo plotted with the renderer's product outlines, as the app exports it.
/// `VISIONSTAGE_WRITE_SHEET_SAMPLE=1 swift test --filter SheetSample` rewrites the committed
/// sample `Tests/Outputs/festival-demo-sheets.pdf`.
@Suite("Sheet sample")
struct SheetSampleTests {
    static func festivalSheets(_ doc: StageDocument, plotter: SheetPlotter) -> SheetSet {
        var plan = plotter.automaticSheet()
        plan.number = "A-101"
        plan.title = "Stage plan"
        plan.revision = "A"
        let area = plan.viewportArea
        let tableWidth = 150.0
        plan.viewports[0] = SheetViewport.fitting(modelBounds: plotter.modelBounds(projection: .top), projection: .top,
                                                  name: "Top plan", in: (area.origin, area.size - SIMD2(tableWidth + 10, 0)))
        plan.viewports.append(SheetViewport(name: "Equipment", content: .equipmentTable,
                                            paperCenter: area.origin + SIMD2(area.size.x - tableWidth / 2 - 4, area.size.y / 2),
                                            tableSize: [tableWidth, area.size.y - 20]))
        var elevations = Sheet(number: "A-201", title: "Elevations", revision: "A", paper: .iso(.a3), orientation: .landscape)
        let half = elevations.viewportArea
        let left = (origin: half.origin, size: SIMD2(half.size.x / 2, half.size.y))
        let right = (origin: half.origin + SIMD2(half.size.x / 2, 0), size: SIMD2(half.size.x / 2, half.size.y))
        elevations.viewports = [
            SheetViewport.fitting(modelBounds: plotter.modelBounds(projection: .front), projection: .front, name: "Front elevation", in: left),
            SheetViewport.fitting(modelBounds: plotter.modelBounds(projection: .side), projection: .side, name: "Side elevation", in: right),
        ]
        return SheetSet(sheets: [plan, elevations], titleBlock: TitleBlockInfo(venue: "Main Field", date: "2027-07-12", drawnBy: "VisionStage"))
    }

    @Test func festivalDemoWithRenderedProductOutlines() throws {
        var doc = try SampleDocuments.festivalDemo()
        let products = RenderedProductGeometry(catalog: .bundled)
        let plotter = SheetPlotter(document: doc, products: products)
        doc.sheets = Self.festivalSheets(doc, plotter: plotter)
        let (data, report) = try PDFSheetExporter(products: products).exportData(doc)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == 2)
        #expect(report.tallies["sheets"]?[.converted] == 2)
        let text = try #require(pdf.page(at: 0)?.string)
        #expect(text.contains("Stage plan") && text.contains("Main Field") && text.contains("Total"))
        #expect(data.count < 300_000, "the sample must stay small enough to commit")
        if ProcessInfo.processInfo.environment["VISIONSTAGE_WRITE_SHEET_SAMPLE"] == "1" {
            let out = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Outputs/festival-demo-sheets.pdf")
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: out)
        }
    }
}
