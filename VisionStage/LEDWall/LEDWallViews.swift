//
//  LEDWallViews.swift
//  VisionStage
//
//  The parametric LED wall's views (card D1-02): the Library's "LED Wall…" sheet and the
//  inspector sections that edit every parameter, pick the content the wall shows and list what it
//  is made of. Edits go through `LEDWallEditing.swift`; lengths are typed and shown in the
//  document's units.
//

import SwiftUI
import UniformTypeIdentifiers
import VisionStageCore

// MARK: - New wall sheet

/// Cabinet, grid, curve and mounting of a new wall, with its resolution, size, weight and power.
struct LEDWallSheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss
    @State private var wall = LEDWallParameters()

    var body: some View {
        let units = editor.document.units
        NavigationStack {
            Form {
                Section(String(localized: "ledwall.cabinet", defaultValue: "Cabinet", comment: "LED wall cabinet (panel) model picker.")) {
                    LEDCabinetFields(wall: $wall)
                }
                Section(String(localized: "ledwall.layout", defaultValue: "Layout", comment: "LED wall section: columns, rows, curve and mounting.")) {
                    LEDLayoutFields(wall: $wall, units: units)
                }
                LEDWallSummarySection(summary: wall.summary, units: units)
            }
            .formStyle(.grouped)
            .navigationTitle("LED Wall")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        editor.addLEDWall(wall)
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 560)
    }
}

/// The cabinet picker (generic sizes, then catalog panels) and, for a generic cabinet, its pitch,
/// weight and power. Shared by the sheet and the inspector.
struct LEDCabinetFields: View {
    @Binding var wall: LEDWallParameters

    var body: some View {
        Picker(String(localized: "ledwall.cabinet", defaultValue: "Cabinet", comment: "LED wall cabinet (panel) model picker."), selection: Binding(get: { wall.cabinet.id }, set: { id in
            if let cabinet = LEDCabinets.cabinet(id: id) { wall.cabinet = cabinet }
        })) {
            ForEach(LEDCabinets.generics) { Text(verbatim: LEDWallText.name($0)).tag($0.id) }
            ForEach(LEDCabinets.catalogPanels()) { Text(verbatim: $0.displayName).tag($0.id) }
        }
        if wall.cabinet.isCatalogProduct {
            LabeledContent("Pixel Pitch", value: LEDWallText.pitch(wall.cabinet.pitch))
            LabeledContent("Weight", value: LEDWallText.kilograms(wall.cabinet.weight))
            LabeledContent("Max Power", value: LEDWallText.watts(wall.cabinet.maxPower))
        } else {
            NumberField(title: String(localized: "Pixel Pitch (mm)"), value: wall.cabinet.pitch, range: LEDWallParameters.pitchRange) { wall.cabinet.pitch = $0 }
            NumberField(title: String(localized: "Weight (kg)"), value: wall.cabinet.weight, range: 0...200) { wall.cabinet.weight = $0 }
            NumberField(title: String(localized: "Max Power (W)"), value: wall.cabinet.maxPower, range: 0...5000) { w in
                wall = wall.withMaxPower(w)   // one write: the inspector's binding reads a stale value
            }
            NumberField(title: String(localized: "Typical Power (W)"), value: wall.cabinet.typicalPower, range: 0...5000) { wall.cabinet.typicalPower = $0 }
        }
    }
}

/// Columns, rows, curve, mounting and bottom height. Shared by the sheet and the inspector.
struct LEDLayoutFields: View {
    @Binding var wall: LEDWallParameters
    let units: DocumentUnits

    var body: some View {
        Stepper(value: $wall.columns, in: LEDWallParameters.gridRange) {
            LabeledContent("Columns", value: wall.columns.formatted())
        }
        Stepper(value: $wall.rows, in: LEDWallParameters.gridRange) {
            LabeledContent("Rows", value: wall.rows.formatted())
        }
        LabeledContent("Curve Between Columns") {
            CommitTextField(title: String(localized: "Curve Between Columns"), value: LEDWallText.formatAngle(wall.curveAngle)) { text in
                guard let degrees = LEDWallText.parseAngle(text), LEDWallParameters.curveRange.contains(degrees) else { return false }
                wall.curveAngle = degrees
                return true
            }
        }
        Picker("Mounting", selection: $wall.mounting) {
            ForEach(LEDWallParameters.Mounting.allCases) { Text(verbatim: LEDWallText.name($0)).tag($0) }
        }
        LengthField(title: String(localized: "Bottom Height"), metres: wall.bottomHeight, units: units, range: LEDWallParameters.bottomRange) { wall.bottomHeight = $0 }
    }
}

/// A plain number typed with a dot or comma decimal mark; invalid or out-of-range text turns red.
struct NumberField: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let set: (Double) -> Void

    var body: some View {
        LabeledContent(title) {
            CommitTextField(title: title, value: value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))) { text in
                let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                guard let v = Double(t), v.isFinite, range.contains(v) else { return false }
                set(v)
                return true
            }
        }
    }
}

