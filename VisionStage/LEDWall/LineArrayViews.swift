//
//  LineArrayViews.swift
//  VisionStage
//
//  The parametric line array's views (card D1-02): the Library's "Line Array…" sheet and the
//  inspector sections that edit the box, frame, splays, trim and site angle, the coverage preview
//  and what the hang weighs. Edits go through `LineArrayEditing.swift`.
//

import SwiftUI
import VisionStageCore

// MARK: - New array sheet

/// Box, count, frame, trim and site angle of a new array, with its length and weight.
struct LineArraySheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss
    @State private var array: LineArrayParameters = {
        let box = LineArrayCatalog.defaultBox()
        return LineArrayParameters(box: box, frame: LineArrayCatalog.defaultFrame(for: box))
    }()

    var body: some View {
        let units = editor.document.units
        NavigationStack {
            Form {
                Section(String(localized: "linearray.hang", defaultValue: "Hang", comment: "Line array sheet section: box, count, frame and height.")) {
                    LineArrayHangFields(array: $array, units: units)
                }
                LineArraySummarySection(summary: array.summary, units: units)
            }
            .formStyle(.grouped)
            .navigationTitle("Line Array")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        editor.addLineArray(array)
                        dismiss()
                    }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 520)
    }
}

/// Box, count, frame, trim height and site angle. Shared by the sheet and the inspector.
struct LineArrayHangFields: View {
    @Binding var array: LineArrayParameters
    let units: DocumentUnits

    var body: some View {
        Picker(String(localized: "linearray.box", defaultValue: "Box", comment: "Line array box model picker."), selection: Binding(get: { array.box.id }, set: { id in
            guard let box = LineArrayCatalog.box(id: id) else { return }
            array = array.withBox(box)   // one write: the inspector's binding reads a stale value
        })) {
            if LineArrayCatalog.box(id: array.box.id) == nil { Text(verbatim: LineArrayText.name(array.box)).tag(array.box.id) }
            ForEach(LineArrayCatalog.boxes()) { Text(verbatim: $0.displayName).tag($0.id) }
        }
        Stepper(value: Binding(get: { array.count }, set: { n in
            var a = array
            a.count = n
            array = a.clamped   // pads or trims the splays; one write
        }), in: LineArrayParameters.countRange) {
            LabeledContent("Boxes", value: array.count.formatted())
        }
        Picker(String(localized: "linearray.frame", defaultValue: "Frame", comment: "Line array rigging frame (bumper) picker."), selection: Binding(get: { array.frame?.id }, set: { id in
            array.frame = id.flatMap { LineArrayCatalog.frame(id: $0) ?? (array.frame?.id == $0 ? array.frame : nil) }
        })) {
            Text(verbatim: LineArrayText.name(nil)).tag(String?.none)
            if let frame = array.frame, LineArrayCatalog.frame(id: frame.id) == nil {
                Text(verbatim: LineArrayText.name(frame)).tag(Optional(frame.id))
            }
            ForEach(LineArrayCatalog.frames()) { Text(verbatim: $0.displayName).tag(Optional($0.id)) }
        }
        LengthField(title: String(localized: "Trim Height"), metres: array.trimHeight, units: units, range: LineArrayParameters.trimRange) { array.trimHeight = $0 }
        LabeledContent("Site Angle") {
            CommitTextField(title: String(localized: "Site Angle"), value: LineArrayText.formatAngle(array.siteAngle)) { text in
                guard let degrees = LineArrayText.parseAngle(text), LineArrayParameters.siteRange.contains(degrees) else { return false }
                array.siteAngle = degrees
                return true
            }
        }
    }
}

/// Length, bottom height, weight and aiming of an array.
struct LineArraySummarySection: View {
    let summary: LineArraySummary
    let units: DocumentUnits

