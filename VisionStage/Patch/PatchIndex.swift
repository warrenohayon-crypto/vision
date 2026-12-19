//
//  PatchIndex.swift
//  VisionStage
//
//  The patch report, indexed for the patch sheet (card L1-02). Built once per document change,
//  off the main actor (`PatchModel`): rows with their sort keys and display text, the issues of
//  each fixture and slot, the issue groups, the conflicting channels per universe and the
//  products that need a channel count. Views look things up here instead of calling
//  `PatchReport.issues(for:)` (a scan of every issue) per row. Foundation and VisionStageCore
//  only (tested in AppLogicTests).
//

import Foundation
import VisionStageCore

/// Fixture number, then ID text in natural order, then nothing: the table's "Fixture ID" order.
nonisolated struct FixtureSortKey: Comparable, Hashable, Sendable {
    var number: Int?
    var text: String

    static func < (a: Self, b: Self) -> Bool {
        switch (a.number, b.number) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        if a.text.isEmpty != b.text.isEmpty { return !a.text.isEmpty }
        let r = a.text.localizedStandardCompare(b.text)
        return r == .orderedSame ? a.text < b.text : r == .orderedAscending
    }
}

/// One row of the patch table: a `PatchEntry` with what the table shows and sorts by. Sort keys
/// are never optional (missing values sort last), as `KeyPathComparator` needs.
nonisolated struct PatchRow: Identifiable, Hashable, Sendable {
    var entry: PatchEntry
    var id: PatchEntry.ID { entry.id }
    var nodeID: NodeID { entry.nodeID }
    /// Position in the report (document order), the tie-breaker of every sort.
    var order: Int

    var fixtureKey: FixtureSortKey
    var fixtureIDText: String
    var name: String
    var typeName: String
    var mode: String
    /// From 1.
    var breakNumber: Int
    var universeKey: Int
    var addressKey: Int
    var footprintKey: Int
    var lastChannelKey: Int
    /// Errors × 1000 + warnings: errors sort first when descending.
    var issueKey: Int
    var errorCount: Int
    var warningCount: Int
    /// Lowercased text the search field matches.
    var searchText: String

    var hasIssues: Bool { errorCount + warningCount > 0 }

    var universeText: String { entry.address.map { PatchFormat.number($0.universe) } ?? "" }
    var addressText: String { entry.address.map { PatchFormat.number($0.address) } ?? "" }
    var footprintText: String { entry.footprint.channels.map(PatchFormat.number) ?? "?" }
    var lastChannelText: String { entry.lastChannel.map(PatchFormat.number) ?? "" }
    var breakText: String { PatchFormat.number(breakNumber) }

    /// The ordering used when no column is sorted: fixture ID, then document order.
    static func defaultOrder(_ a: PatchRow, _ b: PatchRow) -> Bool {
        a.fixtureKey != b.fixtureKey ? a.fixtureKey < b.fixtureKey : a.order < b.order
    }
}

/// The issues of one code, for the issues panel.
nonisolated struct PatchIssueGroup: Identifiable, Sendable {
    var code: PatchIssue.Code
    var severity: PatchIssue.Severity
    /// Indices into ``PatchIndex/issues``, in report order.
    var issueIndices: [Int]
    var id: PatchIssue.Code { code }
}

/// A catalog product used by fixtures without a GDTF footprint: a row of the channel-count table.
nonisolated struct PatchProductNeed: Identifiable, Sendable, Hashable {
    var productID: String
    var name: String
    var fixtureCount: Int
    /// The document's count for it, if any.
    var channels: Int?
    var id: String { productID }
}

