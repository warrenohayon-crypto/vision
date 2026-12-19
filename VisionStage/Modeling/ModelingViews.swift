//
//  ModelingViews.swift
//  VisionStage
//
//  Free-form modeling views (card D4-01): the inspector section (Extrude for a closed 2D shape;
//  height, taper, ends and operands for a solid; boolean and other commands), the "Modelling"
//  menu (Mac, and iPad with a keyboard) and the banner of a two-step pick. Platform-neutral
//  SwiftUI: on visionOS the same inspector section is in the control panel. Logic in
//  `ModelingController`.
//

import SwiftUI
import VisionStageCore
import VisionStageGeometry

extension View {
    /// Adds the modelling menu target, the pick banner and pick completion for `editor`'s window.
    /// Attach next to `.patchSheet`.
    func modeling(editor: StageEditor) -> some View {
        modifier(ModelingModifier(editor: editor))
    }
}

extension FocusedValues {
    /// The modelling controller of the focused document window, for the menu bar.
    @Entry var modeling: ModelingController?
}

private struct ModelingModifier: ViewModifier {
    let editor: StageEditor

    func body(content: Content) -> some View {
        let controller = ModelingController.for(editor)
        content
            .focusedSceneValue(\.modeling, controller)
            .onChange(of: editor.selectedID) { _, id in controller.selectionChanged(to: id) }
            .safeAreaInset(edge: .top) {
                if let prompt = controller.pickPrompt {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.tap")
                        Text(prompt).lineLimit(2)
                        Button("Cancel") { controller.cancelPick() }
                            .keyboardShortcut(.cancelAction)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .padding(6)
                } else if controller.isComputing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Computing the solid…")
                    }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .padding(6)
                }
            }
    }
}

// MARK: - Menu

/// The "Modelling" menu.
struct ModelingCommands: Commands {
    @FocusedValue(\.modeling) private var controller

    var body: some Commands {
        CommandMenu(String(localized: "Modelling", comment: "Menu title: free-form modelling commands.")) {
            let id = controller?.editor?.selectedID
            let c = controller
            Button(ModelingText.extrude) { if let id { c?.extrude(id) } }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(id.map { c?.canExtrude($0) != true } ?? true)
            Divider()
            ForEach(SolidBoolean.Operation.allCases, id: \.self) { op in
                Button(ModelingText.pickTitle(op)) { if let id { c?.beginPick(.boolean(op), with: id) } }
                    .disabled(id.map { c?.canCombine($0) != true } ?? true)
            }
            Divider()
            Button(ModelingText.replaceProfileEllipsis) { if let id { c?.beginPick(.replaceProfile, with: id) } }
                .disabled(id.flatMap { c?.extrusion(of: $0) } == nil)
            Button(ModelingText.backToProfile) { if let id { c?.backToProfile(id) } }
                .disabled(id.flatMap { c?.extrusion(of: $0) } == nil)
            Button(ModelingText.releaseOperands) { if let id { c?.releaseOperands(id) } }
                .disabled(id.flatMap { c?.solid(of: $0)?.boolean } == nil)
            Button(ModelingText.flatten) { if let id { c?.flatten(id) } }
                .disabled(id.map { c?.isSolid($0) != true } ?? true)
        }
    }
}

extension ModelingText {
    /// Menu and button titles of the boolean picks.
    static func pickTitle(_ op: SolidBoolean.Operation) -> String {
        switch op {
        case .union: String(localized: "Union With…", comment: "Modelling: start a union; then pick the other solid.")
        case .subtract: String(localized: "Subtract…", comment: "Modelling: start a subtraction from the selected solid; then pick the solid to cut away.")
        case .intersect: String(localized: "Intersect With…", comment: "Modelling: start an intersection; then pick the other solid.")
        }
    }

    static var replaceProfileEllipsis: String {
        String(localized: "Replace Profile…", comment: "Modelling: give the extrusion another 2D shape; then pick the shape.")
    }
}

// MARK: - Inspector

/// The inspector's modelling section for the selected object.
struct ModelingInspectorSection: View {
    let editor: StageEditor
    let id: NodeID

    var body: some View {
        let controller = ModelingController.for(editor)
        if controller.canExtrude(id) {
            ExtrudeSection(controller: controller, id: id, units: editor.document.units)
        } else if let solid = controller.solid(of: id) {
            SolidSections(controller: controller, id: id, solid: solid, units: editor.document.units)
        } else if controller.canCombine(id) {
            Section {
                BooleanButtons(controller: controller, id: id)
            } header: {
                Text("Modelling")
            } footer: {
                Text("A closed mesh can be combined with solids.")
            }
        }
    }
}

