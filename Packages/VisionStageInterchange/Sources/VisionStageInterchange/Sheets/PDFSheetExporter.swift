import CoreGraphics
import Foundation
import VisionStageCore

extension InterchangeFormat {
    /// The document's sheets as one multi-page PDF (D3-01). Export only.
    public static let pdfSheets = InterchangeFormat(id: "pdf-sheets", name: "PDF Sheets", fileExtensions: ["pdf"])
}

/// Plots the document's sheets to a vector PDF, one page per sheet, each page its own paper size
/// (D3-01). A document without sheets gets one automatic sheet: the whole top plan on A3
/// landscape at the smallest standard scale that fits.
///
/// Settings (``ExportOptions/formatSettings``): `pdf-sheets.monochrome` = `1` for black lines.
/// The scope is ignored: sheets show what their viewports show.
public struct PDFSheetExporter: Exporter {
    public var products: any ProceduralGeometrySource
    public var strings: SheetStrings
    public var catalog: ProductCatalog

    public init(products: any ProceduralGeometrySource = BoxProductGeometry(), strings: SheetStrings = .english,
                catalog: ProductCatalog = .bundled) {
        self.products = products; self.strings = strings; self.catalog = catalog
    }

    public var formats: [InterchangeFormat] { [.pdfSheets] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = try exportData(document, fileName: url.lastPathComponent, options: options, progress: progress)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return report
    }

    /// The PDF's bytes and the report.
    public func exportData(_ document: StageDocument, fileName: String = "sheets.pdf", options: ExportOptions = ExportOptions(),
                           progress: ProgressReporter = .none) throws -> (Data, ExportReport) {
        var report = ExportReport(formatID: InterchangeFormat.pdfSheets.id, sourceName: fileName)
        let plotter = SheetPlotter(document: document, products: products, strings: strings, catalog: catalog)
        var sheets = document.sheetSet.sheets
        if sheets.isEmpty {
            sheets = [plotter.automaticSheet()]
            report.note("The document has no sheets: the whole top plan was plotted on one A3 sheet.")
        }
        let monochrome = options.formatSettings["pdf-sheets.monochrome"] == "1"
        let prepared = plotter.prepare(sheets)
        try progress.checkCancellation()
        let data = Self.pdf(prepared, title: document.info.title, options: SheetDrawing.Options(monochrome: monochrome))
        report.converted("sheets", count: prepared.count)
        let viewports = prepared.reduce(0) { $0 + $1.viewports.count }
        report.converted("viewports", count: viewports)
        let empty = prepared.filter { $0.viewports.isEmpty }.count
        if empty > 0 { report.note("\(empty) sheet(s) have no viewports.", severity: .warning) }
        var cut = 0, cutRows = 0
        for sheet in prepared {
            let hidden = sheet.viewports.compactMap { vp in vp.table.map { $0.rows(fitting: vp.viewport.paperSize.y).hidden } }
                .reduce(0, +)
            if hidden > 0 { cut += 1; cutRows += hidden }
        }
        if cut > 0 {
            report.note("The equipment table on \(cut) sheet(s) is cut short: \(cutRows) row(s) do not fit.", severity: .warning)
        }
        return (data, report)
    }

    /// A PDF with one page per prepared sheet.
    public static func pdf(_ sheets: [PreparedSheet], title: String, options: SheetDrawing.Options = SheetDrawing.Options()) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var defaultBox = CGRect(origin: .zero, size: sheets.first.map { SheetDrawing.pageSize(of: $0.sheet) } ?? CGSize(width: 842, height: 595))
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "VisionStage"]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, info as CFDictionary) else { return Data() }
        for prepared in sheets {
            var box = CGRect(origin: .zero, size: SheetDrawing.pageSize(of: prepared.sheet))
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            SheetDrawing.draw(prepared, in: ctx, options: options)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