nonisolated struct PatchIndex: Sendable {
    var report: PatchReport
    /// One per report entry, in report order.
    var rows: [PatchRow]
    /// Row indices per fixture.
    var rowsByNode: [NodeID: [Int]]
    var issues: [PatchIssue] { report.issues }
    /// Issue indices per fixture (every fixture an issue names).
    var issuesByNode: [NodeID: [Int]]
    /// Issues by code, in the report's order (errors first).
    var groups: [PatchIssueGroup]
    /// Overlapping channels per universe, merged.
    var conflicts: [Int: [ClosedRange<Int>]]
    /// Fixture labels for sentences and the universe view.
    var labels: [NodeID: String]
    var multiBreak: Set<NodeID>
    /// Products of fixtures without a GDTF footprint, by name.
    var productNeeds: [PatchProductNeed]
    var errorCount: Int
    var warningCount: Int

    /// An empty index.
    init() {
        report = PatchReport(); rows = []; rowsByNode = [:]; issuesByNode = [:]; groups = []; conflicts = [:]
        labels = [:]; multiBreak = []; productNeeds = []; errorCount = 0; warningCount = 0
    }

    /// Builds the index. Linear in fixtures and issues (plus the report's own sorts); run it off
    /// the main actor for large documents.
    /// - Parameters:
    ///   - productNames: display names of catalog products, by ID (the app's names are
    ///     main-actor-bound, so they are passed in).
    ///   - unnamed: the label of a fixture without name or ID.
    init(document: StageDocument, productNames: [String: String], unnamed: String = "?") {
        let counts = PatchChannelCounts(document: document)
        let report = document.patchReport(footprints: counts.footprints)
        self.report = report

        // Issues per fixture and per slot; group by code.
        var issuesByNode: [NodeID: [Int]] = [:]
        var issuesBySlot: [PatchSlot: [Int]] = [:]
        var groups: [PatchIssueGroup] = []
        var conflicts: [Int: [ClosedRange<Int>]] = [:]
        var errorCount = 0, warningCount = 0
        for (i, issue) in report.issues.enumerated() {
            for id in issue.nodeIDs { issuesByNode[id, default: []].append(i) }
            switch issue {
            case let .overlap(a, b, universe, channels):
                issuesBySlot[a, default: []].append(i)
                if b != a { issuesBySlot[b, default: []].append(i) }
                conflicts[universe, default: []].append(channels)
            case .exceedsUniverse(let s, _, _, _), .invalidAddress(let s, _, _), .unknownFootprint(let s, _), .duplicateBreak(let s):
                issuesBySlot[s, default: []].append(i)
            case .duplicateFixtureNumber, .duplicateFixtureID:
                break   // fixture-wide: counted on every row of the fixture below
            }
            if groups.last?.code == issue.code {
                groups[groups.count - 1].issueIndices.append(i)
            } else {
                groups.append(PatchIssueGroup(code: issue.code, severity: issue.severity, issueIndices: [i]))
            }
            if issue.severity == .error { errorCount += 1 } else { warningCount += 1 }
        }
        self.issuesByNode = issuesByNode
        self.groups = groups
        self.conflicts = conflicts.mapValues(Self.merge)
        self.errorCount = errorCount
        self.warningCount = warningCount

        // Rows.
        var rows: [PatchRow] = []
        rows.reserveCapacity(report.entries.count)
        var rowsByNode: [NodeID: [Int]] = [:]
        var labels: [NodeID: String] = [:]
        var needs: [String: Int] = [:]
        var needCounted: Set<NodeID> = []
        for (order, e) in report.entries.enumerated() {
            let node = document.node(e.nodeID)
            let fixture = node?.kind.fixture
            let idText = e.fixtureID?.trimmingCharacters(in: .whitespaces) ?? ""
            let typeName = fixture?.gdtf.flatMap { document.fixtureTypes[$0.fixtureTypeID]?.name }
                ?? fixture?.catalogProductID.flatMap { productNames[$0] } ?? ""
            if labels[e.nodeID] == nil {
                labels[e.nodeID] = Self.label(name: e.name, idText: idText, unnamed: unnamed)
            }
            // Products whose count comes, or would come, from the document's table.
            if let product = fixture?.catalogProductID, e.footprint.channels == nil || e.footprint.source == .catalogFallback,
               needCounted.insert(e.nodeID).inserted {
                needs[product, default: 0] += 1
            }
            // Issues on this row: its slot's, plus the fixture-wide ones.
            var errors = 0, warnings = 0
            var seen: Set<Int> = []
            for i in issuesBySlot[e.slot] ?? [] where seen.insert(i).inserted {
                if report.issues[i].severity == .error { errors += 1 } else { warnings += 1 }
            }
            for i in issuesByNode[e.nodeID] ?? [] where seen.insert(i).inserted {
                switch report.issues[i] {
                case .duplicateFixtureNumber, .duplicateFixtureID: errors += 1
                default: break
                }
            }
            let a = e.address
            let row = PatchRow(
                entry: e, order: order,
                fixtureKey: FixtureSortKey(number: e.fixtureIDNumeric, text: idText),
                fixtureIDText: idText, name: e.name, typeName: typeName, mode: e.modeName ?? "",
                breakNumber: PatchFootprints.gdtfBreak(forPatchBreak: e.dmxBreak),
                universeKey: a?.universe ?? .max,
                addressKey: e.absoluteAddress ?? .max,
                footprintKey: e.footprint.channels ?? .max,
                lastChannelKey: e.lastChannel ?? .max,
                issueKey: errors * 1000 + warnings, errorCount: errors, warningCount: warnings,
                searchText: [idText, e.name, typeName, e.modeName ?? "", a.map(PatchFormat.address) ?? ""]
                    .joined(separator: "\u{1F}").lowercased())
            rowsByNode[e.nodeID, default: []].append(rows.count)
            rows.append(row)
        }
        self.rows = rows
        self.rowsByNode = rowsByNode
        self.labels = labels
        self.multiBreak = Set(rowsByNode.filter { $0.value.count > 1 }.keys)

        // Products in the channel-count table: those in use, plus any already counted.
        var productIDs = Set(needs.keys)
        productIDs.formUnion(counts.channels.keys)
        productNeeds = productIDs.map { id in
            PatchProductNeed(productID: id, name: productNames[id] ?? id, fixtureCount: needs[id] ?? 0, channels: counts.channels[id])
        }.sorted { a, b in
            let r = a.name.localizedStandardCompare(b.name)
            return r == .orderedSame ? a.productID < b.productID : r == .orderedAscending
        }
    }

    /// "101 · Mac Aura 3", or the name or ID alone.
    static func label(name: String, idText: String, unnamed: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        switch (idText.isEmpty, n.isEmpty) {
        case (false, false): return "\(idText) · \(n)"
        case (false, true): return idText
        case (true, false): return n
        case (true, true): return unnamed
        }
    }

    static func merge(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
        var merged: [ClosedRange<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    // MARK: Lookups

    var namer: PatchNamer {
        let labels = labels, multi = multiBreak
        return PatchNamer(fixture: { labels[$0] ?? "?" }, isMultiBreak: { multi.contains($0) })
    }

    /// The issues naming a fixture, in report order (errors first).
    func issues(for nodeID: NodeID) -> [PatchIssue] {
        (issuesByNode[nodeID] ?? []).map { report.issues[$0] }
    }

    /// The rows of the given fixtures.
    func rowIDs(of nodeIDs: some Sequence<NodeID>) -> Set<PatchEntry.ID> {
        var ids: Set<PatchEntry.ID> = []
        for n in nodeIDs { for i in rowsByNode[n] ?? [] { ids.insert(rows[i].id) } }
        return ids
    }

    func usage(ofUniverse universe: Int) -> UniverseUsage? { report.universes.first { $0.universe == universe } }

    /// The occupants of a universe at a channel (several when they overlap).
    static func occupants(of usage: UniverseUsage, at channel: Int) -> [UniverseOccupant] {
        usage.occupants.filter { $0.channels.contains(channel) }
    }
}