/// Extrude a closed 2D shape: height, taper, then the button.
private struct ExtrudeSection: View {
    let controller: ModelingController
    let id: NodeID
    let units: DocumentUnits
    @State private var height: Double?
    @State private var taperPercent = 100.0

    var body: some View {
        let h = height ?? controller.defaultHeight
        Section {
            LengthField(title: String(localized: "Height"), metres: h, units: units, range: -1000...1000) { value in
                if abs(value) > 1e-6 { height = value }
            }
            PercentField(title: String(localized: "Top Size", comment: "Extrusion taper: the top face's size as a percentage of the bottom."), percent: taperPercent) { taperPercent = $0 }
            Button {
                controller.extrude(id, height: h, topScale: taperPercent / 100)
            } label: {
                Label(ModelingText.extrude, systemImage: "cube")
            }
        } header: {
            Text("Modelling")
        } footer: {
            Text("Turns this closed shape into a solid of this height. Shapes inside the outline become holes. Top Size below 100 % tapers the sides.")
        }
    }
}

/// A solid's sections: its recipe, its volume and the commands.
private struct SolidSections: View {
    let controller: ModelingController
    let id: NodeID
    let solid: SolidDefinition
    let units: DocumentUnits

    var body: some View {
        switch solid {
        case .extrusion(let e):
            Section {
                ExtrusionFields(controller: controller, id: id, path: [], extrusion: e, units: units)
                VolumeRow(controller: controller, id: id)
            } header: {
                Text("Extrusion")
            }
        case .boolean(let b):
            Section {
                Picker(String(localized: "Operation", comment: "Boolean solid: union, subtract or intersect."), selection: Binding(
                    get: { b.operation }, set: { controller.setOperation(id, $0) })) {
                    ForEach(SolidBoolean.Operation.allCases, id: \.self) { Text(ModelingText.title($0)).tag($0) }
                }
                VolumeRow(controller: controller, id: id)
            } header: {
                Text("Boolean Solid")
            }
            Section {
                OperandList(controller: controller, id: id, path: [], boolean: b, units: units)
            } header: {
                Text("Operands")
            } footer: {
                Text("Edit an operand here, or release the operands to move them and combine them again.")
            }
        }
        Section {
            BooleanButtons(controller: controller, id: id)
            if solid.extrusion != nil {
                Button { controller.beginPick(.replaceProfile, with: id) } label: {
                    Label(ModelingText.replaceProfileEllipsis, systemImage: "square.on.circle")
                }
                Button { controller.backToProfile(id) } label: {
                    Label(ModelingText.backToProfile, systemImage: "square.dashed")
                }
            } else {
                Button { controller.releaseOperands(id) } label: {
                    Label(ModelingText.releaseOperands, systemImage: "square.split.2x1")
                }
            }
            Button { controller.flatten(id) } label: {
                Label(ModelingText.flatten, systemImage: "cube.fill")
            }
        } header: {
            Text("Modelling")
        } footer: {
            Text("Flatten keeps the shape as a plain mesh and forgets how it was made.")
        }
    }
}

/// The operands of a boolean, each editable when it is an extrusion (nested booleans list theirs).
private struct OperandList: View {
    let controller: ModelingController
    let id: NodeID
    let path: [Int]
    let boolean: SolidBoolean
    let units: DocumentUnits

    var body: some View {
        ForEach(Array(boolean.operands.enumerated()), id: \.offset) { index, operand in
            DisclosureGroup {
                content(operand, path: path + [index])
            } label: {
                Label(operand.name, systemImage: icon(operand.source))
            }
        }
    }

    private func content(_ operand: SolidOperand, path: [Int]) -> AnyView {
        switch operand.source {
        case .solid(.extrusion(let e)):
            return AnyView(ExtrusionFields(controller: controller, id: id, path: path, extrusion: e, units: units))
        case .solid(.boolean(let nested)):
            return AnyView(Group {
                LabeledContent(String(localized: "Operation", comment: "Boolean solid: union, subtract or intersect."), value: ModelingText.title(nested.operation))
                OperandList(controller: controller, id: id, path: path, boolean: nested, units: units)
            })
        case .mesh:
            return AnyView(Text("Closed mesh").foregroundStyle(.secondary))
        }
    }

    private func icon(_ source: SolidOperand.Source) -> String {
        switch source {
        case .solid(.extrusion): "cube"
        case .solid(.boolean): "square.on.square"
        case .mesh: "triangle"
        }
    }
}

/// Height (typed or dragged), taper and ends of an extrusion. Ends can only open on a solid of
/// its own: a boolean needs closed operands.
private struct ExtrusionFields: View {
    let controller: ModelingController
    let id: NodeID
    let path: [Int]
    let extrusion: Extrusion
    let units: DocumentUnits

