import Foundation
import VisionStageCore

// Rigging-point and power reports as CSV (card P1-02). Both are ESTIMATES: the first record of
// each file is the disclaimer (English, then French), before the header row, so it is the first
// thing a spreadsheet shows. Same CSV conventions as P1-01 (`CSVWriter`).

extension InterchangeFormat {
    /// Rigging loads per point and per truss run (P1-02). Export only.
    public static let riggingCSV = InterchangeFormat(id: "rigging-csv", name: "Rigging loads, estimate (CSV)", fileExtensions: ["csv"])
    /// Power per circuit and phase (P1-02). Export only.
    public static let powerCSV = InterchangeFormat(id: "power-csv", name: "Power per circuit and phase, estimate (CSV)", fileExtensions: ["csv"])
}

/// The disclaimer record that opens every P1-02 CSV: English, French, then empty cells.
func disclaimerRecord(_ english: String, _ french: String, columns: Int) -> [CSVWriter.Field] {
    [.text(english), .text(french)] + Array(repeating: .empty, count: max(0, columns - 2))
}

public enum RiggingReportCSV {
    public enum Column: String, CaseIterable, Sendable {
        case section, run, name, product, position, x, y, z, continuousLoad, segmentLoad, directLoad, designLoad
        case hoistWeight, anchorLoad, workingLoadLimit, utilisation, status, notes
    }

    public static let headers: [Column: String] = [
        .section: "Section", .run: "Truss run", .name: "Name", .product: "Product", .position: "Along run (m)",
        .x: "X (m)", .y: "Y (m)", .z: "Z (m)", .continuousLoad: "Continuous beam (kg)", .segmentLoad: "Cut at points (kg)",
        .directLoad: "Hung directly (kg)", .designLoad: "Design load (kg)", .hoistWeight: "Hoist weight (kg)",
        .anchorLoad: "Anchor load (kg)", .workingLoadLimit: "WLL (kg)", .utilisation: "Utilisation (%)",
        .status: "Status", .notes: "Notes",
    ]

    public static func statusText(_ s: RiggingAnalysis.Status) -> String {
        switch s {
        case .ok: "OK"
        case .noRating: "No rating data"
        case .caution: "Near limit (80 % or more)"
        case .incomplete: "Incomplete weight data"
        case .overloaded: "Overloaded"
        case .uplift: "Uplift"
        case .unstable: "Unsupported or unstable"
        }
    }

    public static func write(_ analysis: RiggingAnalysis, catalog: ProductCatalog = .bundled) -> CSVWriter {
        var csv = CSVWriter()
        let columns = Column.allCases
        csv.append(disclaimerRecord(ProductionEstimate.rigging, ProductionEstimate.riggingFrench, columns: columns.count))
        csv.append(columns.map { headers[$0] ?? $0.rawValue })
        func row(_ values: [Column: CSVWriter.Field]) { csv.append(columns.map { values[$0] ?? .empty }) }
        func productName(_ id: String?) -> String? {
            guard let id else { return nil }
            return catalog.product(id: id).map { "\($0.brand) \($0.model)" } ?? id
        }

        for p in analysis.points {
            var notes: [String] = []
            if p.workingLoadLimitIsOverride { notes.append("WLL entered by user") }
            if p.runIndex == nil && p.directLoad == 0 { notes.append("Holds nothing") }
            if p.selfWeight == 0 && p.productID != nil { notes.append("Hoist weight unknown") }
            row([.section: "Point", .run: .text(p.runIndex.map { analysis.runs[$0].name }), .name: .text(p.name),
                 .product: .text(productName(p.productID) ?? "Rigging point"), .position: .decimal(p.offsetAlongRun, fractionDigits: 3),
                 .x: .decimal(p.position.x, fractionDigits: 3), .y: .decimal(p.position.y, fractionDigits: 3), .z: .decimal(p.position.z, fractionDigits: 3),
                 .continuousLoad: .decimal(p.runIndex == nil ? nil : p.continuousLoad, fractionDigits: 1),
                 .segmentLoad: .decimal(p.runIndex == nil ? nil : p.segmentLoad, fractionDigits: 1),
                 .directLoad: .decimal(p.directLoad, fractionDigits: 1), .designLoad: .decimal(p.designLoad, fractionDigits: 1),
                 .hoistWeight: .decimal(p.selfWeight, fractionDigits: 1), .anchorLoad: .decimal(p.anchorLoad, fractionDigits: 1),
                 .workingLoadLimit: .decimal(p.workingLoadLimit, fractionDigits: 0),
                 .utilisation: .decimal(p.utilisation.map { $0 * 100 }, fractionDigits: 0),
                 .status: .text(statusText(p.status)), .notes: .text(notes.isEmpty ? nil : notes.joined(separator: "; "))])
        }
        for run in analysis.runs {
            var notes = ["\(run.spanIDs.count) span(s)", "\(run.pointIDs.count) point(s)",
                         "truss \(CSVWriter.number(run.trussWeight, fractionDigits: 1)) kg",
                         "attached \(CSVWriter.number(run.attachedWeight, fractionDigits: 1)) kg",
                         "longest bay \(CSVWriter.number(run.longestBay, fractionDigits: 2)) m"]
            if run.longestCantilever > 0 { notes.append("longest cantilever \(CSVWriter.number(run.longestCantilever, fractionDigits: 2)) m") }
            switch run.ratingCheck {
            case .noRatingData: notes.append("truss rating: no rating data")
            case .withinRating: notes.append("truss rating: within entered allowable load")
            case .overRating: notes.append("truss rating: over entered allowable load")
            }
            if !run.itemsWithoutWeight.isEmpty { notes.append("\(run.itemsWithoutWeight.count) item(s) without weight") }
            if run.touchesOtherRun { notes.append("joins another run: analysed as a separate straight beam") }
            row([.section: "Run", .run: .text(run.name), .name: .text(run.name), .position: .decimal(run.length, fractionDigits: 3),
                 .designLoad: .decimal(run.totalLoad, fractionDigits: 1), .status: .text(statusText(run.status)),
                 .notes: .text(notes.joined(separator: "; "))])
        }
        var totalNotes = ["Design load = larger of the continuous-beam and cut-at-points values, plus loads hung directly; anchor load adds the hoist's own weight (motor-up)."]
        if !analysis.unriggedFlownItems.isEmpty {
            totalNotes.append("\(analysis.unriggedFlownItems.count) flown item(s) have no rigging point or truss above them and are in no load.")
        }
        for case .itemsAttachedByPosition(let n) in analysis.issues {
            totalNotes.append("\(n) flown item(s) counted on a truss by position (not attached to it).")
        }
        row([.section: "Total", .name: "All points", .directLoad: .decimal(analysis.points.reduce(0) { $0 + $1.directLoad }, fractionDigits: 1),
             .designLoad: .decimal(analysis.totalDesignLoad, fractionDigits: 1),
             .hoistWeight: .decimal(analysis.points.reduce(0) { $0 + $1.selfWeight }, fractionDigits: 1),
             .anchorLoad: .decimal(analysis.totalAnchorLoad, fractionDigits: 1),
             .notes: .text(totalNotes.joined(separator: " "))])
        return csv
    }
}

