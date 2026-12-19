//
//  PresentationSetupSheet.swift
//  VisionStage
//
//  Views & Options (card P3-02): saving viewpoints from the current view, renaming, reordering
//  and deleting them, choosing their scale and options; and building option layouts (what each
//  shows or hides). Every change is one undo step in the document.
//

import SwiftUI
import VisionStageCore

struct PresentationSetupSheet: View {
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                PresentationViewsSection(editor: editor)
                PresentationOptionsSection(editor: editor)
            }
            .navigationTitle(Text("Views & Options"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        dismiss()
                        PresentationSession.for(editor).start()
                    } label: {
                        Label("Start Presentation", systemImage: "play.fill")
                    }
                    #if os(visionOS)
                    // On Vision Pro the presentation runs in the space: start it from the window's Present button.
                    .hidden()
                    #endif
                }
            }
        }
        .presentationSetupFrame()
    }
}

// MARK: - Views

private struct PresentationViewsSection: View {
    let editor: StageEditor

    var body: some View {
        let setup = editor.presentationSetup
        Section {
            ForEach(setup.viewpoints) { viewpoint in
                ViewpointRow(editor: editor, viewpoint: viewpoint, options: setup.options)
            }
            .onMove { editor.moveViewpoints(fromOffsets: $0, toOffset: $1) }
            .onDelete { offsets in
                for i in offsets.sorted(by: >) where setup.viewpoints.indices.contains(i) {
                    editor.deleteViewpoint(setup.viewpoints[i].id)
                }
            }
            Button {
                addCurrentView()
            } label: {
                Label("Add Current View", systemImage: "plus.viewfinder")
            }
        } header: {
            Text("Views")
        } footer: {
            Text("A view saves where the audience looks from, its scale and the layers and classes shown. On Vision Pro at full size it is where the viewer stands (FOH, a VIP seat); on the table it turns and zooms the model.")
        }
    }

    private func addCurrentView() {
        let captured = PresentationSession.for(editor).captureCurrentView?()
            ?? (editor.defaultViewpointPose(), PresentationScale.fullSize)
        editor.addViewpoint(pose: captured.pose, scale: captured.scale)
    }
}

private struct ViewpointRow: View {
    let editor: StageEditor
    let viewpoint: PresentationViewpoint
    let options: [PresentationOption]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                NameField(name: viewpoint.name) { editor.renameViewpoint(viewpoint.id, to: $0) }
                    .font(.headline)
                Picker(selection: Binding(get: { viewpoint.scale }, set: { editor.setViewpointScale(viewpoint.id, $0) })) {
                    ForEach(PresentationScale.allCases, id: \.self) { scale in
                        Text(verbatim: DisplayScale(scale).shortTitle)
                            .accessibilityLabel(DisplayScale(scale).title)
                            .tag(scale)
                    }
                } label: {
                    Text("Scale")
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            HStack(spacing: 12) {
                Button {
                    let captured = PresentationSession.for(editor).captureCurrentView?()
                    if let captured {
                        editor.updateViewpoint(viewpoint.id, pose: captured.pose, scale: viewpoint.scale)
                    }
                } label: {
                    Label("Update to Current View", systemImage: "arrow.triangle.2.circlepath.camera")
                }
                .disabled(PresentationSession.for(editor).captureCurrentView == nil)
                if !options.isEmpty {
                    ViewpointOptionsMenu(editor: editor, viewpoint: viewpoint, options: options)
                }
                Spacer()
                Button(role: .destructive) {
                    editor.deleteViewpoint(viewpoint.id)
                } label: {
                    Label("Delete View", systemImage: "trash")
                        .labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(.vertical, 4)
    }
}

/// A name that is committed when editing ends (Return or leaving the field); blank goes back.
private struct NameField: View {
    let name: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(text: $text) { Text("Name") }
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in if !focused { apply() } }
            .onChange(of: name, initial: true) { _, newValue in if !isFocused { text = newValue } }
    }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == name { text = name } else { commit(trimmed) }
    }
}

/// The options a view switches on: none (keep the current ones) or a choice per group.
private struct ViewpointOptionsMenu: View {
    let editor: StageEditor
    let viewpoint: PresentationViewpoint
    let options: [PresentationOption]

    var body: some View {
        let chosen = viewpoint.optionIDs ?? []
        Menu {
            Button {
                editor.setViewpointOptions(viewpoint.id, nil)
            } label: {
                if viewpoint.optionIDs == nil { Label("Keep Current Options", systemImage: "checkmark") } else { Text("Keep Current Options") }
            }
            Divider()
            ForEach(options) { option in
                Button {
                    let next = chosen.contains(option.id) ? chosen.filter { $0 != option.id } : chosen + [option.id]
                    editor.setViewpointOptions(viewpoint.id, next.isEmpty ? nil : next)
                } label: {
                    if chosen.contains(option.id) { Label(option.name, systemImage: "checkmark") } else { Text(option.name) }
                }
            }
        } label: {
            Label(chosen.isEmpty ? String(localized: "Options: Keep Current")
                                 : String(localized: "Options: \(chosen.compactMap { id in options.first { $0.id == id }?.name }.formatted(.list(type: .and)))"),
                  systemImage: "square.stack.3d.up")
        }
        .fixedSize()
    }
}

