import Foundation
import VisionStageCore

extension InterchangeFormat {
    /// The equipment list as CSV (P1-01). Export only.
    public static let equipmentListCSV = InterchangeFormat(id: "equipment-csv", name: "Equipment list (CSV)",
                                                           fileExtensions: ["csv"])
    /// The fixture schedule as CSV (P1-01). Export only.
    public static let fixtureScheduleCSV = InterchangeFormat(id: "fixture-schedule-csv", name: "Fixture schedule (CSV)",
                                                             fileExtensions: ["csv"])
}

/// Writes ``EquipmentList`` as CSV (``EquipmentListCSV``). Honours the scope (a selection lists
/// the selected nodes and their descendants) and ``ExportOptions/includeHidden``.
public struct EquipmentListCSVExporter: Exporter {
    public let catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    public var formats: [InterchangeFormat] { [.equipmentListCSV] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = Self.exportData(document, scope: scope, fileName: url.lastPathComponent,
                                             options: options, catalog: catalog)
        try CSVExport.write(data, to: url)
        return report
    }

    /// The file's bytes and the report (for tests and callers that write the file themselves).
    public static func exportData(_ document: StageDocument, scope: ExportScope = .document,
                                  fileName: String = "equipment.csv", options: ExportOptions = ExportOptions(),
                                  catalog: ProductCatalog = .bundled) -> (Data, ExportReport) {
        let list = EquipmentList(document: document, selection: CSVExport.selection(scope, in: document),
                                 options: EquipmentList.Options(includeHidden: options.includeHidden), catalog: catalog)
        var report = ExportReport(formatID: InterchangeFormat.equipmentListCSV.id, sourceName: fileName)
        report.converted("items", count: list.totals.counts.placements)
        if list.totals.counts.placements == 0 { report.note("The list is empty: no equipment in the exported scope.") }
        if list.weightsAreEstimates {
            report.note("\(list.totals.itemsWithoutWeight) item(s) have no weight data: weight totals are estimates.",
                        severity: .warning)
        }
        return (EquipmentListCSV.write(list).data, report)
    }
}

/// Writes ``FixtureSchedule`` as CSV (``FixtureScheduleCSV``). Honours the scope and
/// ``ExportOptions/includeHidden``.
public struct FixtureScheduleCSVExporter: Exporter {
    public let catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    public var formats: [InterchangeFormat] { [.fixtureScheduleCSV] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = Self.exportData(document, scope: scope, fileName: url.lastPathComponent,
                                             options: options, catalog: catalog)
        try CSVExport.write(data, to: url)
        return report
    }

    public static func exportData(_ document: StageDocument, scope: ExportScope = .document,
                                  fileName: String = "fixtures.csv", options: ExportOptions = ExportOptions(),
                                  catalog: ProductCatalog = .bundled) -> (Data, ExportReport) {
        let schedule = FixtureSchedule(document: document, selection: CSVExport.selection(scope, in: document),
                                       options: EquipmentList.Options(includeHidden: options.includeHidden),
                                       catalog: catalog)
        var report = ExportReport(formatID: InterchangeFormat.fixtureScheduleCSV.id, sourceName: fileName)
        report.converted("fixtures", count: schedule.entries.count)
        if schedule.entries.isEmpty { report.note("The schedule is empty: no fixtures in the exported scope.") }
        let unpatched = schedule.entries.filter { $0.universe == nil }.count
        if unpatched > 0 { report.note("\(unpatched) fixture(s) are not patched.") }
        return (FixtureScheduleCSV.write(schedule).data, report)
    }
}

enum CSVExport {
    /// nil for the whole document, else the scope's nodes.
    static func selection(_ scope: ExportScope, in document: StageDocument) -> [NodeID]? {
        switch scope {
        case .document: nil
        case .nodes: scope.sceneNodeIDs(in: document)
        }
    }

    static func write(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
    }
}

extension FormatRegistry {
    /// Registers the equipment list and fixture schedule CSV exporters (P1-01) and the rigging
    /// and power estimate CSV exporters (P1-02).
    public mutating func registerReportExporters(catalog: ProductCatalog = .bundled) {
        register(EquipmentListCSVExporter(catalog: catalog))
        register(FixtureScheduleCSVExporter(catalog: catalog))
        register(RiggingCSVExporter(catalog: catalog))
        register(PowerCSVExporter(catalog: catalog))
    }
}
