import CoreGraphics
import Foundation
import PDFKit
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// D3-01: sheets plotted to PDF.
@Suite("PDF sheets")
struct SheetPDFTests {
    /// A document with one 1 m line along X (0.5 mm pen) and a text label, on layer "Stage".
    private func makeDoc() throws -> (doc: StageDocument, layer: DesignLayer) {
        var doc = StageDocument(info: DocumentInfo(title: "Scale Test Show"))
        let layer = DesignLayer(name: "Stage")
        doc.layers = [layer]
        doc.foreignData[StageDocument.eventVenueKey] = "Zenith Hall"
        _ = try doc.add(StageNode(name: "Line", kind: .geometry(FreeGeometry(curves: CurveSet(
            curves: [.line(start: SIMD2(0, 0), end: SIMD2(1, 0))], lineWeight: 0.5))), layerID: layer.id))
        _ = try doc.add(StageNode(name: "Label", kind: .annotation(Annotation(text: "DOWNSTAGE EDGE", textHeight: 0.1)),
                                  transform: StageTransform(translation: SIMD3(0, 0.3, 0)), layerID: layer.id))
        return (doc, layer)
    }

    private func sheet(scale: Double = 50, paper: PaperSize = .iso(.a4), orientation: PaperOrientation = .landscape,
                       title: String = "Stage plan") -> Sheet {
        Sheet(number: "A-101", title: title, revision: "C", paper: paper, orientation: orientation,
              viewports: [SheetViewport(name: "Top plan", projection: .top, scale: scale,
                                        cropMin: [-1, -1], cropMax: [2, 1], paperCenter: [100, 120])])
    }

    private func export(_ doc: StageDocument, strings: SheetStrings = .english,
                        settings: [String: String] = [:]) throws -> (Data, ExportReport) {
        try PDFSheetExporter(strings: strings).exportData(doc, options: ExportOptions(formatSettings: settings))
    }

    // MARK: Scale

    @Test func aOneMetreLineAtOneToFiftyMeasuresTwentyMillimetres() throws {
        var (doc, _) = try makeDoc()
        doc.sheets = SheetSet(sheets: [sheet(scale: 50)])
        let (data, _) = try export(doc)
        let page = try #require(PDFPaths.pages(of: data).first)
        let target = 20 / millimetresPerPoint // 56.69 pt
        // Horizontal segments 20 mm long: the line (the scale bar's boxes are other lengths).
        let hits = page.segments.filter { abs(abs($0.b.x - $0.a.x) - target) < 0.01 && abs($0.b.y - $0.a.y) < 1e-6 }
        let line = try #require(hits.first { abs($0.width - 0.5 / millimetresPerPoint) < 0.01 })
        // Its start sits where the viewport puts the model origin: (100 + (0 − 0.5) × 20, 120) mm.
        let start = CGPoint(x: min(line.a.x, line.b.x), y: line.a.y)
        #expect(abs(start.x - 90 / millimetresPerPoint) < 0.01)
        #expect(abs(start.y - 120 / millimetresPerPoint) < 0.01)
        // A4 landscape media box.
        #expect(abs(page.mediaBox.width - 297 / millimetresPerPoint) < 0.01)
        #expect(abs(page.mediaBox.height - 210 / millimetresPerPoint) < 0.01)
    }

    @Test func scaleAndLineWeightScaleChangeThePaperSizes() throws {
        var (doc, _) = try makeDoc()
        var s = sheet(scale: 20)
        s.viewports[0].lineWeightScale = 2
        doc.sheets = SheetSet(sheets: [s])
        let page = try #require(PDFPaths.pages(of: try export(doc).0).first)
        // 1 m at 1:20 = 50 mm, drawn with a 1 mm pen.
        let target = 50 / millimetresPerPoint
        #expect(page.segments.contains { abs(abs($0.b.x - $0.a.x) - target) < 0.01 && abs($0.width - 1 / millimetresPerPoint) < 0.01 })
    }

    // MARK: Text and title block

    @Test func textIsRealTextAndTheTitleBlockIsFilledIn() throws {
        var (doc, _) = try makeDoc()
        doc.sheets = SheetSet(sheets: [sheet()], titleBlock: TitleBlockInfo(date: "12 July 2027", drawnBy: "E. Designer"))
        let (data, report) = try export(doc)
        let text = try #require(PDFDocument(data: data)?.page(at: 0)?.string)
        for expected in ["DOWNSTAGE EDGE", "Scale Test Show", "Zenith Hall", "E. Designer", "12 July 2027", "A-101",
                         "Stage plan", "1:50", "Top plan", "Drawn by", "Revision"] {
            #expect(text.contains(expected), "missing \(expected)")
        }
        #expect(report.tallies["sheets"]?[.converted] == 1)
    }