// MARK: - Options

private struct PresentationOptionsSection: View {
    let editor: StageEditor

    var body: some View {
        let options = editor.presentationSetup.options
        Section {
            ForEach(options) { option in
                NavigationLink {
                    OptionDetailView(editor: editor, optionID: option.id)
                } label: {
                    VStack(alignment: .leading) {
                        Text(option.name).font(.headline)
                        Text(Self.summary(option))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onMove { editor.moveOptions(fromOffsets: $0, toOffset: $1) }
            .onDelete { offsets in
                for i in offsets.sorted(by: >) where options.indices.contains(i) { editor.deleteOption(options[i].id) }
            }
            Button {
                editor.addOption()
            } label: {
                Label("Add Option", systemImage: "plus.square.on.square")
            }
        } header: {
            Text("Options")
        } footer: {
            Text("An option shows or hides objects, layers and classes, such as an LED wall instead of projection. Options in the same group are alternatives: switching one on switches the others off.")
        }
    }

    static func summary(_ option: PresentationOption) -> String {
        let n = option.overrides.nodes.count + option.overrides.layers.count + option.overrides.classes.count
        let changes = String(localized: "\(n) changes", comment: "How many visibility changes a presentation option makes.")
        return option.group.isEmpty ? changes : String(localized: "\(option.group) · \(changes)", comment: "An option's group, then how many changes it makes.")
    }
}

/// Unchanged, shown or hidden.
private enum OverrideChoice: Hashable {
    case unchanged, show, hide

    init(_ value: Bool?) { self = value.map { $0 ? .show : .hide } ?? .unchanged }
    var value: Bool? { self == .unchanged ? nil : self == .show }
}

private struct OverridePicker: View {
    let title: String
    let value: Bool?
    let set: (Bool?) -> Void

    var body: some View {
        Picker(selection: Binding(get: { OverrideChoice(value) }, set: { set($0.value) })) {
            Text("Unchanged", comment: "Option override: leave the visibility as designed.").tag(OverrideChoice.unchanged)
            Text("Show").tag(OverrideChoice.show)
            Text("Hide").tag(OverrideChoice.hide)
        } label: {
            Text(verbatim: title)
        }
    }
}

private struct OptionDetailView: View {
    let editor: StageEditor
    let optionID: PresentationOptionID

    var body: some View {
        let doc = editor.document
        if let option = doc.presentationSetup.option(optionID) {
            Form {
                Section {
                    LabeledContent {
                        CommitTextField(title: String(localized: "Name"), value: option.name) { text in
                            editor.renameOption(optionID, to: text)
                            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                    } label: {
                        Text("Name")
                    }
                    LabeledContent {
                        CommitTextField(title: String(localized: "Group"), value: option.group) { text in
                            editor.setOptionGroup(optionID, to: text)
                            return true
                        }
                    } label: {
                        Text("Group")
                    }
                } footer: {
                    Text("Options with the same group are alternatives (for example “Video”: LED wall or projection).")
                }

                Section {
                    Button {
                        editor.captureOptionVisibility(optionID)
                    } label: {
                        Label("Use Current Layer and Class Visibility", systemImage: "eye")
                    }
                    ForEach(doc.layers) { layer in
                        OverridePicker(title: layer.name, value: option.overrides.layers[layer.id]) {
                            editor.setOptionLayer(optionID, layer.id, $0)
                        }
                    }
                } header: {
                    Text("Layers")
                }

                Section("Classes") {
                    ForEach(SidebarView.sortedClasses(doc)) { cls in
                        OverridePicker(title: SidebarView.className(cls), value: option.overrides.classes[cls.id]) {
                            editor.setOptionClass(optionID, cls.id, $0)
                        }
                    }
                }

                Section {
                    ForEach(option.overrides.nodes.keys.sorted(), id: \.self) { id in
                        OverridePicker(title: Self.nodeName(id, in: doc), value: option.overrides.nodes[id]) {
                            editor.setOptionNode(optionID, id, $0)
                        }
                    }
                    if let selected = editor.selectedID, doc.isInScene(selected), option.overrides.nodes[selected] == nil {
                        HStack {
                            Button {
                                editor.setOptionNode(optionID, selected, true)
                            } label: {
                                Label("Show Selected Object", systemImage: "eye")
                            }
                            Button {
                                editor.setOptionNode(optionID, selected, false)
                            } label: {
                                Label("Hide Selected Object", systemImage: "eye.slash")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Objects")
                } footer: {
                    Text("Select an object in the scene list or the 3D view to add it here.")
                }
            }
            .navigationTitle(Text(option.name))
        } else {
            Text("This option was deleted.")
                .foregroundStyle(.secondary)
        }
    }

    static func nodeName(_ id: NodeID, in doc: StageDocument) -> String {
        guard let node = doc.node(id) else { return String(localized: "Deleted object", comment: "An option refers to an object that no longer exists.") }
        return node.name.isEmpty ? node.kind.tag.displayName : node.name
    }
}

extension View {
    fileprivate func presentationSetupFrame() -> some View {
        #if os(macOS)
        frame(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 680)
        #else
        self
        #endif
    }
}