public enum PowerReportCSV {
    public enum Column: String, CaseIterable, Sendable {
        case section, distro, circuit, phase, breaker, devices, watts, amps, load, status, notes
    }

    public static let headers: [Column: String] = [
        .section: "Section", .distro: "Distro", .circuit: "Circuit", .phase: "Phase", .breaker: "Breaker (A)",
        .devices: "Devices", .watts: "Power (W)", .amps: "Current (A)", .load: "Breaker load (%)", .status: "Status", .notes: "Notes",
    ]

    public static func statusText(_ s: PowerAnalysis.Status) -> String {
        switch s { case .ok: "OK"; case .caution: "Near limit (80 % or more)"; case .overloaded: "Over breaker rating" }
    }

    public static func systemText(_ s: PowerSystem) -> String {
        switch s {
        case .threePhase400: "400 V three-phase (230 V per phase)"
        case .singlePhase230: "230 V single-phase"
        case .threePhase208: "208 V three-phase (120 V per phase)"
        case .singlePhase120: "120 V single-phase"
        }
    }

    public static func write(_ analysis: PowerAnalysis) -> CSVWriter {
        var csv = CSVWriter()
        let columns = Column.allCases
        csv.append(disclaimerRecord(ProductionEstimate.power, ProductionEstimate.powerFrench, columns: columns.count))
        csv.append(columns.map { headers[$0] ?? $0.rawValue })
        func row(_ values: [Column: CSVWriter.Field]) { csv.append(columns.map { values[$0] ?? .empty }) }
        let setup = analysis.setup
        let devices = Dictionary(analysis.devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for c in analysis.circuits {
            row([.section: "Circuit", .distro: .text(c.circuit.distro.isEmpty ? nil : c.circuit.distro), .circuit: .text(c.circuit.name),
                 .phase: .text(c.circuit.phase.rawValue), .breaker: .decimal(c.circuit.breakerAmps, fractionDigits: 0),
                 .devices: .int(c.deviceIDs.count), .watts: .decimal(c.watts, fractionDigits: 0), .amps: .decimal(c.amps, fractionDigits: 1),
                 .load: .decimal(c.loadFraction.map { $0 * 100 }, fractionDigits: 0), .status: .text(statusText(c.status))])
        }
        let imbalance = analysis.imbalancePercent
        for ph in analysis.phases {
            row([.section: "Phase", .phase: .text(ph.phase.rawValue),
                 .devices: .int(analysis.circuits.filter { $0.circuit.phase == ph.phase }.reduce(0) { $0 + $1.deviceIDs.count }),
                 .watts: .decimal(ph.watts, fractionDigits: 0), .amps: .decimal(ph.amps, fractionDigits: 1)])
        }
        for c in analysis.circuits {
            for id in c.deviceIDs {
                guard let d = devices[id] else { continue }
                row([.section: "Device", .distro: .text(c.circuit.distro.isEmpty ? nil : c.circuit.distro), .circuit: .text(c.circuit.name),
                     .phase: .text(c.circuit.phase.rawValue), .devices: .int(d.units), .watts: .decimal(d.watts, fractionDigits: 0),
                     .notes: .text([d.name, d.isOverride ? "power entered by user" : nil].compactMap { $0 }.joined(separator: "; "))])
            }
        }
        for d in analysis.devices where d.circuitID == nil {
            row([.section: "Unassigned", .devices: .int(d.units), .watts: .decimal(d.watts, fractionDigits: 0),
                 .notes: .text([d.name, d.isOverride ? "power entered by user" : nil].compactMap { $0 }.joined(separator: "; "))])
        }
        var notes = [systemText(setup.system), "power factor \(CSVWriter.number(setup.effectivePowerFactor, fractionDigits: 2))"]
        if let imbalance { notes.append("phase imbalance \(CSVWriter.number(imbalance, fractionDigits: 1)) % (largest deviation from the mean phase current)") }
        if analysis.unassignedWatts > 0 { notes.append("unassigned \(CSVWriter.number(analysis.unassignedWatts, fractionDigits: 0)) W") }
        if !analysis.fixturesWithoutPower.isEmpty { notes.append("\(analysis.fixturesWithoutPower.count) fixture(s) without power data: totals are low") }
        row([.section: "Total", .devices: .int(analysis.devices.count), .watts: .decimal(analysis.totalWatts, fractionDigits: 0),
             .notes: .text(notes.joined(separator: "; "))])
        return csv
    }
}

/// Writes ``RiggingAnalysis`` as CSV. Always the whole document, hidden items included: a
/// partial rig would give wrong point loads.
public struct RiggingCSVExporter: Exporter {
    public let catalog: ProductCatalog
    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }
    public var formats: [InterchangeFormat] { [.riggingCSV] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = Self.exportData(document, fileName: url.lastPathComponent, catalog: catalog)
        try CSVExport.write(data, to: url)
        return report
    }

