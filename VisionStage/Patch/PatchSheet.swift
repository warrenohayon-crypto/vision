//
//  PatchSheet.swift
//  VisionStage
//
//  The DMX patch sheet of a document window (card L1-02): the entry points (a toolbar button,
//  the menu command "Patch…" ⇧⌘P), the sheet with its table or universe view, the issues panel,
//  and the actions on the selection. Platform-neutral SwiftUI (visionOS, iPad, Mac). The state
//  and the logic are in `PatchModel`, `PatchIndex` and `StageEditor+Patch`.
//

import SwiftUI
import VisionStageCore

extension View {
    /// Adds the patch sheet for `editor`'s document, and makes its `PatchModel` available to the
    /// inspector. Attach it to a column of the window's split view, next to `.importExport`.
    func patchSheet(editor: StageEditor) -> some View {
        modifier(PatchSheetModifier(editor: editor))
    }
}

extension FocusedValues {
    /// The patch sheet of the focused document window, for the menu bar.
    @Entry var patchModel: PatchModel?
}

/// The menu-bar command (Mac, and iPad with a keyboard).
struct PatchCommands: Commands {
    @FocusedValue(\.patchModel) private var model

    var body: some Commands {
        #if os(macOS)
        // The app doesn't print yet: File › Page Setup… would take ⇧⌘P from Patch….
        CommandGroup(replacing: .printItem) {}
        #endif
        CommandGroup(after: .importExport) {
            Button("Patch…") { model?.isSheetPresented = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model == nil)
        }
    }
}

private struct PatchSheetModifier: ViewModifier {
    @State private var model: PatchModel

    init(editor: StageEditor) {
        _model = State(initialValue: PatchModel(editor: editor))
    }

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .environment(model)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.isSheetPresented = true
                    } label: {
                        Label("Patch", systemImage: "cable.connector")
                    }
                    .help("DMX patch: addresses, conflicts and universes")
                }
            }
            .focusedSceneValue(\.patchModel, model)
            .sheet(isPresented: $model.isSheetPresented) {
                PatchSheetView(model: model)
                    .environment(model)
                    .patchSheetFrame()
            }
    }
}

extension View {
    func patchSheetFrame() -> some View {
        #if os(macOS)
        frame(minWidth: 940, idealWidth: 1180, minHeight: 560, idealHeight: 760)
        #elseif os(visionOS)
        frame(minWidth: 1000, idealWidth: 1200, minHeight: 640, idealHeight: 760)
        #else
        presentationSizing(.page)
        #endif
    }
}

// MARK: - The sheet

/// What the sheet shows in its main area.
enum PatchSheetMode: String, CaseIterable, Identifiable {
    case table, universes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .table: String(localized: "patch.mode.table", defaultValue: "Fixtures", comment: "Patch sheet: the table view.")
        case .universes: String(localized: "patch.mode.universes", defaultValue: "Universes", comment: "Patch sheet: the universe view.")
        }
    }
    var icon: String { self == .table ? "tablecells" : "chart.bar.xaxis" }
}

/// A secondary sheet over the patch sheet.
enum PatchAction: String, Identifiable {
    case autoPatch, renumber, channelCounts
    var id: String { rawValue }
}

struct PatchSheetView: View {
    @Bindable var model: PatchModel
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var mode: PatchSheetMode = .table
    @State private var showIssues: Bool?
    @State private var action: PatchAction?
    @State private var confirmUnpatch = false

    private var editor: StageEditor { model.editor }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    /// The issues panel shows by default except in a narrow layout.
    private var issuesShown: Binding<Bool> {
        Binding(get: { showIssues ?? !isCompact }, set: { showIssues = $0 })
    }