/// Resolution, size, aspect, weight and power of a wall.
struct LEDWallSummarySection: View {
    let summary: LEDWallSummary
    let units: DocumentUnits

    var body: some View {
        Section {
            LabeledContent("Cabinets", value: summary.cabinetCount.formatted())
            LabeledContent("Resolution", value: LEDWallText.resolution(summary))
            LabeledContent("Aspect Ratio", value: LEDWallText.aspect(summary))
            LabeledContent("Face Size", value: "\(units.format(summary.faceWidth)) × \(units.format(summary.faceHeight))")
            LabeledContent(String(localized: "ledwall.curve", defaultValue: "Curve", comment: "LED wall summary: flat, concave or convex."), value: LEDWallText.curve(summary, units: units))
            LabeledContent("Top Height", value: units.format(summary.topHeight))
            ForEach(summary.rigging, id: \.self) { Text(verbatim: LEDWallText.riggingLine($0)) }
            if let weight = summary.totalWeight {
                LabeledContent("Total Weight", value: LEDWallText.kilograms(weight))
            }
            LabeledContent("Max Power", value: LEDWallText.watts(summary.maxPower))
            LabeledContent("Typical Power", value: LEDWallText.watts(summary.typicalPower))
        } header: {
            Text("Wall Summary")
        } footer: {
            Text("Rigging weights and typical power are planning estimates: check the manufacturer’s data.")
        }
    }
}

// MARK: - Inspector

/// The inspector's LED wall sections. An older LED screen gets one button that turns it into a wall.
struct LEDWallInspectorSection: View {
    let editor: StageEditor
    let id: NodeID

    var body: some View {
        if let wall = editor.ledWall(of: id) {
            LEDWallParameterSections(editor: editor, id: id, wall: wall, units: editor.document.units)
        } else if editor.canConvertToLEDWall(id) {
            Section {
                Button {
                    editor.convertToLEDWall(id)
                } label: {
                    Label("Make LED Wall", systemImage: "rectangle.split.3x3")
                }
            } header: {
                Text("LED Wall")
            } footer: {
                Text("Builds this screen from cabinets of about the same size, with a grid, curve and mounting you can edit.")
            }
        }
    }
}

private struct LEDWallParameterSections: View {
    let editor: StageEditor
    let id: NodeID
    let wall: LEDWallParameters
    let units: DocumentUnits
    @State private var isPickingContent = false
    @State private var contentError: String?
    @State private var isReadingContent = false

    /// A binding that writes each change as one undo step.
    private var binding: Binding<LEDWallParameters> {
        Binding(get: { wall }, set: { editor.setLEDWall(id, $0) })
    }

    var body: some View {
        Section("LED Wall") {
            LEDCabinetFields(wall: binding)
        }
        Section(String(localized: "ledwall.layout", defaultValue: "Layout", comment: "LED wall section: columns, rows, curve and mounting.")) {
            LEDLayoutFields(wall: binding, units: units)
        }
        Section {
            if let content = wall.content {
                LabeledContent("File", value: LEDWallText.contentName(content))
                if editor.resourceLibrary[content] == nil {
                    Text("The file is missing from this document.").foregroundStyle(.red)
                }
                Button(role: .destructive) {
                    editor.clearLEDWallContent(id)
                } label: {
                    Label("Remove Content", systemImage: "xmark.circle")
                }
            }
            Button {
                isPickingContent = true
            } label: {
                Label(wall.content == nil ? "Choose Image or Video…" : "Replace…", systemImage: "photo.on.rectangle")
            }
            .disabled(isReadingContent)
            .fileImporter(isPresented: $isPickingContent, allowedContentTypes: [.image, .movie]) { result in
                switch result {
                case .success(let url):
                    contentError = nil
                    isReadingContent = true
                    Task {
                        defer { isReadingContent = false }
                        do {
                            // Off the main actor, size-checked first (a show video can be gigabytes).
                            let data = try await StageEditor.readLEDWallContent(at: url)
                            editor.setLEDWallContent(id, data: data, fileName: url.lastPathComponent)
                        } catch let error as StageEditor.LEDWallContentError {
                            contentError = error.localizedDescription
                        } catch {
                            contentError = String(localized: "Could not read the file: \(error.localizedDescription)",
                                                  comment: "LED wall content could not be loaded.")
                        }
                    }
                case .failure(let error):
                    contentError = String(localized: "Could not read the file: \(error.localizedDescription)",
                                          comment: "LED wall content could not be loaded.")
                }
            }
            if let contentError {
                Text(verbatim: contentError).foregroundStyle(.red)
            }
        } header: {
            Text(String(localized: "ledwall.content", defaultValue: "Content", comment: "LED wall section: the image or video shown on the wall."))
        } footer: {
            Text("Shown on the wall’s face in 3D and saved inside the document. Videos loop without sound.")
        }
        LEDWallSummarySection(summary: wall.summary, units: units)
    }
}