    public static func exportData(_ document: StageDocument, fileName: String = "rigging.csv",
                                  catalog: ProductCatalog = .bundled) -> (Data, ExportReport) {
        let analysis = RiggingAnalysis(document: document, catalog: catalog)
        var report = ExportReport(formatID: InterchangeFormat.riggingCSV.id, sourceName: fileName)
        report.converted("rigging points", count: analysis.points.count)
        report.note(ProductionEstimate.rigging, severity: .warning)
        if analysis.points.isEmpty { report.note("No rigging points (hoists or support objects) in the document.") }
        let over = analysis.points.filter { $0.status == .overloaded }.count
        if over > 0 { report.note("\(over) rigging point(s) over their working load limit.", severity: .warning) }
        if !analysis.unriggedFlownItems.isEmpty {
            report.note("\(analysis.unriggedFlownItems.count) flown item(s) have no rigging point or truss above them and are in no load.",
                        severity: .warning)
        }
        if analysis.runs.contains(where: { $0.kind == .unsupported || $0.kind == .unstable }) {
            report.note("Some truss runs have fewer than two rigging points.", severity: .warning)
        }
        return (RiggingReportCSV.write(analysis, catalog: catalog).data, report)
    }
}

/// Writes ``PowerAnalysis`` as CSV (whole document, hidden items included).
public struct PowerCSVExporter: Exporter {
    public let catalog: ProductCatalog
    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }
    public var formats: [InterchangeFormat] { [.powerCSV] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = Self.exportData(document, fileName: url.lastPathComponent, catalog: catalog)
        try CSVExport.write(data, to: url)
        return report
    }

    public static func exportData(_ document: StageDocument, fileName: String = "power.csv",
                                  catalog: ProductCatalog = .bundled) -> (Data, ExportReport) {
        let analysis = PowerAnalysis(document: document, catalog: catalog)
        var report = ExportReport(formatID: InterchangeFormat.powerCSV.id, sourceName: fileName)
        report.converted("circuits", count: analysis.circuits.count)
        report.note(ProductionEstimate.power, severity: .warning)
        let over = analysis.circuits.filter { $0.status == .overloaded }.count
        if over > 0 { report.note("\(over) circuit(s) over their breaker rating.", severity: .warning) }
        let unassigned = analysis.unassignedDeviceIDs.count
        if unassigned > 0 { report.note("\(unassigned) device(s) are not assigned to a circuit.") }
        return (PowerReportCSV.write(analysis).data, report)
    }
}
