//
//  PatchTableView.swift
//  VisionStage
//
//  The patch table (card L1-02): one row per DMX break of each fixture, sortable, searchable,
//  with the universe and address edited in place. `Table` only builds the visible rows, so it
//  stays responsive with 10,000 fixtures; sorting and filtering happen in `PatchModel`, once per
//  change, not in `body`.
//

import SwiftUI
import VisionStageCore

struct PatchTableView: View {
    @Bindable var model: PatchModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var editor: StageEditor { model.editor }

    /// iPhone-narrow layouts show only the first column: it then carries the essentials.
    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        if model.index == nil {
            ProgressView("Checking the patch…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.displayedRows.isEmpty {
            ContentUnavailableView(model.index?.rows.isEmpty == true ? "No Fixtures" : "No Matching Rows",
                                   systemImage: "cable.connector",
                                   description: Text(model.index?.rows.isEmpty == true
                                                     ? "Add lighting fixtures from the library to patch them."
                                                     : "Change the search or turn off “Only Problems”."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                table
                    .onChange(of: model.scrollTarget, initial: true) { _, target in
                        guard let target else { return }
                        proxy.scrollTo(target)
                        model.scrollTarget = nil
                    }
            }
        }
    }

    private var table: some View {
        Table(model.displayedRows, selection: $model.selection, sortOrder: $model.sortOrder) {
            Group {
                TableColumn("Fixture ID", value: \PatchRow.fixtureKey) { (row: PatchRow) in
                    FirstColumnCell(row: row, isCompact: isCompact)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Name", value: \PatchRow.name)
                    .width(min: 100, ideal: 180)
                TableColumn("Type", value: \PatchRow.typeName)
                    .width(min: 100, ideal: 170)
                TableColumn("Mode", value: \PatchRow.mode)
                    .width(min: 60, ideal: 110)
                TableColumn("Break", value: \PatchRow.breakNumber) { row in
                    Text(row.breakText).monospacedDigit()
                }
                .width(min: 40, ideal: 50)
            }
            Group {
                TableColumn("Universe", value: \PatchRow.universeKey) { row in
                    PatchFieldCell(title: String(localized: "Universe"), value: row.universeText) { text in
                        editor.applyPatchInput(PatchAddressInput.parseUniverse(text, address: row.entry.address?.address, dmxBreak: row.entry.dmxBreak),
                                               to: row.nodeID, dmxBreak: row.entry.dmxBreak)
                    }
                }
                .width(min: 60, ideal: 70)
                TableColumn("Address", value: \PatchRow.addressKey) { row in
                    PatchFieldCell(title: String(localized: "Address"), value: row.addressText) { text in
                        editor.applyPatchInput(PatchAddressInput.parseAddress(text, universe: row.entry.address?.universe, dmxBreak: row.entry.dmxBreak),
                                               to: row.nodeID, dmxBreak: row.entry.dmxBreak)
                    }
                    .help(row.entry.absoluteAddress.map { String(localized: "Absolute address \(PatchFormat.number($0)). Type 2.101 for universe 2, address 101, or an absolute address.") }
                          ?? String(localized: "Type 2.101 for universe 2, address 101, or an absolute address."))
                }
                .width(min: 60, ideal: 80)
                TableColumn("Channels", value: \PatchRow.footprintKey) { row in
                    Text(row.footprintText)
                        .monospacedDigit()
                        .foregroundStyle(row.entry.footprint.channels == nil ? Color.orange : Color.primary)
                        .help(footprintHelp(row))
                }
                .width(min: 50, ideal: 70)
                TableColumn("Last Channel", value: \PatchRow.lastChannelKey) { row in
                    Text(row.lastChannelText).monospacedDigit()
                }
                .width(min: 50, ideal: 80)
                TableColumn("Issues", value: \PatchRow.issueKey) { row in
                    IssueCell(model: model, row: row)
                }
                .width(min: 50, ideal: 70)
            }
        }
        .contextMenu(forSelectionType: PatchEntry.ID.self) { ids in
            if !ids.isEmpty {
                Button("Unpatch", systemImage: "xmark.circle") {
                    var seen: Set<NodeID> = []
                    editor.unpatch(ids.map(\.slot.nodeID).filter { seen.insert($0).inserted })
                }
            }
        }
    }

    private func footprintHelp(_ row: PatchRow) -> String {
        switch row.entry.footprint {
        case .known(_, .gdtfBreak), .known(_, .gdtfMode):
            String(localized: "From the fixture’s GDTF mode.")
        case .known(_, .catalogFallback):
            String(localized: "From this document’s channel counts (Actions › Channel Counts…).")
        case .unknown(let reason):
            PatchIssueText.reason(reason)
        }
    }
}

/// The fixture ID; in a narrow layout (only the first column shows) also the name and address.
private struct FirstColumnCell: View {
    let row: PatchRow
    let isCompact: Bool

    var body: some View {
        if isCompact { compact } else { Text(row.fixtureIDText).monospacedDigit() }
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(PatchIndex.label(name: row.name, idText: row.fixtureIDText, unnamed: ""))
            HStack {
                Text(row.entry.address.map(PatchFormat.address) ?? "—").monospacedDigit()
                if row.breakNumber > 1 { Text("Break \(row.breakText)") }
                if row.hasIssues {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(row.errorCount > 0 ? Color.red : Color.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// An editable universe or address cell (commits on Return or when it loses focus).
private struct PatchFieldCell: View {
    let title: String
    let value: String
    let commit: (String) -> Bool

    var body: some View {
        CommitTextField(title: title, value: value, commit: commit)
            .textFieldStyle(.plain)
            .monospacedDigit()
    }
}

/// The issue count of a row, with the sentences on hover.
private struct IssueCell: View {
    let model: PatchModel
    let row: PatchRow

    var body: some View {
        if row.hasIssues {
            HStack(spacing: 4) {
                Image(systemName: row.errorCount > 0 ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(row.errorCount > 0 ? Color.red : Color.orange)
                Text(row.errorCount + row.warningCount, format: .number)
            }
            .help(model.issueSentences(for: row.nodeID).map(\.text).joined(separator: "\n"))
        }
    }
}