    var body: some View {
        HStack {
            LengthField(title: String(localized: "Height"), metres: extrusion.height, units: units, range: -1000...1000) { value in
                guard abs(value) > 1e-6 else { return }
                controller.editExtrusion(id, path: path) { $0.height = value }
            }
            if path.isEmpty { HeightDragHandle(controller: controller, id: id, height: extrusion.height) }
        }
        PercentField(title: String(localized: "Top Size", comment: "Extrusion taper: the top face's size as a percentage of the bottom."),
                     percent: extrusion.topScale * 100) { percent in
            controller.editExtrusion(id, path: path) { $0.topScale = percent / 100 }
        }
        if path.isEmpty {
            Toggle(String(localized: "Bottom Face", comment: "Extrusion: close the bottom end."), isOn: Binding(
                get: { extrusion.capStart }, set: { v in controller.editExtrusion(id) { $0.capStart = v } }))
            Toggle(String(localized: "Top Face", comment: "Extrusion: close the top end."), isOn: Binding(
                get: { extrusion.capEnd }, set: { v in controller.editExtrusion(id) { $0.capEnd = v } }))
        }
        LabeledContent(String(localized: "Profile", comment: "Extrusion: its 2D shape."), value: ModelingText.profileSummary(extrusion))
    }
}

/// Drag up or down to change the height; the 3D view follows live and the whole drag is one
/// undo step.
private struct HeightDragHandle: View {
    let controller: ModelingController
    let id: NodeID
    let height: Double
    @State private var drag: (key: UUID, start: Double)?

    var body: some View {
        Image(systemName: "arrow.up.and.down.circle")
            .imageScale(.large)
            .foregroundStyle(drag == nil ? Color.secondary : Color.accentColor)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let d = drag ?? (UUID(), height)
                    drag = d
                    // 1 cm per point, finer for small heights.
                    let step = min(0.01, max(0.001, abs(d.start) * 0.005))
                    var h = d.start - value.translation.height * step
                    if abs(h) < 0.001 { h = d.start < 0 ? -0.001 : 0.001 }
                    h = (h * 1000).rounded() / 1000
                    controller.editExtrusion(id, interaction: d.key) { $0.height = h }
                }
                .onEnded { _ in
                    if let d = drag { controller.endInteraction(d.key) }
                    drag = nil
                })
            .help(String(localized: "Drag up or down to change the height", comment: "Extrusion height drag handle."))
            .accessibilityLabel(String(localized: "Height Drag Handle", comment: "Accessibility: extrusion height drag handle."))
    }
}

private struct BooleanButtons: View {
    let controller: ModelingController
    let id: NodeID

    var body: some View {
        ForEach(SolidBoolean.Operation.allCases, id: \.self) { op in
            Button { controller.beginPick(.boolean(op), with: id) } label: {
                Label(ModelingText.pickTitle(op), systemImage: ModelingText.icon(op))
            }
            .disabled(controller.isComputing)
        }
    }
}

private struct VolumeRow: View {
    let controller: ModelingController
    let id: NodeID

    var body: some View {
        if let v = controller.volume(of: id) {
            LabeledContent(String(localized: "Volume", comment: "A solid's enclosed volume."),
                           value: Measurement(value: v, unit: UnitVolume.cubicMeters).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...3)))))
        }
    }
}

/// A percentage typed with or without "%".
private struct PercentField: View {
    let title: String
    let percent: Double
    let set: (Double) -> Void

    var body: some View {
        LabeledContent(title) {
            CommitTextField(title: title, value: NodeInspectorView.format(percent, " %")) { text in
                guard let v = NodeInspectorView.number(text, suffixes: ["%"]), v > 0, v <= 1000 else { return false }
                set(v)
                return true
            }
        }
    }
}

extension ModelingText {
    static func icon(_ op: SolidBoolean.Operation) -> String {
        switch op {
        case .union: "square.on.square.squareshape.controlhandles"
        case .subtract: "square.on.square.dashed"
        case .intersect: "square.on.square.intersection.dashed"
        }
    }

    /// "1 shape, 2 holes" style summary of a profile.
    static func profileSummary(_ e: Extrusion) -> String {
        guard let regions = try? ProfileRegions.regions(of: e.profile, tolerance: e.tolerance ?? Extrusion.defaultTolerance) else {
            return String(localized: "Invalid", comment: "Extrusion profile that can't be read.")
        }
        let holes = regions.reduce(0) { $0 + $1.holes.count }
        let vertices = regions.reduce(0) { $0 + $1.vertexCount }
        return String(localized: "\(regions.count) shapes, \(holes) holes, \(vertices) points", comment: "Extrusion profile summary: pieces, holes and points.")
    }
}
