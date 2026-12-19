//
//  ContentView.swift
//  VisionStage
//
//  Created by Warren Ohayon on 05/03/2026.
//

import SwiftUI
import VisionStageCore

// MARK: - Main Content View (Control Panel)

/// One document's window: the scene tree, the inspector or overview, and the toolbar.
///
/// Views read `editor.document` (the panel's copy), never `editor.store.document`, so a 3D drag
/// doesn't re-render the panel on every frame (see `StageEditor`).
struct ContentView: View {
    let document: StageFileDocument
    @Environment(StageViewModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    #if os(visionOS)
    @Environment(\.openImmersiveSpace) var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) var dismissImmersiveSpace
    @State private var isTogglingImmersive = false
    @State private var immersiveErrorMessage: String?
    #endif
    @State private var showAddSheet = false
    @State private var showEventSheet = false
    @State private var showReadProblems = false
    /// Hidden to the detail column while presenting (P3-02).
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// The editor this window wired to its undo manager and the 3D space, to hand both over when
    /// SwiftUI gives the window a new document (File › Revert, a newer version from another
    /// device).
    @State private var attachedEditor: StageEditor?

    private var editor: StageEditor { document.editor }
    #if os(visionOS)
    /// True when the 3D space is open on this document.
    private var showsThisDocument: Bool { model.isImmersiveSpaceOpen && model.activeEditor === editor }
    #endif

    var body: some View {
        // Every per-window controller (import/export, sheets, patch, looks, rigging, modelling,
        // presentation, live input …) is `@State` made for one editor: a new document identity
        // rebuilds them all for the new editor instead of leaving them editing the old one.
        windowContent
            .id(ObjectIdentifier(document))
            .onAppear {
                attach(editor)
                if model.activeEditor == nil { model.activeEditor = editor }
                showReadProblems = !document.readProblems.isEmpty
            }
            .onChange(of: undoManager) { _, manager in editor.undoManager = manager }
            .onChange(of: ObjectIdentifier(document)) {
                // Same window, new document: hand over the undo manager and the 3D space.
                let previous = attachedEditor
                attach(editor)
                if let previous, model.activeEditor === previous { model.activeEditor = editor }
                showReadProblems = !document.readProblems.isEmpty
            }
            .onDisappear {
                // The window is closing: its document closes with it, so the 3D
                // space can't keep showing (and editing) it.
                editor.undoManager = nil
                attachedEditor = nil
                guard model.activeEditor === editor else { return }
                model.activeEditor = nil
                #if os(visionOS)
                if model.isImmersiveSpaceOpen {
                    Task { await dismissImmersiveSpace() }
                }
                #endif
            }
            #if os(visionOS) && DEBUG
            // Debug/demo: launch with `-autoImmersive` to open the 3D view at start (debug builds only).
            .task {
                if ProcessInfo.processInfo.arguments.contains("-autoImmersive"), !model.isImmersiveSpaceOpen {
                    model.activeEditor = editor
                    let result = await openImmersiveSpace(id: StageViewModel.immersiveSpaceID)
                    model.isImmersiveSpaceOpen = (result == .opened)
                }
            }
            #endif
    }

    /// Wires `editor` to the window's undo manager, taking the previous editor's steps off it.
    private func attach(_ editor: StageEditor) {
        if let attachedEditor, attachedEditor !== editor { attachedEditor.undoManager = nil }
        editor.undoManager = undoManager
        attachedEditor = editor
    }

