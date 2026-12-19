//
//  ImportReportSummary.swift
//  VisionStage
//
//  What the import report sheet shows (card I-08): counts, the merge's effect on the document,
//  the size and the unit and axis decisions, warnings, and what was approximated or dropped. A
//  re-import that would replace existing objects with less (I-08b) says what will be lost, kind
//  by kind. The app's own text is localized through Localizable.xcstrings (P3-01); the
//  importers' English messages go through `ReportText`. UI-free; checked on the Mac by
//  AppLogicTests.
//

import Foundation
import VisionStageInterchange

nonisolated struct ImportReportSummary: Sendable, Equatable {
    struct Row: Sendable, Equatable, Identifiable {
        var id: String { category }
        var category: String
        var label: String
        var converted: Int
        var approximated: Int
        var lost: Int
    }

    /// One kind of loss of a re-import, and whether its existing objects are kept as they are.
    struct ReimportLine: Sendable, Equatable, Identifiable {
        var id: String { kind.rawValue }
        var kind: ReimportImpact.Kind
        /// What will happen, e.g. "3 fixtures will be linked to another GDTF type…".
        var text: String
        /// The label of the option that keeps those objects as they are.
        var skipLabel: String
        var isSkipped: Bool
    }

    struct Issue: Sendable, Equatable, Identifiable {
        var id: Int
        var isLost: Bool
        var category: String
        var text: String
        var source: String?
    }

    var fileName: String
    var formatName: String
    /// "12 converted, 0 approximated, 3 lost".
    var totals: String
    var converted: Int
    var approximated: Int
    var lost: Int
    /// What the merge does to the document, one line per non-zero count.
    var placement: [String]
    /// True if the import would change nothing (an unchanged re-import).
    var isNoOp: Bool
    /// "Size: 3.00 × 1.00 × 1.00 m (W × D × H)", if the import has geometry.
    var size: String?
    /// The unit and up-axis used, and where each came from.
    var decisions: [String]
    /// Warnings (assumed units, suspicious size …), in the UI language when ``ReportText`` can.
    var warnings: [String]
    var notes: [String]
    var rows: [Row]
    /// Approximated and lost items, capped per category by the importer.
    var issues: [Issue]
    /// Messages the importer did not keep (over its per-category cap).
    var hiddenIssueCount: Int
    /// What a re-import would lose by replacing existing objects; empty for a plain import.
    var reimport: [ReimportLine] = []

    var isClean: Bool {
        approximated == 0 && lost == 0 && warnings.isEmpty && reimport.allSatisfy(\.isSkipped)
    }

    init(_ prepared: PreparedImport) {
        self.init(report: prepared.report, fileName: prepared.request.fileName, formatName: prepared.request.format.name,
                  summary: prepared.summary, isNoOp: prepared.isNoOp)
        if prepared.reusedStoredOrigin {
            placement.append(String(localized: "Same offset as this file’s previous import, so it lands in the same place"))
        }
        reimport = prepared.impact.kinds.map { kind in
            ReimportLine(kind: kind, text: kind.warning(prepared.impact.count(kind)), skipLabel: kind.skipLabel,
                         isSkipped: prepared.skipped.contains(kind))
        }
    }

    /// The re-import's warning, in one sentence, or nil for a plain import.
    var reimportIntro: String? {
        guard !reimport.isEmpty else { return nil }
        return String(localized: "This file replaces objects already in the document with what the format could keep of them. Once the import is added:")
    }

    init(report: ImportReport, fileName: String, formatName: String, summary: MergeSummary?, isNoOp: Bool) {
        self.fileName = fileName
        self.formatName = formatName
        let t = report.totals
        converted = t.converted; approximated = t.approximated; lost = t.lost
        totals = String(localized: "\(t.converted) converted, \(t.approximated) approximated, \(t.lost) lost",
                        comment: "Import or export totals; each number counts objects.")
        self.isNoOp = isNoOp
        placement = summary.map(Self.placementLines) ?? []
        if let bounds = report.bounds {
            let s = bounds.size
            size = String(localized: "Size: \(Self.metres(s.x)) × \(Self.metres(s.y)) × \(Self.metres(s.z)) m (W × D × H)")
        } else {
            size = nil
        }
        if let space = report.sourceSpace {
            decisions = [
                String(localized: "Units: \(ImportLabels.unit(space.space.unit)) (\(ImportLabels.origin(space.unitOrigin)))"),
                String(localized: "Up axis: \(ImportLabels.upAxis(space.space.upAxis)) (\(ImportLabels.origin(space.upAxisOrigin)))"),
            ]
            if space.additionalScale != 1 {
                decisions.append(String(localized: "Extra scale: ×\(space.additionalScale.formatted())"))
            }
        } else {
            decisions = []
        }
        warnings = report.warnings.map { ReportText.localized($0.text) }
        notes = report.notes.filter { $0.severity == .info }.map { ReportText.localized($0.text) }
        rows = report.categories.map { category in
            let tally = report.tally(category)
            return Row(category: category, label: Self.label(forCategory: category),
                       converted: tally.converted, approximated: tally.approximated, lost: tally.lost)
        }
        issues = report.messages.enumerated().compactMap { index, message in
            guard message.outcome != .converted else { return nil }
            return Issue(id: index, isLost: message.outcome == .lost, category: Self.label(forCategory: message.category),
                         text: ReportText.localized(message.text), source: message.sourceReference)
        }
        hiddenIssueCount = report.droppedMessageCount
    }

    // MARK: Formatting

    static func placementLines(_ s: MergeSummary) -> [String] {
        var lines: [String] = []
        func add(_ n: Int, _ line: @autoclosure () -> String) { if n > 0 { lines.append(line()) } }
        // One key per line, with plural variations in the catalog.
        add(s.addedNodes.count, String(localized: "\(s.addedNodes.count) objects added"))
        add(s.updatedNodes.count, String(localized: "\(s.updatedNodes.count) objects updated"))
        add(s.movedNodes.count, String(localized: "\(s.movedNodes.count) objects moved in the tree"))
        add(s.unchangedNodes.count, String(localized: "\(s.unchangedNodes.count) objects unchanged"))
        add(s.addedLayers.count, String(localized: "\(s.addedLayers.count) layers created"))
        add(s.updatedLayers.count, String(localized: "\(s.updatedLayers.count) layers updated"))
        add(s.addedClasses.count, String(localized: "\(s.addedClasses.count) classes created"))
        add(s.addedSymbols.count, String(localized: "\(s.addedSymbols.count) symbols added"))
        add(s.addedTableEntries, String(localized: "\(s.addedTableEntries) definitions added (meshes, materials, fixture types…)"))
        if s.originOffset != .zero {
            lines.append(String(localized: "Offset applied: \(metres(s.originOffset.x)), \(metres(s.originOffset.y)), \(metres(s.originOffset.z)) m"))
        }
        return lines
    }

    /// A length in metres with two decimals, in the user's number format.
    static func metres(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    /// Display names for the categories the importers use; others are shown as they are.
    static func label(forCategory category: String) -> String {
        if let label = knownCategory(category) { return label }
        if category.hasPrefix("gdtf."), let inner = knownCategory(String(category.dropFirst(5))) {
            return String(localized: "GDTF: \(inner)")
        }
        return category
    }

    private static func knownCategory(_ category: String) -> String? {
        switch category {
        case "fixture": String(localized: "Fixtures")
        case "layer": String(localized: "Layers")
        case "class": String(localized: "Classes")
        case "mesh": String(localized: "Meshes")
        case "material": String(localized: "Materials")
        case "symbol": String(localized: "Symbols")
        case "group": String(localized: "Groups")
        case "node": String(localized: "Objects")
        case "position": String(localized: "Hanging Positions")
        case "truss": String(localized: "Trusses")
        case "support": String(localized: "Supports")
        case "videoScreen": String(localized: "Video Screens")
        case "projector": String(localized: "Video Projectors")
        case "sceneObject": String(localized: "Scene Objects")
        case "texture": String(localized: "Textures")
        case "animation": String(localized: "Animations")
        case "camera": String(localized: "Cameras")
        case "light": String(localized: "Lights")
        case "fixtureType": String(localized: "Fixture Types")
        case "geometry": String(localized: "Geometry")
        // The CSV reports' tallies (P1-01).
        case "items": String(localized: "Items")
        case "fixtures": String(localized: "Fixtures")
        // PDF sheets (D3-01).
        case "sheets": String(localized: "Sheets")
        case "viewports": String(localized: "Viewports")
        // Rigging and power estimates (P1-02).
        case "rigging points": String(localized: "Rigging Points")
        case "circuits": String(localized: "Circuits")
        default: nil
        }
    }
}
