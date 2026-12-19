//
//  DeckViews.swift
//  VisionStage
//
//  The parametric stage deck's views (card D1-01): the Library's "Stage Deck…" sheet and the
//  inspector sections that edit every parameter. Edits go through `DeckEditing.swift`; lengths
//  are typed and shown in the document's units.
//

import SwiftUI
import VisionStageCore

// MARK: - New deck sheet

/// Size, platform, height and system of a new deck, with its piece count and weight.
struct StageDeckSheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss
    @State private var deck = DeckParameters()

    var body: some View {
        let units = editor.document.units
        let summary = deck.summary()
        NavigationStack {
            Form {
                Section("Size") {
                    LengthField(title: String(localized: "Width"), metres: deck.width, units: units, range: DeckParameters.sizeRange) { deck.width = $0 }
                    LengthField(title: String(localized: "Depth"), metres: deck.depth, units: units, range: DeckParameters.sizeRange) { deck.depth = $0 }
                    LengthField(title: String(localized: "Height"), metres: deck.height, units: units, range: DeckParameters.heightRange) { deck.height = $0 }
                }
                Section("Platforms") {
                    DeckPlatformPickers(deck: $deck)
                }
                Section {
                    LabeledContent("Platforms", value: summary.platformCount.formatted())
                    LabeledContent("Legs", value: summary.legCount.formatted())
                    LabeledContent("Weight", value: DeckText.weight(summary) ?? String(localized: "deck.weight.unknown", defaultValue: "Unknown", comment: "Deck weight when the catalog has no data."))
                } header: {
                    Text("Summary")
                } footer: {
                    Text("Skirts, handrails, rake and stairs are set in the inspector once the deck is placed.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Stage Deck")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        editor.addDeck(deck)
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 420, minHeight: 520)
    }
}

/// Platform size, orientation, system, legs and top, shared by the sheet and the inspector.
struct DeckPlatformPickers: View {
    @Binding var deck: DeckParameters

    var body: some View {
        Picker("Platform", selection: $deck.platform) {
            ForEach(DeckParameters.PlatformSize.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
        }
        Picker("Orientation", selection: $deck.orientation) {
            ForEach(DeckParameters.Orientation.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
        }
        Picker("System", selection: $deck.system) {
            Text(verbatim: DeckText.system(nil)).tag(String?.none)
            ForEach(DeckCatalog.systems(), id: \.self) { Text(verbatim: DeckText.system($0)).tag(Optional($0)) }
        }
        Picker("Legs", selection: $deck.legType) {
            ForEach(DeckParameters.LegType.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
        }
        Picker(String(localized: "deck.top", defaultValue: "Top", comment: "Deck top surface material picker."), selection: $deck.topMaterial) {
            ForEach(DeckParameters.TopMaterial.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
        }
    }
}

/// A length typed in the document's units; invalid or out-of-range text turns red.
struct LengthField: View {
    let title: String
    let metres: Double
    let units: DocumentUnits
    let range: ClosedRange<Double>
    let set: (Double) -> Void

    var body: some View {
        LabeledContent(title) {
            CommitTextField(title: title, value: units.format(metres)) { text in
                guard let value = try? units.parseLength(text), range.contains(value) else { return false }
                set(value)
                return true
            }
        }
    }
}

// MARK: - Inspector

/// The inspector's deck sections: every parameter, then what the deck is made of. An older deck
/// gets one button that turns it into a parametric deck.
struct DeckInspectorSection: View {
    let editor: StageEditor
    let id: NodeID

    var body: some View {
        if let deck = editor.deck(of: id) {
            DeckParameterSections(editor: editor, id: id, deck: deck, units: editor.document.units)
        } else if editor.canConvertToParametricDeck(id) {
            Section {
                Button {
                    editor.convertToParametricDeck(id)
                } label: {
                    Label("Make Parametric Deck", systemImage: "square.grid.3x2")
                }
            } header: {
                Text("Stage Deck")
            } footer: {
                Text("Builds this deck from standard platforms of the same size and height, with legs, skirts and handrails you can edit.")
            }
        }
    }
}

private struct DeckParameterSections: View {
    let editor: StageEditor
    let id: NodeID
    let deck: DeckParameters
    let units: DocumentUnits

    /// A binding that writes each change as one undo step.
    private var binding: Binding<DeckParameters> {
        Binding(get: { deck }, set: { editor.setDeck(id, $0) })
    }

    private func edit(_ body: (inout DeckParameters) -> Void) { editor.editDeck(id, body) }

    var body: some View {
        let summary = deck.summary()
        Section("Stage Deck") {
            LengthField(title: String(localized: "Width"), metres: deck.width, units: units, range: DeckParameters.sizeRange) { v in edit { $0.width = v } }
            LengthField(title: String(localized: "Depth"), metres: deck.depth, units: units, range: DeckParameters.sizeRange) { v in edit { $0.depth = v } }
            DeckPlatformPickers(deck: binding)
        }

        Section("Height") {
            Picker("Height", selection: binding.heightMode) {
                ForEach(DeckParameters.HeightMode.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            switch deck.heightMode {
            case .level:
                LengthField(title: String(localized: "Top Height"), metres: deck.height, units: units, range: DeckParameters.heightRange) { v in edit { $0.height = v } }
            case .rake:
                LengthField(title: String(localized: "Low Edge Height"), metres: deck.height, units: units, range: DeckParameters.heightRange) { v in edit { $0.height = v } }
                LabeledContent("Rake Angle") {
                    CommitTextField(title: String(localized: "Rake Angle"), value: DeckText.formatAngle(deck.rakeAngle)) { text in
                        guard let degrees = DeckText.parseAngle(text), DeckParameters.rakeRange.contains(degrees) else { return false }
                        edit { $0.rakeAngle = degrees }
                        return true
                    }
                }
                Picker("Rises Towards", selection: binding.rakeHighEdge) {
                    ForEach(DeckParameters.Edge.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
                }
            case .corners:
                LengthField(title: String(localized: "Front Left"), metres: deck.cornerHeights.frontLeft, units: units, range: DeckParameters.heightRange) { v in edit { $0.cornerHeights.frontLeft = v } }
                LengthField(title: String(localized: "Front Right"), metres: deck.cornerHeights.frontRight, units: units, range: DeckParameters.heightRange) { v in edit { $0.cornerHeights.frontRight = v } }
                LengthField(title: String(localized: "Back Left"), metres: deck.cornerHeights.backLeft, units: units, range: DeckParameters.heightRange) { v in edit { $0.cornerHeights.backLeft = v } }
                LengthField(title: String(localized: "Back Right"), metres: deck.cornerHeights.backRight, units: units, range: DeckParameters.heightRange) { v in edit { $0.cornerHeights.backRight = v } }
            }
        }

        Section {
            EdgeToggles(title: String(localized: "Skirt"), edges: deck.skirtEdges) { edges in edit { $0.skirtEdges = edges } }
            Picker("Skirt Colour", selection: Binding(get: { SkirtColor.matching(deck.skirtColor) },
                                                      set: { c in if let c { edit { $0.skirtColor = c.color } } })) {
                if SkirtColor.matching(deck.skirtColor) == nil { Text(String(localized: "deck.skirt.custom", defaultValue: "Custom", comment: "Skirt colour that is not one of the presets.")).tag(SkirtColor?.none) }
                ForEach(SkirtColor.allCases) { Text(verbatim: $0.name).tag(Optional($0)) }
            }
            EdgeToggles(title: String(localized: "Handrails"), edges: deck.railEdges) { edges in edit { $0.railEdges = edges } }
            if !deck.railEdges.isEmpty {
                LengthField(title: String(localized: "Handrail Height"), metres: deck.railHeight, units: units, range: DeckParameters.railHeightRange) { v in edit { $0.railHeight = v } }
            }
        } header: {
            Text("Skirts and Handrails")
        } footer: {
            Text("Left and right as seen from the audience.")
        }

        Section("Stairs") {
            ForEach(Array(deck.stairs.enumerated()), id: \.offset) { index, stair in
                Picker("Edge", selection: Binding(get: { stair.edge }, set: { e in edit { $0.stairs[index].edge = e } })) {
                    ForEach(DeckParameters.Edge.allCases) { Text(verbatim: DeckText.name($0)).tag($0) }
                }
                LengthField(title: String(localized: "Offset from Centre"), metres: stair.offset, units: units, range: -60...60) { v in edit { $0.stairs[index].offset = v } }
                LengthField(title: String(localized: "Stair Width"), metres: stair.width, units: units, range: 0.3...10) { v in edit { $0.stairs[index].width = v } }
                if index < summary.stairHeights.count {
                    LabeledContent("Stair Height", value: units.format(summary.stairHeights[index]))
                }
                Button(role: .destructive) {
                    edit { $0.stairs.remove(at: index) }
                } label: {
                    Label("Remove Stair Point", systemImage: "minus.circle")
                }
            }
            Button {
                edit { $0.stairs.append(DeckParameters.StairAttachment()) }
            } label: {
                Label("Add Stair Point", systemImage: "plus.circle")
            }
        }

        Section {
            LabeledContent("Platforms", value: summary.platformCount.formatted())
            ForEach(summary.pieces, id: \.self) { Text(verbatim: DeckText.pieceLine($0)) }
            LabeledContent("Legs", value: summary.legCount.formatted())
            ForEach(summary.legs, id: \.self) { Text(verbatim: DeckText.legLine($0)) }
            LabeledContent("Area", value: summary.area.formatted(.number.precision(.fractionLength(0...2))) + " m²")
            LabeledContent("Weight", value: DeckText.weight(summary) ?? String(localized: "deck.weight.unknown", defaultValue: "Unknown", comment: "Deck weight when the catalog has no data."))
        } header: {
            Text("Deck Summary")
        } footer: {
            Text(verbatim: DeckText.loadNote(summary))
        }
    }
}

/// Four toggles, one per edge.
private struct EdgeToggles: View {
    let title: String
    let edges: Set<DeckParameters.Edge>
    let set: (Set<DeckParameters.Edge>) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                ForEach(DeckParameters.Edge.allCases) { edge in
                    Toggle(isOn: Binding(get: { edges.contains(edge) }, set: { on in
                        var e = edges
                        if on { e.insert(edge) } else { e.remove(edge) }
                        set(e)
                    })) {
                        Text(verbatim: DeckText.name(edge))
                    }
                    .toggleStyle(.button)
                }
            }
        }
    }
}

/// Skirt colours offered in the inspector (linear colours).
enum SkirtColor: String, CaseIterable, Identifiable {
    case black, charcoal, navy, burgundy, white
    var id: String { rawValue }

    var color: StageColor {
        switch self {
        case .black: .black
        case .charcoal: StageColor(red: 0.02, green: 0.02, blue: 0.02)
        case .navy: StageColor(red: 0.004, green: 0.008, blue: 0.06)
        case .burgundy: StageColor(red: 0.12, green: 0.004, blue: 0.012)
        case .white: StageColor(red: 0.8, green: 0.8, blue: 0.8)
        }
    }

    var name: String {
        switch self {
        case .black: String(localized: "Black", comment: "Skirt colour.")
        case .charcoal: String(localized: "Charcoal", comment: "Skirt colour.")
        case .navy: String(localized: "Navy", comment: "Skirt colour.")
        case .burgundy: String(localized: "Burgundy", comment: "Skirt colour.")
        case .white: String(localized: "White", comment: "Skirt colour.")
        }
    }

    static func matching(_ c: StageColor) -> SkirtColor? {
        allCases.first { s in
            abs(s.color.red - c.red) < 1e-6 && abs(s.color.green - c.green) < 1e-6 && abs(s.color.blue - c.blue) < 1e-6
        }
    }
}