    // The controls live in the sheet's content, not its toolbar: a Mac sheet's toolbar reliably
    // shows only the confirmation and cancellation buttons (the import sheet's precedent).
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        switch mode {
                        case .table: PatchTableView(model: model)
                        case .universes: PatchUniversesView(model: model)
                        }
                        Divider()
                        statusBar
                    }
                    if issuesShown.wrappedValue {
                        Divider()
                        PatchIssuesPanel(model: model) { action = .channelCounts }
                            .frame(width: isCompact ? 280 : 340)
                    }
                }
            }
            .navigationTitle("DMX Patch")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { model.retain() }
        .onDisappear { model.release() }
        .onChange(of: editor.selectedID, initial: true) { _, id in model.editorSelectionChanged(id) }
        .sheet(item: $action) { action in
            Group {
                switch action {
                case .autoPatch: AutoPatchSheet(model: model, nodeIDs: model.selectedNodeIDs)
                case .renumber: RenumberSheet(model: model, nodeIDs: model.selectedNodeIDs)
                case .channelCounts: ChannelCountsSheet(model: model)
                }
            }
            #if os(macOS)
            .frame(minWidth: 520, idealWidth: 600, minHeight: 480, idealHeight: 620)
            #endif
        }
        .confirmationDialog("Unpatch the selected fixtures?", isPresented: $confirmUnpatch, titleVisibility: .visible) {
            Button("Unpatch", role: .destructive) { editor.unpatch(model.selectedNodeIDs) }
        } message: {
            Text("Their DMX addresses are removed. You can undo this.")
        }
    }

    /// View switch, search, filter, actions, undo and the issues toggle.
    private var header: some View {
        HStack(spacing: 12) {
            Picker("View", selection: $mode) {
                ForEach(PatchSheetMode.allCases) { m in
                    Label(m.title, systemImage: m.icon).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Name, ID, type or address", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !model.searchText.isEmpty {
                    Button { model.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Clear the search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .frame(minWidth: 140, maxWidth: 320)
            Toggle(isOn: $model.onlyProblems) {
                Label("Only Problems", systemImage: "exclamationmark.triangle")
            }
            .toggleStyle(.button)
            .help("Show only rows with patch issues")
            Spacer(minLength: 0)
            Button { editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .labelStyle(.iconOnly)
                .disabled(!editor.canUndo)
                .help("Undo")
            Button { editor.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .labelStyle(.iconOnly)
                .disabled(!editor.canRedo)
                .help("Redo")
            actionsMenu
                .fixedSize()
            Toggle(isOn: issuesShown) {
                Label("Issues", systemImage: "sidebar.trailing")
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            .help("Show or hide the issues panel")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var actionsMenu: some View {
        let hasSelection = !model.selection.isEmpty
        return Menu {
            Section {
                Button("Auto-Patch…", systemImage: "wand.and.stars") { action = .autoPatch }
                    .disabled(!hasSelection)
                Button("Renumber…", systemImage: "number") { action = .renumber }
                    .disabled(!hasSelection)
                Button("Unpatch", systemImage: "xmark.circle", role: .destructive) { confirmUnpatch = true }
                    .disabled(!hasSelection)
            }
            Section {
                Button("Select All", systemImage: "checklist") { model.selectRows { _ in true } }
                Button("Select Unpatched", systemImage: "circle.dashed") { model.selectRows { !$0.entry.isPatched } }
                Button("Select Rows with Problems", systemImage: "exclamationmark.triangle") { model.selectRows(where: \.hasIssues) }
            }
            Section {
                Button("Channel Counts…", systemImage: "number.square") { action = .channelCounts }
            }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
    }

    private var statusBar: some View {
        let index = model.index
        let fixtures = index?.rowsByNode.count ?? 0
        let unpatched = index?.rows.filter { !$0.entry.isPatched }.count ?? 0
        return HStack(spacing: 16) {
            Text("Fixtures: \(fixtures)")
            Text("Unpatched rows: \(unpatched)")
            Text("Universes: \(index?.report.universes.count ?? 0)")
            if let index {
                Label("Errors: \(index.errorCount)", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(index.errorCount > 0 ? Color.red : Color.secondary)
                Label("Warnings: \(index.warningCount)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(index.warningCount > 0 ? Color.orange : Color.secondary)
            }
            Spacer()
            if !model.selection.isEmpty {
                Text("Selected rows: \(model.selection.count)")
            }
            if model.isComputing {
                ProgressView().controlSize(.small)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }
}

// MARK: - Issues panel

/// The issues, grouped by kind. Tapping one selects its fixtures (in the table and the editor).
struct PatchIssuesPanel: View {
    let model: PatchModel
    let openChannelCounts: () -> Void
    @State private var collapsed: Set<PatchIssue.Code> = [.unknownFootprint]

    var body: some View {
        Group {
            if let index = model.index {
                if index.groups.isEmpty {
                    ContentUnavailableView("No Patch Issues", systemImage: "checkmark.seal",
                                           description: Text("No overlaps, no invalid addresses, no duplicate fixture numbers."))
                } else {
                    list(index)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Issues")
    }

    private func list(_ index: PatchIndex) -> some View {
        let namer = index.namer
        return List {
            if index.groups.contains(where: { $0.code == .unknownFootprint }) {
                Button("Set Channel Counts…", systemImage: "number.square", action: openChannelCounts)
            }
            ForEach(index.groups) { group in
                Section(isExpanded: Binding(
                    get: { !collapsed.contains(group.code) },
                    set: { if $0 { collapsed.remove(group.code) } else { collapsed.insert(group.code) } }
                )) {
                    ForEach(group.issueIndices, id: \.self) { i in
                        let issue = index.issues[i]
                        Button {
                            model.select(nodes: issue.nodeIDs)
                        } label: {
                            Text(PatchIssueText.sentence(issue, names: namer))
                                .font(.callout)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Image(systemName: group.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(group.severity == .error ? Color.red : Color.orange)
                        Text(PatchIssueText.title(group.code))
                        Spacer()
                        Text(group.issueIndices.count, format: .number)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        // The sidebar style makes the sections collapsible on every platform.
        .listStyle(.sidebar)
    }
}

// MARK: - Inspector

/// The selected fixture's patch issues, for the inspector's Patch section (card L1-02).
struct PatchInspectorIssues: View {
    let nodeID: NodeID
    @Environment(PatchModel.self) private var model: PatchModel?

    var body: some View {
        if let model {
            let issues = model.issueSentences(for: nodeID)
            Group {
                if model.index == nil {
                    LabeledContent("Patch Check") { ProgressView().controlSize(.small) }
                } else if issues.isEmpty {
                    Label("No patch issues", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                        Label {
                            Text(issue.text).font(.callout)
                        } icon: {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                        }
                    }
                }
            }
            // On the one view that is always there, so every retain has its release.
            Button("Open Patch…", systemImage: "cable.connector") { model.isSheetPresented = true }
                .onAppear { model.retain() }
                .onDisappear { model.release() }
        }
    }
}
