//
//  PatchActionSheets.swift
//  VisionStage
//
//  The patch sheet's action sheets (card L1-02): Auto-Patch (options, then a preview of the plan
//  with the fixtures left out and why, before anything is applied), Renumber, and the
//  document's channel counts per product.
//

import SwiftUI
import VisionStageCore

/// The orders offered for auto-patch and renumbering.
enum PatchOrderChoice: String, CaseIterable, Identifiable {
    case fixtureID, leftToRight, tableOrder, document
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixtureID: String(localized: "patch.order.fixtureID", defaultValue: "Fixture ID", comment: "Auto-patch order.")
        case .leftToRight: String(localized: "patch.order.leftToRight", defaultValue: "Position: Left to Right", comment: "Auto-patch order: by position on stage, left to right, then front to back, then low to high.")
        case .tableOrder: String(localized: "patch.order.table", defaultValue: "Table Order", comment: "Auto-patch order: the order of the selected rows in the patch table.")
        case .document: String(localized: "patch.order.document", defaultValue: "Scene Order", comment: "Auto-patch order: the order of the scene list.")
        }
    }

    var order: FixtureOrder {
        switch self {
        case .fixtureID: .fixtureID
        case .leftToRight: .leftToRight
        case .tableOrder: .selection
        case .document: .document
        }
    }
}

// MARK: - Auto-patch

struct AutoPatchSheet: View {
    let model: PatchModel
    /// The selected fixtures, in the table's order.
    let nodeIDs: [NodeID]
    @Environment(\.dismiss) private var dismiss

    @State private var start = "1.1"
    @State private var gap = 0
    @State private var order: PatchOrderChoice = .fixtureID
    @State private var breakLayout: BreakLayout = .sequential
    @State private var continueInNextUniverses = true
    @State private var assumeFootprint = false
    @State private var assumedFootprint = 1
    @State private var plan: Result<AutoPatchPlan, PatchError>?

    private var editor: StageEditor { model.editor }

    /// Rows listed in the preview (a form is not lazy everywhere); the counts cover them all.
    static let previewLimit = 200

    /// The options, or nil when the start address doesn't parse.
    private var options: AutoPatchOptions? {
        guard case .address(let a) = PatchAddressInput.parseAddress(start, universe: 1, dmxBreak: 0) else { return nil }
        return AutoPatchOptions(universe: a.universe, startAddress: a.address, gap: gap, order: order.order,
                                breakLayout: breakLayout, continueInNextUniverses: continueInNextUniverses,
                                assumedFootprint: assumeFootprint ? assumedFootprint : nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Start Address") {
                        TextField("1.1", text: $start)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(options == nil ? Color.red : Color.primary)
                            .monospacedDigit()
                    }
                    Button("After the Last Used Channel") { start = nextFreeStart() }
                    Stepper("Gap after each fixture: \(gap)", value: $gap, in: 0...64)
                    Picker("Order", selection: $order) {
                        ForEach(PatchOrderChoice.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Multi-Break Fixtures", selection: $breakLayout) {
                        Text("One after the other").tag(BreakLayout.sequential)
                        Text("Same address, next universes").tag(BreakLayout.sameAddressNextUniverses)
                    }
                    Toggle("Continue in the next universes", isOn: $continueInNextUniverses)
                } header: {
                    Text("Selected fixtures: \(nodeIDs.count)")
                } footer: {
                    Text("Type 2.101 for universe 2, address 101. Channels used by fixtures outside the selection are never reused.")
                }
                Section {
                    Toggle("Patch fixtures of unknown channel count", isOn: $assumeFootprint)
                    if assumeFootprint {
                        Stepper("Channels assumed per break: \(assumedFootprint)", value: $assumedFootprint, in: 1...512)
                    }
                } header: {
                    Text("Unknown Channel Counts")
                } footer: {
                    Text("Better: set each product’s channel count (Actions › Channel Counts…) so the patch check knows it too.")
                }
                preview
            }
            .formStyle(.grouped)
            .navigationTitle("Auto-Patch")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if let options, editor.autoPatch(nodeIDs, options: options) { dismiss() }
                    }
                    .disabled(!canApply)
                }
            }
            .task(id: options) { await updatePlan() }
        }
    }

    private var canApply: Bool {
        guard options != nil, case .success(let p)? = plan else { return false }
        return !p.patches.isEmpty
    }

    @ViewBuilder
    private var preview: some View {
        switch plan {
        case nil:
            Section("Preview") { ProgressView() }
        case .failure:
            Section("Preview") {
                Label("These options are not valid.", systemImage: "xmark.octagon").foregroundStyle(.red)
            }
        case .success(let p):
            let labels = model.index?.labels ?? [:]
            let unpatching = Set(p.patches.compactMap { $0.value == nil ? $0.key : nil })
            Section {
                ForEach(p.order.prefix(Self.previewLimit), id: \.self) { id in
                    LabeledContent(labels[id] ?? "?") {
                        Text(addresses(p.patches[id] ?? nil)).monospacedDigit()
                    }
                }
                if p.order.count > Self.previewLimit {
                    Text("… and \(PatchFormat.number(p.order.count - Self.previewLimit)) more").foregroundStyle(.secondary)
                }
            } header: {
                Text("To patch: \(p.order.count)")
            }
            if !p.skipped.isEmpty {
                Section {
                    ForEach(Array(p.skipped.prefix(Self.previewLimit).enumerated()), id: \.offset) { _, skip in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(labels[skip.nodeID] ?? "?")
                            Text(PatchIssueText.skip(skip.reason, wasUnpatched: unpatching.contains(skip.nodeID)))
                                .font(.caption)
                                .foregroundStyle(unpatching.contains(skip.nodeID) ? Color.red : Color.orange)
                        }
                    }
                    if p.skipped.count > Self.previewLimit {
                        Text("… and \(PatchFormat.number(p.skipped.count - Self.previewLimit)) more").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Left out: \(p.skipped.count)")
                }
            }
        }
    }

    private func addresses(_ patch: DMXPatch?) -> String {
        guard let patch else { return "—" }
        return patch.addresses.map(PatchFormat.address).joined(separator: ", ")
    }

    /// The channel after the last used one, over all universes ("1.1" when nothing is patched).
    private func nextFreeStart() -> String {
        guard let last = model.index?.report.universes.last, let end = last.used.last?.upperBound else { return "1.1" }
        return end >= DMXAddress.channelsPerUniverse ? "\(last.universe + 1).1" : "\(last.universe).\(end + 1)"
    }

    /// Plans off the main actor (a large selection takes a moment), after a short pause so typing
    /// doesn't plan on every keystroke.
    private func updatePlan() async {
        plan = nil   // never apply against a preview of other options
        guard let options else { plan = .failure(.invalidOptions); return }
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        let document = editor.document, ids = nodeIDs
        let result = await Task.detached(priority: .userInitiated) { () -> Result<AutoPatchPlan, PatchError> in
            do {
                return .success(try AutoPatch.plan(ids, in: document, options: options, footprints: document.patchFootprints))
            } catch let e as PatchError {
                return .failure(e)
            } catch {
                return .failure(.invalidOptions)
            }
        }.value
        if !Task.isCancelled { plan = result }
    }
}