    private var windowContent: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(editor: editor)
        } detail: {
            #if os(visionOS)
            DetailView(editor: editor)
                // While presenting, the window is the presenter's remote (P3-02).
                .presentationRemote(editor: editor)
                // The toolbar must live on a column: attached to the split
                // view itself, visionOS doesn't show it at all.
                .toolbar { toolbarContent }
                .importExport(editor: editor)
                .aboutButton()
                .patchSheet(editor: editor)
                .sheetsEditor(editor: editor)
                .liveInput(editor: editor)
                .looksAndCues(editor: editor)
                .riggingAndPower(editor: editor)
                .modeling(editor: editor)
            #else
            // Mac and iPad: the 3D and plan views, with the inspector beside them (F-09).
            StageWorkspaceView(editor: editor)
                .toolbar { toolbarContent }
                .importExport(editor: editor)
                .aboutButton()
                .patchSheet(editor: editor)
                .sheetsEditor(editor: editor)
                .liveInput(editor: editor)
                .looksAndCues(editor: editor)
                .riggingAndPower(editor: editor)
                .modeling(editor: editor)
            #endif
        }
        .sheet(isPresented: $showAddSheet) {
            LibraryBrowserView(editor: editor)
        }
        .sheet(isPresented: $showEventSheet) {
            EventInfoSheet(editor: editor)
        }
        .presentationWindow(editor: editor, columnVisibility: $columnVisibility)
        .alert("Error", isPresented: Binding(
            get: { editor.errorMessage != nil },
            set: { if !$0 { editor.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editor.errorMessage ?? "")
        }
        .alert("Incomplete File", isPresented: $showReadProblems) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(readProblemsText)
        }
    }

    private var readProblemsText: String {
        let n = document.readProblems.count
        return String(localized: "\(n) problems were found while opening (missing files or invalid data). The document is still usable.")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .stageLeading) {
            Button {
                showEventSheet = true
            } label: {
                Label("Event", systemImage: "calendar.badge.plus")
            }
            Button {
                editor.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!editor.canUndo)
            Button {
                editor.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!editor.canRedo)
        }
        ToolbarItem(placement: .stageTrailing) {
            PresentToolbarButton(editor: editor)
        }
        ToolbarItem(placement: .stageTrailing) {
            Button {
                showAddSheet = true
            } label: {
                Label("Library", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        #if os(visionOS)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                toggleImmersiveSpace()
            } label: {
                if showsThisDocument {
                    Label("Close 3D", systemImage: "xmark.circle")
                } else {
                    Label("3D View", systemImage: "vision.pro")
                }
            }
            .buttonStyle(.bordered)
            .disabled(isTogglingImmersive)
            .alert(
                "3D View",
                isPresented: Binding(
                    get: { immersiveErrorMessage != nil },
                    set: { if !$0 { immersiveErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(immersiveErrorMessage ?? "")
            }
            .tint(showsThisDocument ? .red : .green)
        }
        #endif
    }

    #if os(visionOS)
    /// Opens the space on this document, closes it if it shows this document, or switches it to
    /// this document if it shows another one.
    private func toggleImmersiveSpace() {
        guard !isTogglingImmersive else { return }
        if model.isImmersiveSpaceOpen && model.activeEditor !== editor {
            model.activeEditor = editor
            return
        }
        isTogglingImmersive = true
        Task {
            defer { isTogglingImmersive = false }
            if model.isImmersiveSpaceOpen {
                await dismissImmersiveSpace()
                model.isImmersiveSpaceOpen = false
            } else {
                model.activeEditor = editor
                switch await openImmersiveSpace(id: StageViewModel.immersiveSpaceID) {
                case .opened:
                    model.isImmersiveSpaceOpen = true
                case .userCancelled:
                    model.isImmersiveSpaceOpen = false
                case .error:
                    model.isImmersiveSpaceOpen = false
                    immersiveErrorMessage = String(localized: "Couldn’t open the 3D view. Try again.")
                @unknown default:
                    model.isImmersiveSpaceOpen = false
                }
            }
        }
    }
    #endif
}

// MARK: - Sidebar

/// Layers and classes (with visibility), then the scene tree.
struct SidebarView: View {
    @Bindable var editor: StageEditor

    var body: some View {
        let doc = editor.document
        List(selection: $editor.selectedID) {
            Section("Layers") {
                ForEach(doc.layers) { layer in
                    VisibilityRow(name: layer.name, count: doc.nodeIDs(onLayer: layer.id).count,
                                  isVisible: layer.isVisible, isLocked: layer.isLocked) {
                        editor.setLayerVisible(layer.id, !layer.isVisible)
                    }
                }
            }
            Section("Classes") {
                ForEach(Self.sortedClasses(doc)) { cls in
                    VisibilityRow(name: Self.className(cls), count: doc.nodeIDs(inClass: cls.id).count,
                                  isVisible: cls.isVisible, isLocked: false, color: cls.color.map(Color.init(linear:))) {
                        editor.setClassVisible(cls.id, !cls.isVisible)
                    }
                }
            }
            Section("Scene") {
                OutlineGroup(SceneTreeItem.tree(of: doc), children: \.children) { item in
                    if let node = doc.node(item.id) {
                        NodeRow(editor: editor, node: node, document: doc)
                            .tag(item.id)
                    }
                }
            }
        }
        .navigationTitle("Items (\(doc.sceneNodeIDs().count))")
        .listStyle(.sidebar)
    }

    static func sortedClasses(_ doc: StageDocument) -> [StageClass] {
        doc.classes.sorted { a, b in
            if a.id == StageClass.noneID { return true }
            if b.id == StageClass.noneID { return false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func className(_ cls: StageClass) -> String {
        cls.id == StageClass.noneID
            ? String(localized: "class.none", defaultValue: "None", comment: "The built-in class that stands for no class.")
            : cls.name
    }
}

/// A scene node and its children, for `OutlineGroup`.
struct SceneTreeItem: Identifiable {
    let id: NodeID
    var children: [SceneTreeItem]?

    /// The scene tree; each node appears once even if a corrupt file has a cycle.
    static func tree(of doc: StageDocument) -> [SceneTreeItem] {
        var visited = Set<NodeID>()
        func item(_ id: NodeID) -> SceneTreeItem? {
            guard visited.insert(id).inserted, let node = doc.node(id) else { return nil }
            let children = node.childIDs.compactMap(item)
            return SceneTreeItem(id: id, children: children.isEmpty ? nil : children)
        }
        return doc.sceneRootIDs.compactMap(item)
    }
}

/// A layer or class with its node count and a visibility button.
struct VisibilityRow: View {
    let name: String
    let count: Int
    let isVisible: Bool
    let isLocked: Bool
    var color: Color? = nil
    let toggle: () -> Void

    var body: some View {
        HStack {
            if let color {
                Circle().fill(color).frame(width: 10, height: 10)
            }
            Text(name)
                .foregroundStyle(isVisible ? .primary : .secondary)
            if isLocked {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(count, format: .number).foregroundStyle(.secondary).font(.caption)
            Button(action: toggle) {
                Image(systemName: isVisible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(isVisible ? Text("Hide") : Text("Show"))
        }
    }
}

struct NodeRow: View {
    let editor: StageEditor
    let node: StageNode
    let document: StageDocument

    private var product: CatalogProduct? {
        StageTotals.productID(of: node).flatMap { ProductCatalog.bundled.product(id: $0) }
    }

    private var isActive: Bool { document.isEffectivelyVisible(node.id) }

    var body: some View {
        HStack {
            Image(systemName: product?.category.icon ?? node.kind.tag.icon)
                .foregroundStyle(isActive ? (document.classes[node.classID]?.color.map(Color.init(linear:)) ?? .accentColor) : .gray)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name)
                    .font(.body)
                    .foregroundStyle(isActive ? .primary : .secondary)
                Text(product?.displayName ?? node.kind.tag.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if node.isLocked {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
            }
            Circle()
                .fill(isActive ? Color.green : Color.gray)
                .frame(width: 8, height: 8)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                editor.setVisible(node.id, !node.isVisible)
            } label: {
                if node.isVisible {
                    Label("Deactivate", systemImage: "pause.circle")
                } else {
                    Label("Activate", systemImage: "play.circle")
                }
            }
            Divider()
            Button(role: .destructive) {
                editor.delete(node.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

extension Color {
    /// A document colour (linear light).
    nonisolated init(linear c: StageColor) {
        self.init(.sRGBLinear, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }
}

// MARK: - Detail View

struct DetailView: View {
    let editor: StageEditor

    var body: some View {
        if let id = editor.selectedID, editor.document.node(id) != nil {
            NodeInspectorView(editor: editor, id: id)
                .id(id)
        } else {
            StageOverviewView(editor: editor)
        }
    }
}

struct StageOverviewView: View {
    let editor: StageEditor

    private let statColumns = [GridItem(.adaptive(minimum: 160), spacing: 16)]

    var body: some View {
        let doc = editor.document
        let totals = StageTotals(document: doc)
        let event = EventInfo(document: doc)
        ScrollView {
            VStack(spacing: 20) {
                // Event header
                VStack(spacing: 8) {
                    Image(systemName: "music.note.house.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(.blue.gradient)
                    Text(event.name)
                        .font(.largeTitle.bold())
                    if !event.venue.isEmpty {
                        Text(event.venue)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    if let date = event.date ?? doc.info.createdAt {
                        Text(date.formatted(date: .long, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 20)

                // Stats
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: statColumns, spacing: 16) {
                        StatCard(title: String(localized: "Items"), value: totals.itemCount.formatted(), icon: "square.3.layers.3d", color: .blue)
                        StatCard(title: String(localized: "overview.active", defaultValue: "Active", comment: "Overview stat card: the number of active items (plural in French)."), value: totals.activeCount.formatted(), icon: "checkmark.circle.fill", color: .green)
                        StatCard(title: String(localized: "Inactive"), value: totals.inactiveCount.formatted(), icon: "pause.circle.fill", color: .orange)
                        StatCard(title: String(localized: "Flown Weight"), value: Self.decimal(totals.flownWeight / 1000, 2) + " t", icon: "arrow.up.to.line", color: .red)
                        StatCard(title: String(localized: "Ground Weight"), value: Self.decimal(totals.groundWeight / 1000, 2) + " t", icon: "scalemass.fill", color: .gray)
                        StatCard(title: String(localized: "Power"), value: Self.decimal(Double(totals.totalPower) / 1000, 1) + " kW", icon: "bolt.fill", color: .yellow)
                        if event.capacity > 0 {
                            StatCard(title: String(localized: "Capacity"), value: event.capacity.formatted(), icon: "person.3.fill", color: .purple)
                        }
                    }

                    if totals.itemsWithoutData > 0 {
                        Label("\(totals.itemsWithoutData) items without weight or product data",
                              systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }

                    Text("Approximate totals, active items only (item, layer and class visible). Flown means mounted “Flown” (the same rule as the 3D view). Always check the manufacturer’s data sheet before loading or rigging anything.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                // Category breakdown
                VStack(alignment: .leading, spacing: 12) {
                    Text("Breakdown by Type")
                        .font(.headline)
                        .padding(.horizontal)
                    ForEach(CatalogCategory.allCases) { category in
                        if let count = totals.countByCategory[category], count > 0 {
                            BreakdownRow(icon: category.icon, title: category.displayName, count: count)
                        }
                    }
                    if let count = totals.countByCategory[nil], count > 0 {
                        BreakdownRow(icon: "questionmark.square.dashed", title: String(localized: "No Product"), count: count)
                    }
                }

                if !event.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Notes")
                            .font(.headline)
                        Text(event.notes)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                }
            }
            .padding(.bottom, 30)
        }
        .navigationTitle("Overview")
    }

    /// `value` with `digits` decimals, in the user's number format.
    static func decimal(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }
}

struct BreakdownRow: View {
    let icon: String
    let title: String
    let count: Int

    var body: some View {
        HStack {
            Image(systemName: icon)
                .frame(width: 24)
                .foregroundStyle(.secondary)
            Text(title)
            Spacer()
            Text(count, format: .number)
                .foregroundStyle(.secondary)
                .bold()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.title.bold())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Inspector

/// Edits one node through commands (each edit is one undo step).
struct NodeInspectorView: View {
    let editor: StageEditor
    let id: NodeID

    var body: some View {
        let doc = editor.document
        if let node = doc.node(id) {
            form(node, doc)
        }
    }

    @ViewBuilder
    private func form(_ node: StageNode, _ doc: StageDocument) -> some View {
        let product = StageTotals.productID(of: node).flatMap { ProductCatalog.bundled.product(id: $0) }
        let quantity = StageTotals.quantity(of: node)
        let units = doc.units
        Form {
            if let product {
                Section("Product") {
                    LabeledContent("Model", value: product.displayName)
                    LabeledContent("Category", value: "\(product.category.displayName) · \(product.displayFamily)")
                    LabeledContent("Dimensions", value: product.dimensionText)
                    if product.weight > 0 {
                        LabeledContent("Weight", value: StageOverviewView.decimal(product.weight * Double(quantity), 1) + " kg")
                    }
                    if product.power > 0 {
                        LabeledContent("Power Draw", value: "\(product.power * quantity) W")
                    }
                    if product.isStackable, node.kind.parametric != nil {
                        Stepper("Boxes: \(quantity)", value: Binding(
                            get: { quantity },
                            set: { editor.setParameter(id, "quantity", .int($0), actionName: String(localized: "Box Count")) }
                        ), in: 1...24)
                    }
                }
            }
            Section("General") {
                LabeledContent("Name") {
                    CommitTextField(title: String(localized: "Name"), value: node.name) { text in
                        editor.rename(id, to: text)
                        return true
                    }
                }
                Picker("Layer", selection: Binding(
                    get: { node.layerID },
                    set: { if let layerID = $0 { editor.setLayer(id, layerID) } }
                )) {
                    if node.layerID == nil {
                        Text("None").tag(LayerID?.none)
                    }
                    ForEach(doc.layers) { layer in
                        Text(layer.name).tag(Optional(layer.id))
                    }
                }
                Picker("Class", selection: Binding(
                    get: { node.classID },
                    set: { editor.setClass(id, $0) }
                )) {
                    ForEach(SidebarView.sortedClasses(doc)) { cls in
                        Text(SidebarView.className(cls)).tag(cls.id)
                    }
                }
                Toggle("Active", isOn: Binding(get: { node.isVisible }, set: { editor.setVisible(id, $0) }))
                Toggle("Locked (select only, no moving)",
                       isOn: Binding(get: { node.isLocked }, set: { editor.setLocked(id, $0) }))
                if let mounting = editor.mounting(of: id) {
                    Picker("Mounting", selection: Binding(get: { mounting }, set: { editor.setMounting(id, $0) })) {
                        ForEach(StageEditor.Mounting.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                }
            }

            Section("3D Position") {
                ForEach(Axis.allCases) { axis in
                    LabeledContent(axis.title) {
                        CommitTextField(title: axis.title, value: units.format(node.transform.translation[axis.rawValue])) { text in
                            guard let metres = try? units.parseLength(text) else { return false }
                            var p = node.transform.translation
                            p[axis.rawValue] = metres
                            editor.setTransform(id, TransformEditing.withTranslation(node.transform, p))
                            return true
                        }
                    }
                }
                LabeledContent("Rotation") {
                    CommitTextField(title: String(localized: "Rotation"), value: Self.format(TransformEditing.yawDegrees(node.transform), "°")) { text in
                        guard let degrees = Self.number(text, suffixes: ["°"]) else { return false }
                        editor.setTransform(id, TransformEditing.withYaw(node.transform, degrees: degrees), actionName: String(localized: "Rotation"))
                        return true
                    }
                }
                LabeledContent("Scale") {
                    CommitTextField(title: String(localized: "Scale"), value: Self.format(TransformEditing.uniformScale(node.transform), "x")) { text in
                        guard let scale = Self.number(text, suffixes: ["x", "×"]), scale > 0 else { return false }
                        editor.setTransform(id, TransformEditing.withUniformScale(node.transform, scale), actionName: String(localized: "Scale"))
                        return true
                    }
                }
            }

            if let fixture = node.kind.fixture {
                FixturePatchSection(editor: editor, id: id, fixture: fixture)
            }
            if node.kind.parametric?.typeID == .deck { DeckInspectorSection(editor: editor, id: id) }
            if node.kind.parametric?.typeID == .videoScreen { LEDWallInspectorSection(editor: editor, id: id) }
            if node.kind.parametric?.typeID == .product { LineArrayInspectorSection(editor: editor, id: id) }
            ModelingInspectorSection(editor: editor, id: id)

            Section {
                Button(role: .destructive) {
                    editor.delete(id)
                } label: {
                    Label("Delete This Item", systemImage: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(node.name)
    }

    /// The model axes (Z up) with the Phase 0 meanings.
    enum Axis: Int, CaseIterable, Identifiable {
        case x = 0, y = 1, z = 2
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .x: return String(localized: "X (left/right)")
            case .y: return String(localized: "Y (depth)")
            case .z: return String(localized: "Z (height)")
            }
        }
    }

    static func format(_ value: Double, _ suffix: String) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + suffix
    }

    /// A number typed with a dot or comma decimal mark, with an optional suffix.
    static func number(_ text: String, suffixes: [String]) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces)
        for s in suffixes where t.hasSuffix(s) { t = String(t.dropLast(s.count)).trimmingCharacters(in: .whitespaces) }
        return Double(t.replacingOccurrences(of: ",", with: "."))
    }
}

/// A fixture's patch fields.
struct FixturePatchSection: View {
    let editor: StageEditor
    let id: NodeID
    let fixture: FixtureData

    var body: some View {
        Section("Patch") {
            LabeledContent("Fixture ID") {
                CommitTextField(title: String(localized: "Fixture ID"), value: fixture.fixtureID ?? "") { text in
                    let value = text.trimmingCharacters(in: .whitespaces)
                    editor.editFixture(id, actionName: String(localized: "Fixture ID")) { f in
                        f.fixtureID = value.isEmpty ? nil : value
                        f.fixtureIDNumeric = Int(value)
                    }
                    return true
                }
            }
            LabeledContent("Unit Number") {
                CommitTextField(title: String(localized: "Unit Number"), value: fixture.unitNumber.map(String.init) ?? "") { text in
                    let value = text.trimmingCharacters(in: .whitespaces)
                    guard value.isEmpty || Int(value) != nil else { return false }
                    editor.editFixture(id, actionName: String(localized: "Unit Number")) { $0.unitNumber = Int(value) }
                    return true
                }
            }
            LabeledContent("Universe") {
                CommitTextField(title: String(localized: "Universe"), value: fixture.patch?.universe.map(String.init) ?? "") { text in
                    patch(universe: text, address: fixture.patch?.address.map(String.init) ?? "")
                }
            }
            LabeledContent("Address") {
                CommitTextField(title: String(localized: "Address"), value: fixture.patch?.address.map(String.init) ?? "") { text in
                    patch(universe: fixture.patch?.universe.map(String.init) ?? "1", address: text)
                }
            }
            if let mode = fixture.modeName {
                LabeledContent("Mode", value: mode)
            }
            PatchInspectorIssues(nodeID: id)
        }
    }

    /// Sets the primary DMX address. An empty or 0 address removes the patch.
    private func patch(universe: String, address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        if a.isEmpty || a == "0" {
            editor.editFixture(id, actionName: String(localized: "Unpatch")) { $0.patch = nil }
            return true
        }
        let u = universe.trimmingCharacters(in: .whitespaces)
        guard let addressValue = Int(a), let universeValue = Int(u.isEmpty ? "1" : u),
              DMXAddress(universe: universeValue, address: addressValue).isValid else { return false }
        editor.editFixture(id, actionName: String(localized: "Patch")) { f in
            var addresses = f.patch?.addresses ?? []
            let primaryBreak = f.patch?.primary?.dmxBreak ?? 0
            addresses.removeAll { $0.dmxBreak == primaryBreak }
            addresses.append(DMXAddress(dmxBreak: primaryBreak, universe: universeValue, address: addressValue))
            addresses.sort { $0.dmxBreak < $1.dmxBreak }
            f.patch = DMXPatch(addresses: addresses)
        }
        return true
    }
}

/// A text field that commits when you press Return or leave it, not on every keystroke. `commit`
/// returns false when the text is invalid; the field then turns red and keeps the text.
struct CommitTextField: View {
    let title: String
    /// The current value, formatted.
    let value: String
    let commit: (String) -> Bool

    @State private var text = ""
    @State private var isInvalid = false
    @State private var refreshAfterCommit = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $text)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(isInvalid ? Color.red : Color.primary)
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in
                if !focused { apply() }
            }
            .onChange(of: value, initial: true) { _, newValue in
                if !isFocused || refreshAfterCommit {
                    text = newValue
                    isInvalid = false
                    refreshAfterCommit = false
                }
            }
    }

    private func apply() {
        guard text != value else { isInvalid = false; return }
        if commit(text) {
            isInvalid = false
            refreshAfterCommit = true
            text = value   // replaced by the new formatted value when it arrives
        } else {
            isInvalid = true
        }
    }
}

// MARK: - Add Element Sheet

/// A generic element without a catalog product (a plain box), as in Phase 0.
struct AddElementSheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) var dismiss

    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("New Item") {
                    TextField("Item Name", text: $name)
                }
            }
            .navigationTitle("Add Item")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        editor.addCustomElement(named: name)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
        .frame(minWidth: 400, minHeight: 300)
    }
}

// MARK: - Event Info Sheet

struct EventInfoSheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) var dismiss
    @State private var event = EventInfo(document: StageDocument())
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    TextField("Event Name", text: $event.name)
                    TextField("Venue", text: $event.venue)
                    DatePicker("Date", selection: $date)
                    Stepper("Capacity: \(event.capacity)", value: $event.capacity, in: 0...100000, step: 100)
                }
                Section("Notes") {
                    TextEditor(text: $event.notes)
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle("Event Info")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        var edited = event
                        edited.date = date
                        editor.setEventInfo(edited)
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 450)
        .onAppear {
            event = EventInfo(document: editor.document)
            date = event.date ?? editor.document.info.createdAt ?? Date()
        }
    }
}

#if os(visionOS)
#Preview(windowStyle: .automatic) {
    ContentView(document: StageFileDocument.empty())
        .environment(StageViewModel())
}
#else
#Preview {
    ContentView(document: StageFileDocument.empty())
        .environment(StageViewModel())
}
#endif