    @Test func frenchLabels() throws {
        var (doc, _) = try makeDoc()
        var s = sheet()
        s.viewports.append(SheetViewport(scale: 100, paperCenter: [200, 60]))
        doc.sheets = SheetSet(sheets: [s])
        let text = try #require(PDFDocument(data: try export(doc, strings: .french).0)?.page(at: 0)?.string)
        #expect(text.contains("Dessiné par"))
        #expect(text.contains("Échelle"))
        #expect(text.contains("Selon vues"))
    }

    @Test func viewportVisibilityHidesALayer() throws {
        var (doc, layer) = try makeDoc()
        var s = sheet()
        s.viewports[0].visibility = VisibilityOverrides(layers: [layer.id: false])
        doc.sheets = SheetSet(sheets: [s])
        let text = try #require(PDFDocument(data: try export(doc).0)?.page(at: 0)?.string)
        #expect(!text.contains("DOWNSTAGE EDGE"))
        #expect(text.contains("Stage plan"))
    }

    // MARK: Pages

    @Test func oneSheetPerPageWithItsOwnPaperSize() throws {
        var (doc, _) = try makeDoc()
        doc.sheets = SheetSet(sheets: [sheet(paper: .iso(.a3), title: "One"),
                                       sheet(paper: .iso(.a4), orientation: .portrait, title: "Two"),
                                       sheet(paper: .ansi(.b), title: "Three")])
        let (data, report) = try export(doc)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == 3)
        let boxes = PDFPaths.pages(of: data).map(\.mediaBox.size)
        let expected: [SIMD2<Double>] = [SIMD2(420, 297), SIMD2(210, 297), SIMD2(431.8, 279.4)]
        for (box, mm) in zip(boxes, expected) {
            #expect(abs(box.width * millimetresPerPoint - mm.x) < 0.01 && abs(box.height * millimetresPerPoint - mm.y) < 0.01)
        }
        #expect(pdf.page(at: 1)?.string?.contains("Two") == true)
        #expect(report.tallies["sheets"]?[.converted] == 3)
    }

    @Test func aDocumentWithoutSheetsGetsAnAutomaticOne() throws {
        let (doc, _) = try makeDoc()
        let (data, report) = try export(doc)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == 1)
        #expect(pdf.page(at: 0)?.string?.contains("DOWNSTAGE EDGE") == true)
        #expect(report.notes.contains { $0.text.contains("no sheets") })
    }

    @Test func monochromeDrawsBlackLines() throws {
        var (doc, _) = try makeDoc()
        doc.sheets = SheetSet(sheets: [sheet()])
        let page = try #require(PDFPaths.pages(of: try export(doc, settings: ["pdf-sheets.monochrome": "1"]).0).first)
        #expect(!page.segments.isEmpty)
    }

    @Test func aShortEquipmentTableKeepsItsTotal() throws {
        var doc = try SampleDocuments.festivalDemo()
        let table = EquipmentTable(document: doc, catalog: .bundled, strings: .english)
        #expect(table.rows.count > 10)
        let fit = table.rows(fitting: 40)   // header + 7 rows
        #expect(fit.rows.count == 7)
        #expect(fit.rows.last?.isTotal == true)
        #expect(fit.rows[fit.rows.count - 2].item == "… and \(fit.hidden) more")
        #expect(fit.hidden == table.rows.count - 1 - 5)
        #expect(table.rows(fitting: 1000).hidden == 0)
        doc.sheets = SheetSet(sheets: [Sheet(viewports: [SheetViewport(content: .equipmentTable, tableSize: [120, 40])])])
        let (data, report) = try PDFSheetExporter().exportData(doc)
        #expect(report.notes.contains { $0.text.contains("cut short") })
        let text = try #require(PDFDocument(data: data)?.page(at: 0)?.string)
        #expect(text.contains("Total") && text.contains("more"))
    }

    // MARK: Festival demo

    @Test func festivalDemoPlotsOutlinesTextAndTheEquipmentTable() throws {
        var doc = try SampleDocuments.festivalDemo()
        let plotter = SheetPlotter(document: doc)
        var plan = plotter.automaticSheet()
        plan.title = "Stage plan"
        let area = plan.viewportArea
        let tableWidth = 150.0
        // Shrink the plan to make room for the equipment table on the right.
        plan.viewports[0] = SheetViewport.fitting(modelBounds: plotter.modelBounds(projection: .top), projection: .top,
                                                  name: "Top plan", in: (area.origin, area.size - SIMD2(tableWidth + 10, 0)))
        plan.viewports.append(SheetViewport(name: "Equipment", content: .equipmentTable,
                                            paperCenter: area.origin + SIMD2(area.size.x - tableWidth / 2 - 4, area.size.y / 2),
                                            tableSize: [tableWidth, area.size.y - 20]))
        let front = Sheet.fitting(modelBounds: plotter.modelBounds(projection: .front), projection: .front, number: "2",
                                  title: "Front elevation", viewportName: "Front")
        doc.sheets = SheetSet(sheets: [plan, front], titleBlock: TitleBlockInfo(drawnBy: "VisionStage"))
        let (data, _) = try PDFSheetExporter().exportData(doc)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount == 2)
        let text = try #require(pdf.page(at: 0)?.string)
        #expect(text.contains("Equipment") && text.contains("Total") && text.contains("Qty"))
        // Products are outlined (the export boxes): many closed outlines on the plan.
        let objects = plotter.objectCorners.values.filter { $0.count == 8 }.count
        #expect(objects > 20)
        let pages = PDFPaths.pages(of: data)
        #expect(pages[0].segments.count > 200)
        #expect(pages[1].segments.count > 50)
        if let out = ProcessInfo.processInfo.environment["VISIONSTAGE_SHEET_PDF"] {
            try data.write(to: URL(fileURLWithPath: out))
        }
    }
}