    var body: some View {
        Section {
            LabeledContent("Array Length", value: units.format(summary.totalLength))
            LabeledContent("Bottom Box Height", value: units.format(summary.bottomHeight))
            LabeledContent("Total Splay", value: LineArrayText.formatAngle(summary.totalSplay))
            LabeledContent("Bottom Box Angle", value: LineArrayText.formatAngle(summary.bottomTilt))
            LabeledContent(String(localized: "linearray.boxWeight", defaultValue: "Boxes", comment: "Line array summary: the weight of the boxes."), value: LineArrayText.kilograms(summary.boxWeight))
            if summary.frame != nil {
                LabeledContent(String(localized: "linearray.frame", defaultValue: "Frame", comment: "Line array rigging frame (bumper) picker."), value: LineArrayText.kilograms(summary.frameWeight))
            }
            if let weight = summary.totalWeight {
                LabeledContent("Total Weight", value: LineArrayText.kilograms(weight))
            }
            LabeledContent("Aim Distance", value: units.format(summary.aimDistance))
        } header: {
            Text("Array Summary")
        } footer: {
            Text("The aim line runs from the top of the array to where the top box points on the listening plane.")
        }
    }
}

// MARK: - Inspector

/// The inspector's line array sections. An older hang of line-array boxes gets one button that
/// turns it into an array.
struct LineArrayInspectorSection: View {
    let editor: StageEditor
    let id: NodeID

    var body: some View {
        if let array = editor.lineArray(of: id) {
            LineArrayParameterSections(editor: editor, id: id, array: array, units: editor.document.units)
        } else if editor.canConvertToLineArray(id) {
            Section {
                Button {
                    editor.convertToLineArray(id)
                } label: {
                    Label("Make Line Array", systemImage: "speaker.wave.3")
                }
            } header: {
                Text("Line Array")
            } footer: {
                Text("Builds this hang as an array of the same boxes, with a frame, splays, trim height and a coverage preview you can edit.")
            }
        }
    }
}

private struct LineArrayParameterSections: View {
    let editor: StageEditor
    let id: NodeID
    let array: LineArrayParameters
    let units: DocumentUnits

    private var binding: Binding<LineArrayParameters> {
        Binding(get: { array }, set: { editor.setLineArray(id, $0) })
    }

    var body: some View {
        Section("Line Array") {
            LineArrayHangFields(array: binding, units: units)
        }
        Section {
            ForEach(Array(array.splays.enumerated()), id: \.offset) { index, splay in
                LabeledContent {
                    CommitTextField(title: LineArrayText.boxLabel(index), value: LineArrayText.formatAngle(splay)) { text in
                        guard let degrees = LineArrayText.parseAngle(text), LineArrayParameters.splayRange.contains(degrees) else { return false }
                        editor.setLineArraySplay(id, box: index, degrees: degrees)
                        return true
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: LineArrayText.boxLabel(index))
                        Text("Aims \(LineArrayText.formatAngle(array.tilt(ofBox: index)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Splay Angles")
        } footer: {
            Text("Each box’s angle to the one above it (the top box: to the frame). Positive angles point down.")
        }
        Section {
            Toggle("Show Coverage", isOn: binding.showsCoverage)
            if array.showsCoverage {
                LengthField(title: String(localized: "Listening Height"), metres: array.listenerHeight, units: units, range: LineArrayParameters.listenerRange) { v in
                    editor.editLineArray(id) { $0.listenerHeight = v }
                }
                LengthField(title: String(localized: "Coverage Distance"), metres: array.coverageDistance, units: units, range: LineArrayParameters.distanceRange) { v in
                    editor.editLineArray(id) { $0.coverageDistance = v }
                }
                NumberField(title: String(localized: "Vertical Dispersion (°)"), value: array.box.verticalDispersion, range: LineArrayParameters.dispersionRange) { v in
                    editor.editLineArray(id) { $0.box.verticalDispersion = v }
                }
                LabeledContent(String(localized: "linearray.coverage", defaultValue: "Coverage", comment: "Line array coverage preview: where the fans land."), value: LineArrayText.coverage(array.summary, units: units))
            }
        } header: {
            Text("Coverage Preview")
        } footer: {
            Text(verbatim: LineArrayText.coverageNote)
        }
        LineArraySummarySection(summary: array.summary, units: units)
    }
}
