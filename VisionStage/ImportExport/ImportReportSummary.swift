//
//  ImportReportSummary.swift
//  VisionStage
//
//  What the import report sheet shows, in French (card I-08): counts, the merge's effect on the
//  document, the size and the unit and axis decisions, warnings, and what was approximated or
//  dropped. A re-import that would replace existing objects with less (I-08b) says what will be
//  lost, kind by kind. The importers' English messages go through `ReportFrench`. UI-free;
//  checked on the Mac by AppLogicTests.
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
        /// What will happen, e.g. "3 appareils seront reliés à un autre type GDTF…".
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
    /// "12 convertis, 0 approximé, 3 perdus".
    var totals: String
    var converted: Int
    var approximated: Int
    var lost: Int
    /// What the merge does to the document, one line per non-zero count.
    var placement: [String]
    /// True if the import would change nothing (an unchanged re-import).
    var isNoOp: Bool
    /// "Taille : 3,00 × 1,00 × 1,00 m (L × P × H)", if the import has geometry.
    var size: String?
    /// The unit and up-axis used, and where each came from.
    var decisions: [String]
    /// Warnings (assumed units, suspicious size …), in French when ``ReportFrench`` knows them.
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
            placement.append("Même décalage que l’import précédent de ce fichier, pour qu’il retombe au même endroit")
        }
        reimport = prepared.impact.kinds.map { kind in
            ReimportLine(kind: kind, text: kind.warning(prepared.impact.count(kind)), skipLabel: kind.skipLabel,
                         isSkipped: prepared.skipped.contains(kind))
        }
    }

    /// The re-import's warning, in one sentence, or nil for a plain import.
    var reimportIntro: String? {
        guard !reimport.isEmpty else { return nil }
        return "Ce fichier remplace des objets déjà présents dans le document par ce que le format a pu en garder. "
            + "Une fois l’import ajouté :"
    }

    init(report: ImportReport, fileName: String, formatName: String, summary: MergeSummary?, isNoOp: Bool) {
        self.fileName = fileName
        self.formatName = formatName
        let t = report.totals
        converted = t.converted; approximated = t.approximated; lost = t.lost
        totals = [Self.count(t.converted, "converti", "convertis"),
                  Self.count(t.approximated, "approximé", "approximés"),
                  Self.count(t.lost, "perdu", "perdus")].joined(separator: ", ")
        self.isNoOp = isNoOp
        placement = summary.map(Self.placementLines) ?? []
        if let bounds = report.bounds {
            let s = bounds.size
            size = "Taille : \(Self.metres(s.x)) × \(Self.metres(s.y)) × \(Self.metres(s.z)) m (L × P × H)"
        } else {
            size = nil
        }
        if let space = report.sourceSpace {
            decisions = [
                "Unités : \(ImportLabels.unit(space.space.unit)) (\(ImportLabels.origin(space.unitOrigin)))",
                "Axe vertical : \(ImportLabels.upAxis(space.space.upAxis)) (\(ImportLabels.origin(space.upAxisOrigin)))",
            ]
            if space.additionalScale != 1 { decisions.append("Échelle supplémentaire : ×\(space.additionalScale)") }
        } else {
            decisions = []
        }
        warnings = report.warnings.map { ReportFrench.text($0.text) }
        notes = report.notes.filter { $0.severity == .info }.map { ReportFrench.text($0.text) }
        rows = report.categories.map { category in
            let tally = report.tally(category)
            return Row(category: category, label: Self.label(forCategory: category),
                       converted: tally.converted, approximated: tally.approximated, lost: tally.lost)
        }
        issues = report.messages.enumerated().compactMap { index, message in
            guard message.outcome != .converted else { return nil }
            return Issue(id: index, isLost: message.outcome == .lost, category: Self.label(forCategory: message.category),
                         text: ReportFrench.text(message.text), source: message.sourceReference)
        }
        hiddenIssueCount = report.droppedMessageCount
    }

    // MARK: Formatting

    static func placementLines(_ s: MergeSummary) -> [String] {
        var lines: [String] = []
        func add(_ n: Int, _ one: String, _ many: String) { if n > 0 { lines.append(count(n, one, many)) } }
        add(s.addedNodes.count, "objet ajouté", "objets ajoutés")
        add(s.updatedNodes.count, "objet mis à jour", "objets mis à jour")
        add(s.movedNodes.count, "objet déplacé dans l’arborescence", "objets déplacés dans l’arborescence")
        add(s.unchangedNodes.count, "objet inchangé", "objets inchangés")
        add(s.addedLayers.count, "calque créé", "calques créés")
        add(s.updatedLayers.count, "calque mis à jour", "calques mis à jour")
        add(s.addedClasses.count, "classe créée", "classes créées")
        add(s.addedSymbols.count, "symbole ajouté", "symboles ajoutés")
        add(s.addedTableEntries, "définition ajoutée (maillage, matériau, type d’appareil…)",
            "définitions ajoutées (maillages, matériaux, types d’appareil…)")
        if s.originOffset != .zero {
            lines.append("Décalage appliqué : \(metres(s.originOffset.x)), \(metres(s.originOffset.y)), \(metres(s.originOffset.z)) m")
        }
        return lines
    }

    /// "1 perdu", "0 perdu", "3 perdus" (French: 0 and 1 are singular).
    static func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n) \(n > 1 ? many : one)"
    }

    static func metres(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "fr_FR")))
    }

    /// French names for the categories the importers use; others are shown as they are.
    static func label(forCategory category: String) -> String {
        let known: [String: String] = [
            "fixture": "Appareils", "layer": "Calques", "class": "Classes", "mesh": "Maillages", "material": "Matériaux",
            "symbol": "Symboles", "group": "Groupes", "node": "Objets", "position": "Positions d’accroche",
            "truss": "Structures", "support": "Supports", "videoScreen": "Écrans vidéo", "projector": "Projecteurs vidéo",
            "sceneObject": "Objets de scène", "texture": "Textures", "animation": "Animations", "camera": "Caméras",
            "light": "Lumières", "fixtureType": "Types d’appareil", "geometry": "Géométrie",
        ]
        if let label = known[category] { return label }
        if category.hasPrefix("gdtf."), let inner = known[String(category.dropFirst(5))] { return "GDTF : \(inner)" }
        return category
    }
}