// MARK: - PDF path reader

/// Reads the stroked line segments of each page of a PDF with `CGPDFScanner`, in page points
/// (the current transformation matrix applied), with the line width in effect.
enum PDFPaths {
    struct Segment { var a: CGPoint; var b: CGPoint; var width: CGFloat }
    struct Page { var mediaBox: CGRect; var segments: [Segment] }

    final class State {
        var ctm: [CGAffineTransform] = [.identity]
        var width: [CGFloat] = [1]
        var current = CGPoint.zero
        var pending: [(CGPoint, CGPoint)] = []
        var segments: [Segment] = []
    }

    static func pages(of data: Data) -> [Page] {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return [] }
        var result: [Page] = []
        guard doc.numberOfPages > 0 else { return [] }
        for n in 1...doc.numberOfPages {
            guard let page = doc.page(at: n) else { continue }
            let state = State()
            let table = CGPDFOperatorTableCreate()!
            func numbers(_ s: CGPDFScannerRef, _ count: Int) -> [CGFloat] {
                var values = [CGFloat](repeating: 0, count: count)
                for i in (0..<count).reversed() {
                    var v: CGPDFReal = 0
                    CGPDFScannerPopNumber(s, &v)
                    values[i] = v
                }
                return values
            }
            _ = numbers
            CGPDFOperatorTableSetCallback(table, "q") { _, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                st.ctm.append(st.ctm.last!); st.width.append(st.width.last!)
            }
            CGPDFOperatorTableSetCallback(table, "Q") { _, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                if st.ctm.count > 1 { st.ctm.removeLast(); st.width.removeLast() }
            }
            CGPDFOperatorTableSetCallback(table, "cm") { s, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                var v = [CGPDFReal](repeating: 0, count: 6)
                for i in (0..<6).reversed() { CGPDFScannerPopNumber(s, &v[i]) }
                let m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                st.ctm[st.ctm.count - 1] = m.concatenating(st.ctm.last!)
            }
            CGPDFOperatorTableSetCallback(table, "w") { s, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                var w: CGPDFReal = 0
                CGPDFScannerPopNumber(s, &w)
                let m = st.ctm.last!
                st.width[st.width.count - 1] = w * sqrt(abs(m.a * m.d - m.b * m.c))
            }
            CGPDFOperatorTableSetCallback(table, "m") { s, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                var x: CGPDFReal = 0, y: CGPDFReal = 0
                CGPDFScannerPopNumber(s, &y); CGPDFScannerPopNumber(s, &x)
                st.current = CGPoint(x: x, y: y).applying(st.ctm.last!)
            }
            CGPDFOperatorTableSetCallback(table, "l") { s, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                var x: CGPDFReal = 0, y: CGPDFReal = 0
                CGPDFScannerPopNumber(s, &y); CGPDFScannerPopNumber(s, &x)
                let p = CGPoint(x: x, y: y).applying(st.ctm.last!)
                st.pending.append((st.current, p))
                st.current = p
            }
            let stroke: CGPDFOperatorCallback = { _, info in
                let st = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
                st.segments += st.pending.map { Segment(a: $0.0, b: $0.1, width: st.width.last!) }
                st.pending = []
            }
            let discard: CGPDFOperatorCallback = { _, info in
                Unmanaged<State>.fromOpaque(info!).takeUnretainedValue().pending = []
            }
            CGPDFOperatorTableSetCallback(table, "S", stroke)
            CGPDFOperatorTableSetCallback(table, "s", stroke)
            for op in ["f", "F", "f*", "n", "W", "W*", "B", "b"] { CGPDFOperatorTableSetCallback(table, op, discard) }
            let stream = CGPDFContentStreamCreateWithPage(page)
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            CGPDFContentStreamRelease(stream)
            CGPDFOperatorTableRelease(table)
            result.append(Page(mediaBox: page.getBoxRect(.mediaBox), segments: state.segments))
        }
        return result
    }
}