// MARK: - Renumber

struct RenumberSheet: View {
    let model: PatchModel
    let nodeIDs: [NodeID]
    @Environment(\.dismiss) private var dismiss

    @State private var start = 1
    @State private var step = 1
    @State private var order: PatchOrderChoice = .leftToRight
    @State private var setsIDText = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("First Number") {
                        TextField("1", value: $start, format: .number.grouping(.never))
                            .multilineTextAlignment(.trailing)
                    }
                    Stepper("Step: \(step)", value: $step, in: 1...100)
                    Picker("Order", selection: $order) {
                        ForEach(PatchOrderChoice.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Also set the fixture ID text", isOn: $setsIDText)
                } header: {
                    Text("Selected fixtures: \(nodeIDs.count)")
                } footer: {
                    Text("Multipatch fixtures take their parent’s number.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Renumber Fixtures")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if model.editor.renumber(nodeIDs, start: start, step: step, order: order.order, setsIDText: setsIDText) { dismiss() }
                    }
                    .disabled(nodeIDs.isEmpty)
                }
            }
        }
    }
}

// MARK: - Channel counts

/// The document's channel count per catalog product, for fixtures without a GDTF footprint.
struct ChannelCountsSheet: View {
    let model: PatchModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let needs = model.index?.productNeeds, !needs.isEmpty {
                        ForEach(needs) { need in
                            LabeledContent {
                                CommitTextField(title: String(localized: "Channels"), value: need.channels.map(PatchFormat.number) ?? "") { text in
                                    let t = text.trimmingCharacters(in: .whitespaces)
                                    if t.isEmpty { return model.editor.setChannelCount(need.productID, nil) }
                                    guard t.allSatisfy(\.isASCII), let n = Int(t), (0...PatchChannelCounts.maximum).contains(n) else { return false }
                                    return model.editor.setChannelCount(need.productID, n == 0 ? nil : n)
                                }
                                .frame(maxWidth: 90)
                                .monospacedDigit()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(need.name)
                                    Text("Fixtures: \(need.fixtureCount)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Text("Every fixture has a GDTF channel count.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Channels per DMX Break")
                } footer: {
                    Text("The library has no DMX data. Enter how many channels each product uses in its DMX mode; the counts are saved in this document. Fixtures with a GDTF file use the GDTF instead.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Channel Counts")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
