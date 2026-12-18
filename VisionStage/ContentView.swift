//
//  ContentView.swift
//  VisionStage
//
//  Created by Warren Ohayon on 05/03/2026.
//

import SwiftUI

// MARK: - Main Content View (Control Panel)

struct ContentView: View {
    @EnvironmentObject var model: StageViewModel
    @Environment(\.openImmersiveSpace) var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) var dismissImmersiveSpace
    @State private var isTogglingImmersive = false
    @State private var immersiveErrorMessage: String?

    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            DetailView()
                // The toolbar must live on a column: attached to the split
                // view itself, visionOS doesn't show it at all.
                .toolbar { toolbarContent }
        }
        .sheet(isPresented: $model.showAddSheet) {
            LibraryBrowserView()
        }
        .sheet(isPresented: $model.showEventSheet) {
            EventInfoSheet()
        }
        // Debug/demo: launch with `-autoImmersive` to open the 3D view at start.
        .task {
            if ProcessInfo.processInfo.arguments.contains("-autoImmersive"), !model.isImmersiveSpaceOpen {
                let result = await openImmersiveSpace(id: StageViewModel.immersiveSpaceID)
                model.isImmersiveSpaceOpen = (result == .opened)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                model.showEventSheet = true
            } label: {
                Label("Événement", systemImage: "calendar.badge.plus")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                model.showAddSheet = true
            } label: {
                Label("Bibliothèque", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                guard !isTogglingImmersive else { return }
                isTogglingImmersive = true
                Task {
                    defer { isTogglingImmersive = false }
                    if model.isImmersiveSpaceOpen {
                        await dismissImmersiveSpace()
                        model.isImmersiveSpaceOpen = false
                    } else {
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
            } label: {
                Label(
                    model.isImmersiveSpaceOpen ? "Fermer 3D" : "Vue 3D",
                    systemImage: model.isImmersiveSpaceOpen ? "xmark.circle" : "vision.pro"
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
            .tint(model.isImmersiveSpaceOpen ? .red : .green)
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var model: StageViewModel

    var body: some View {
        List(selection: $model.selectedID) {
            ForEach(StageElement.ElementType.allCases, id: \.self) { type in
                let filtered = model.elements.filter { $0.type == type }
                if !filtered.isEmpty {
                    Section(type.displayName) {
                        ForEach(filtered) { element in
                            ElementRow(element: element)
                                .tag(element.id)
                        }
                    }
                }
            }
        }
        .navigationTitle("Éléments (\(model.elements.count))")
        .listStyle(.sidebar)
    }
}

struct ElementRow: View {
    @EnvironmentObject var model: StageViewModel
    let element: StageElement

    var body: some View {
        HStack {
            Image(systemName: element.type.icon)
                .foregroundStyle(element.isActive ? element.color.swiftUIColor : .gray)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(element.name)
                    .font(.body)
                    .foregroundStyle(element.isActive ? .primary : .secondary)
                Text(element.product?.displayName ?? element.type.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Circle()
                .fill(element.isActive ? Color.green : Color.gray)
                .frame(width: 8, height: 8)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                model.toggleActive(element)
            } label: {
                Label(element.isActive ? "Désactiver" : "Activer",
                      systemImage: element.isActive ? "pause.circle" : "play.circle")
            }
            Divider()
            Button(role: .destructive) {
                model.removeElement(element)
            } label: {
                Label("Supprimer", systemImage: "trash")
            }
        }
    }
}

// MARK: - Detail View

struct DetailView: View {
    @EnvironmentObject var model: StageViewModel

    var body: some View {
        if let id = model.selectedID,
           let index = model.elements.firstIndex(where: { $0.id == id }) {
            ElementDetailView(element: elementBinding(index: index, id: id))
                .id(id)
        } else {
            StageOverviewView()
        }
    }

    /// A binding into `model.elements` at `index`. It re-checks the ID on every
    /// access, so a deletion or reorder never reads or writes the wrong element.
    private func elementBinding(index: Int, id: UUID) -> Binding<StageElement> {
        let fallback = model.elements[index]
        return Binding(
            get: {
                if model.elements.indices.contains(index), model.elements[index].id == id {
                    return model.elements[index]
                }
                return model.elements.first { $0.id == id } ?? fallback
            },
            set: { newValue in
                if model.elements.indices.contains(index), model.elements[index].id == id {
                    model.elements[index] = newValue
                } else if let i = model.elements.firstIndex(where: { $0.id == id }) {
                    model.elements[i] = newValue
                }
            }
        )
    }
}

struct StageOverviewView: View {
    @EnvironmentObject var model: StageViewModel

    private var activeElements: [StageElement] { model.elements.filter { $0.isActive } }

    var activeCount: Int { activeElements.count }

    /// Weight (kg) of one active element, counting its quantity. 0 when unknown.
    private func weight(of element: StageElement) -> Float {
        (element.product?.weight ?? 0) * Float(element.quantity)
    }

    /// Whether the element hangs, by the same rule as the 3D view: its
    /// Montage setting, or for Auto its height and shape.
    private func isHung(_ element: StageElement) -> Bool {
        StageEntityBuilder.spec(for: element).elevated
    }

    /// Flown load: active elements that hang (see `isHung`).
    var flownWeight: Float {
        activeElements
            .filter { isHung($0) }
            .reduce(0) { $0 + weight(of: $1) }
    }

    /// Ground load: active elements that stand on the floor, a deck or a riser.
    var groundWeight: Float {
        activeElements
            .filter { !isHung($0) }
            .reduce(0) { $0 + weight(of: $1) }
    }

    var totalPower: Int {
        activeElements.reduce(0) { $0 + ($1.product?.power ?? 0) * $1.quantity }
    }

    /// Active elements whose totals are unreliable: no product (generic element or
    /// a placeholder whose product ID resolves to nothing), or a product with an
    /// unknown weight (0). Power 0 is not counted: it also means "passive".
    var itemsWithoutData: Int {
        activeElements.filter { element in
            guard let product = element.product else { return true }
            return product.weight <= 0
        }.count
    }

    private let statColumns = [GridItem(.adaptive(minimum: 160), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Event header
                VStack(spacing: 8) {
                    Image(systemName: "music.note.house.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(.blue.gradient)
                    Text(model.eventInfo.name)
                        .font(.largeTitle.bold())
                    if !model.eventInfo.venue.isEmpty {
                        Text(model.eventInfo.venue)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Text(model.eventInfo.date.formatted(date: .long, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 20)

                // Stats
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: statColumns, spacing: 16) {
                        StatCard(title: "Éléments", value: "\(model.elements.count)", icon: "square.3.layers.3d", color: .blue)
                        StatCard(title: "Actifs", value: "\(activeCount)", icon: "checkmark.circle.fill", color: .green)
                        StatCard(title: "Inactifs", value: "\(model.elements.count - activeCount)", icon: "pause.circle.fill", color: .orange)
                        StatCard(title: "Poids accroché", value: String(format: "%.2f t", flownWeight / 1000), icon: "arrow.up.to.line", color: .red)
                        StatCard(title: "Poids au sol", value: String(format: "%.2f t", groundWeight / 1000), icon: "scalemass.fill", color: .gray)
                        StatCard(title: "Puissance", value: String(format: "%.1f kW", Double(totalPower) / 1000), icon: "bolt.fill", color: .yellow)
                        if model.eventInfo.capacity > 0 {
                            StatCard(title: "Capacité", value: "\(model.eventInfo.capacity)", icon: "person.3.fill", color: .purple)
                        }
                    }

                    if itemsWithoutData > 0 {
                        Label(
                            itemsWithoutData == 1
                                ? "1 élément sans données de poids ou de produit"
                                : "\(itemsWithoutData) éléments sans données de poids ou de produit",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }

                    Text("Totaux approximatifs, éléments actifs uniquement. Accroché = réglé sur « Suspendu », ou en Auto placé au-dessus de \(String(format: "%.1f", StageEntityBuilder.hangHeight)) m (même règle que la vue 3D). Vérifiez toujours la fiche technique du fabricant avant toute charge ou accroche.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                // Type breakdown
                VStack(alignment: .leading, spacing: 12) {
                    Text("Répartition par type")
                        .font(.headline)
                        .padding(.horizontal)
                    ForEach(StageElement.ElementType.allCases, id: \.self) { type in
                        let count = model.elements.filter { $0.type == type }.count
                        if count > 0 {
                            HStack {
                                Image(systemName: type.icon)
                                    .frame(width: 24)
                                    .foregroundStyle(.secondary)
                                Text(type.displayName)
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
                }

                if !model.eventInfo.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Notes")
                            .font(.headline)
                        Text(model.eventInfo.notes)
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

// MARK: - Element Detail View

struct ElementDetailView: View {
    @EnvironmentObject var model: StageViewModel
    @Binding var element: StageElement

    var body: some View {
        Form {
            if let product = element.product {
                Section("Produit") {
                    LabeledContent("Modèle", value: product.displayName)
                    LabeledContent("Catégorie", value: "\(product.category.displayName) · \(product.family)")
                    LabeledContent("Dimensions", value: product.dimensionText)
                    if product.weight > 0 {
                        LabeledContent("Poids", value: String(format: "%.1f kg", product.weight * Float(element.quantity)))
                    }
                    if product.power > 0 {
                        LabeledContent("Consommation", value: "\(product.power * element.quantity) W")
                    }
                    if product.shape == .lineArrayBox || product.shape == .subwoofer {
                        Stepper("Nombre de boîtes : \(element.quantity)", value: $element.quantity, in: 1...24)
                    }
                }
            }
            Section("Informations") {
                TextField("Nom", text: $element.name)
                Picker("Type", selection: $element.type) {
                    ForEach(StageElement.ElementType.allCases, id: \.self) { type in
                        Label(type.displayName, systemImage: type.icon).tag(type)
                    }
                }
                Picker("Couleur", selection: $element.color) {
                    ForEach(StageElement.ElementColor.allCases, id: \.self) { color in
                        HStack {
                            Circle().fill(color.swiftUIColor).frame(width: 12, height: 12)
                            Text(color.displayName)
                        }.tag(color)
                    }
                }
                Toggle("Actif", isOn: $element.isActive)
                Toggle("Verrouillé (sélection seule, pas de déplacement)", isOn: $element.isLocked)
                Picker("Montage", selection: $element.mounting) {
                    ForEach(StageElement.Mounting.allCases, id: \.self) { m in
                        Text(m.displayName).tag(m)
                    }
                }
            }

            Section("Position 3D") {
                LabeledContent("X (gauche/droite)") {
                    Slider(value: $element.position.x, in: -20...20, step: 0.1)
                    Text(String(format: "%.1f m", element.position.x))
                        .frame(width: 50)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Y (hauteur)") {
                    Slider(value: $element.position.y, in: 0...15, step: 0.1)
                    Text(String(format: "%.1f m", element.position.y))
                        .frame(width: 50)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Z (profondeur)") {
                    Slider(value: $element.position.z, in: -25...15, step: 0.1)
                    Text(String(format: "%.1f m", element.position.z))
                        .frame(width: 50)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Rotation") {
                    Slider(value: $element.rotation, in: -180...180, step: 5)
                    Text(String(format: "%.0f°", element.rotation))
                        .frame(width: 50)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Échelle") {
                    Slider(value: $element.scale, in: 0.1...3.0, step: 0.1)
                    Text(String(format: "%.1fx", element.scale))
                        .frame(width: 50)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Notes") {
                TextEditor(text: $element.notes)
                    .frame(minHeight: 80)
            }

            Section {
                Button(role: .destructive) {
                    model.removeElement(element)
                } label: {
                    Label("Supprimer cet élément", systemImage: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(element.name)
    }
}

// MARK: - Add Element Sheet

struct AddElementSheet: View {
    @EnvironmentObject var model: StageViewModel
    @Environment(\.dismiss) var dismiss

    @State private var name = ""
    @State private var type: StageElement.ElementType = .lighting
    @State private var color: StageElement.ElementColor = .white
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Nouvel élément") {
                    TextField("Nom de l'élément", text: $name)
                    Picker("Type", selection: $type) {
                        ForEach(StageElement.ElementType.allCases, id: \.self) { t in
                            Label(t.displayName, systemImage: t.icon).tag(t)
                        }
                    }
                    Picker("Couleur", selection: $color) {
                        ForEach(StageElement.ElementColor.allCases, id: \.self) { c in
                            HStack {
                                Circle().fill(c.swiftUIColor).frame(width: 12, height: 12)
                                Text(c.displayName)
                            }.tag(c)
                        }
                    }
                }
                Section("Notes") {
                    TextEditor(text: $notes)
                        .frame(minHeight: 60)
                }
            }
            .navigationTitle("Ajouter un élément")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        let element = StageElement(
                            name: name.isEmpty ? type.displayName : name,
                            type: type,
                            position: SIMD3<Float>(0, 0, -3),
                            rotation: 0,
                            scale: 1.0,
                            color: color,
                            isActive: true,
                            notes: notes
                        )
                        model.addElement(element)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
        .frame(minWidth: 400, minHeight: 400)
    }
}

// MARK: - Event Info Sheet

struct EventInfoSheet: View {
    @EnvironmentObject var model: StageViewModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Événement") {
                    TextField("Nom de l'événement", text: $model.eventInfo.name)
                    TextField("Lieu / Venue", text: $model.eventInfo.venue)
                    DatePicker("Date", selection: $model.eventInfo.date)
                    Stepper("Capacité : \(model.eventInfo.capacity)", value: $model.eventInfo.capacity, in: 0...100000, step: 100)
                }
                Section("Notes") {
                    TextEditor(text: $model.eventInfo.notes)
                        .frame(minHeight: 80)
                }
            }
            .navigationTitle("Infos événement")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 450)
    }
}

#Preview(windowStyle: .automatic) {
    ContentView()
        .environmentObject(StageViewModel())
}
