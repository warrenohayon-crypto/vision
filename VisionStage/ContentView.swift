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

    private var editor: StageEditor { document.editor }
    #if os(visionOS)
    /// True when the 3D space is open on this document.
    private var showsThisDocument: Bool { model.isImmersiveSpaceOpen && model.activeEditor === editor }
    #endif

    var body: some View {
        NavigationSplitView {
            SidebarView(editor: editor)
        } detail: {
            #if os(visionOS)
            DetailView(editor: editor)
                // The toolbar must live on a column: attached to the split
                // view itself, visionOS doesn't show it at all.
                .toolbar { toolbarContent }
                .importExport(editor: editor)
            #else
            // Mac and iPad: the 3D and plan views, with the inspector beside them (F-09).
            StageWorkspaceView(editor: editor)
                .toolbar { toolbarContent }
                .importExport(editor: editor)
            #endif
        }
        .sheet(isPresented: $showAddSheet) {
            LibraryBrowserView(editor: editor)
        }
        .sheet(isPresented: $showEventSheet) {
            EventInfoSheet(editor: editor)
        }
        .alert("Erreur", isPresented: Binding(
            get: { editor.errorMessage != nil },
            set: { if !$0 { editor.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editor.errorMessage ?? "")
        }
        .alert("Fichier incomplet", isPresented: $showReadProblems) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(readProblemsText)
        }
        .onAppear {
            editor.undoManager = undoManager
            if model.activeEditor == nil { model.activeEditor = editor }
            showReadProblems = !document.readProblems.isEmpty
        }
        .onChange(of: undoManager) { _, manager in editor.undoManager = manager }
        .onDisappear {
            // The window is closing: its document closes with it, so the 3D
            // space can't keep showing (and editing) it.
            guard model.activeEditor === editor else { return }
            model.activeEditor = nil
            #if os(visionOS)
            if model.isImmersiveSpaceOpen {
                Task { await dismissImmersiveSpace() }
            }
            #endif
        }
        #if os(visionOS)
        // Debug/demo: launch with `-autoImmersive` to open the 3D view at start.
        .task {
            if ProcessInfo.processInfo.arguments.contains("-autoImmersive"), !model.isImmersiveSpaceOpen {
                model.activeEditor = editor
                let result = await openImmersiveSpace(id: StageViewModel.immersiveSpaceID)
                model.isImmersiveSpaceOpen = (result == .opened)
            }
        }
        #endif
    }

    private var readProblemsText: String {
        let n = document.readProblems.count
        return n == 1
            ? "1 problème a été trouvé à l’ouverture (fichier manquant ou donnée invalide). Le document reste utilisable."
            : "\(n) problèmes ont été trouvés à l’ouverture (fichiers manquants ou données invalides). Le document reste utilisable."
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .stageLeading) {
            Button {
                showEventSheet = true
            } label: {
                Label("Événement", systemImage: "calendar.badge.plus")
            }
            Button {
                editor.undo()
            } label: {
                Label("Annuler", systemImage: "arrow.uturn.backward")
            }
            .disabled(!editor.canUndo)
            Button {
                editor.redo()
            } label: {
                Label("Rétablir", systemImage: "arrow.uturn.forward")
            }
            .disabled(!editor.canRedo)
        }
        ToolbarItem(placement: .stageTrailing) {
            Button {
                showAddSheet = true
            } label: {
                Label("Bibliothèque", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        #if os(visionOS)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                toggleImmersiveSpace()
            } label: {
                Label(
                    showsThisDocument ? "Fermer 3D" : "Vue 3D",
                    systemImage: showsThisDocument ? "xmark.circle" : "vision.pro"
                )
            }
            .buttonStyle(.bordered)
            .disabled(isTogglingImmersive)
            .alert(
                "Vue 3D",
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
                    immersiveErrorMessage = "Impossible d’ouvrir la vue 3D. Réessayez."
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
            Section("Calques") {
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
            Section("Scène") {
                OutlineGroup(SceneTreeItem.tree(of: doc), children: \.children) { item in
                    if let node = doc.node(item.id) {
                        NodeRow(editor: editor, node: node, document: doc)
                            .tag(item.id)
                    }
                }
            }
        }
        .navigationTitle("Éléments (\(doc.sceneNodeIDs().count))")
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
        cls.id == StageClass.noneID ? "Aucune" : cls.name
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
            Text("\(count)").foregroundStyle(.secondary).font(.caption)
            Button(action: toggle) {
                Image(systemName: isVisible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(isVisible ? "Masquer" : "Afficher")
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
                Label(node.isVisible ? "Désactiver" : "Activer",
                      systemImage: node.isVisible ? "pause.circle" : "play.circle")
            }
            Divider()
            Button(role: .destructive) {
                editor.delete(node.id)
            } label: {
                Label("Supprimer", systemImage: "trash")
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
                        StatCard(title: "Éléments", value: "\(totals.itemCount)", icon: "square.3.layers.3d", color: .blue)
                        StatCard(title: "Actifs", value: "\(totals.activeCount)", icon: "checkmark.circle.fill", color: .green)
                        StatCard(title: "Inactifs", value: "\(totals.inactiveCount)", icon: "pause.circle.fill", color: .orange)
                        StatCard(title: "Poids accroché", value: String(format: "%.2f t", totals.flownWeight / 1000), icon: "arrow.up.to.line", color: .red)
                        StatCard(title: "Poids au sol", value: String(format: "%.2f t", totals.groundWeight / 1000), icon: "scalemass.fill", color: .gray)
                        StatCard(title: "Puissance", value: String(format: "%.1f kW", Double(totals.totalPower) / 1000), icon: "bolt.fill", color: .yellow)
                        if event.capacity > 0 {
                            StatCard(title: "Capacité", value: "\(event.capacity)", icon: "person.3.fill", color: .purple)
                        }
                    }

                    if totals.itemsWithoutData > 0 {
                        Label(
                            totals.itemsWithoutData == 1
                                ? "1 élément sans données de poids ou de produit"
                                : "\(totals.itemsWithoutData) éléments sans données de poids ou de produit",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }

                    Text("Totaux approximatifs, éléments actifs uniquement (élément, calque et classe visibles). Accroché = monté « Suspendu » (même règle que la vue 3D). Vérifiez toujours la fiche technique du fabricant avant toute charge ou accroche.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                // Category breakdown
                VStack(alignment: .leading, spacing: 12) {
                    Text("Répartition par type")
                        .font(.headline)
                        .padding(.horizontal)
                    ForEach(CatalogCategory.allCases) { category in
                        if let count = totals.countByCategory[category], count > 0 {
                            BreakdownRow(icon: category.icon, title: category.displayName, count: count)
                        }
                    }
                    if let count = totals.countByCategory[nil], count > 0 {
                        BreakdownRow(icon: "questionmark.square.dashed", title: "Sans produit", count: count)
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
        .navigationTitle("Vue d'ensemble")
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
            Text("\(count)")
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
                Section("Produit") {
                    LabeledContent("Modèle", value: product.displayName)
                    LabeledContent("Catégorie", value: "\(product.category.displayName) · \(product.family)")
                    LabeledContent("Dimensions", value: product.dimensionText)
                    if product.weight > 0 {
                        LabeledContent("Poids", value: String(format: "%.1f kg", product.weight * Double(quantity)))
                    }
                    if product.power > 0 {
                        LabeledContent("Consommation", value: "\(product.power * quantity) W")
                    }
                    if product.isStackable, node.kind.parametric != nil {
                        Stepper("Nombre de boîtes : \(quantity)", value: Binding(
                            get: { quantity },
                            set: { editor.setParameter(id, "quantity", .int($0), actionName: "Nombre de boîtes") }
                        ), in: 1...24)
                    }
                }
            }
            Section("Informations") {
                LabeledContent("Nom") {
                    CommitTextField(title: "Nom", value: node.name) { text in
                        editor.rename(id, to: text)
                        return true
                    }
                }
                Picker("Calque", selection: Binding(
                    get: { node.layerID },
                    set: { if let layerID = $0 { editor.setLayer(id, layerID) } }
                )) {
                    if node.layerID == nil {
                        Text("Aucun").tag(LayerID?.none)
                    }
                    ForEach(doc.layers) { layer in
                        Text(layer.name).tag(Optional(layer.id))
                    }
                }
                Picker("Classe", selection: Binding(
                    get: { node.classID },
                    set: { editor.setClass(id, $0) }
                )) {
                    ForEach(SidebarView.sortedClasses(doc)) { cls in
                        Text(SidebarView.className(cls)).tag(cls.id)
                    }
                }
                Toggle("Actif", isOn: Binding(get: { node.isVisible }, set: { editor.setVisible(id, $0) }))
                Toggle("Verrouillé (sélection seule, pas de déplacement)",
                       isOn: Binding(get: { node.isLocked }, set: { editor.setLocked(id, $0) }))
                if let mounting = editor.mounting(of: id) {
                    Picker("Montage", selection: Binding(get: { mounting }, set: { editor.setMounting(id, $0) })) {
                        ForEach(StageEditor.Mounting.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                }
            }

            Section("Position 3D") {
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
                    CommitTextField(title: "Rotation", value: Self.format(TransformEditing.yawDegrees(node.transform), "°")) { text in
                        guard let degrees = Self.number(text, suffixes: ["°"]) else { return false }
                        editor.setTransform(id, TransformEditing.withYaw(node.transform, degrees: degrees), actionName: "Rotation")
                        return true
                    }
                }
                LabeledContent("Échelle") {
                    CommitTextField(title: "Échelle", value: Self.format(TransformEditing.uniformScale(node.transform), "x")) { text in
                        guard let scale = Self.number(text, suffixes: ["x", "×"]), scale > 0 else { return false }
                        editor.setTransform(id, TransformEditing.withUniformScale(node.transform, scale), actionName: "Échelle")
                        return true
                    }
                }
            }

            if let fixture = node.kind.fixture {
                FixturePatchSection(editor: editor, id: id, fixture: fixture)
            }

            Section {
                Button(role: .destructive) {
                    editor.delete(id)
                } label: {
                    Label("Supprimer cet élément", systemImage: "trash")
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
            case .x: return "X (gauche/droite)"
            case .y: return "Y (profondeur)"
            case .z: return "Z (hauteur)"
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
                CommitTextField(title: "Fixture ID", value: fixture.fixtureID ?? "") { text in
                    let value = text.trimmingCharacters(in: .whitespaces)
                    editor.editFixture(id, actionName: "Fixture ID") { f in
                        f.fixtureID = value.isEmpty ? nil : value
                        f.fixtureIDNumeric = Int(value)
                    }
                    return true
                }
            }
            LabeledContent("Numéro d’unité") {
                CommitTextField(title: "Numéro d’unité", value: fixture.unitNumber.map(String.init) ?? "") { text in
                    let value = text.trimmingCharacters(in: .whitespaces)
                    guard value.isEmpty || Int(value) != nil else { return false }
                    editor.editFixture(id, actionName: "Numéro d’unité") { $0.unitNumber = Int(value) }
                    return true
                }
            }
            LabeledContent("Univers") {
                CommitTextField(title: "Univers", value: fixture.patch?.universe.map(String.init) ?? "") { text in
                    patch(universe: text, address: fixture.patch?.address.map(String.init) ?? "")
                }
            }
            LabeledContent("Adresse") {
                CommitTextField(title: "Adresse", value: fixture.patch?.address.map(String.init) ?? "") { text in
                    patch(universe: fixture.patch?.universe.map(String.init) ?? "1", address: text)
                }
            }
            if let mode = fixture.modeName {
                LabeledContent("Mode", value: mode)
            }
        }
    }

    /// Sets the primary DMX address. An empty or 0 address removes the patch.
    private func patch(universe: String, address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        if a.isEmpty || a == "0" {
            editor.editFixture(id, actionName: "Dépatcher") { $0.patch = nil }
            return true
        }
        let u = universe.trimmingCharacters(in: .whitespaces)
        guard let addressValue = Int(a), let universeValue = Int(u.isEmpty ? "1" : u),
              DMXAddress(universe: universeValue, address: addressValue).isValid else { return false }
        editor.editFixture(id, actionName: "Patch") { f in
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
                Section("Nouvel élément") {
                    TextField("Nom de l'élément", text: $name)
                }
            }
            .navigationTitle("Ajouter un élément")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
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
                Section("Événement") {
                    TextField("Nom de l'événement", text: $event.name)
                    TextField("Lieu / Venue", text: $event.venue)
                    DatePicker("Date", selection: $date)
                    Stepper("Capacité : \(event.capacity)", value: $event.capacity, in: 0...100000, step: 100)
                }
                Section("Notes") {
                    TextEditor(text: $event.notes)
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle("Infos événement")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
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
