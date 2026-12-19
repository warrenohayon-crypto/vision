//
//  LooksCuesPanel.swift
//  VisionStage
//
//  The "Looks & Cues" panel (card L3-01): a programmer (select fixtures, set intensity, colour,
//  pan/tilt, zoom, strobe), stored looks, and a simple cue list with GO / BACK / Release.
//  On Mac and iPad it floats over the 3D / plan view without blocking it, so fixtures can still be
//  picked there; on Apple Vision Pro it is a sheet (fixtures are picked in the 3D space).
//  Keyboard: Space = GO (Mac and iPad) while the panel has focus (click its background) and none
//  of its text fields is being edited; ⌘↩ GO and ⇧⌘↩ Back from the Playback menu work anywhere
//  in the window. On Apple Vision Pro the sheet's GO button is the control. Logic in `CuePlaybackController` and `LookProgrammer`.
//

import SwiftUI
import VisionStageCore

extension View {
    /// Adds the Looks & Cues panel for `editor`'s document. Attach next to `.liveInput`.
    func looksAndCues(editor: StageEditor) -> some View {
        modifier(LooksCuesModifier(editor: editor))
    }
}

extension FocusedValues {
    /// Looks & Cues of the focused document window, for the menu bar.
    @Entry var looksCuesPresenter: LooksCuesPresenter?
}

/// Whether the panel is shown, and the window's playback (for the menu).
@MainActor @Observable final class LooksCuesPresenter {
    var isPresented = false
    @ObservationIgnored weak var controller: CuePlaybackController?
}

/// Menu-bar commands (Mac, and iPad with a keyboard).
struct LooksCuesCommands: Commands {
    @FocusedValue(\.looksCuesPresenter) private var presenter

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Looks & Cues…") { presenter?.isPresented = true }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button("GO") { presenter?.controller?.go() }
                .keyboardShortcut(.return, modifiers: [.command])
            Button("Back") { presenter?.controller?.back() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Release All") { presenter?.controller?.release() }
        }
    }
}

private struct LooksCuesModifier: ViewModifier {
    let editor: StageEditor
    @State private var presenter = LooksCuesPresenter()

    func body(content: Content) -> some View {
        @Bindable var presenter = presenter
        let controller = CuePlaybackController.for(editor)
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        presenter.isPresented.toggle()
                    } label: {
                        Label("Looks & Cues", systemImage: "list.bullet.rectangle.portrait")
                    }
                    .help("Program looks and play a cue list")
                }
            }
            .focusedSceneValue(\.looksCuesPresenter, presenter)
            .onAppear { presenter.controller = controller }
            .onChange(of: editor.selectedID) { _, id in
                controller.programmer.editorSelected(id, in: editor.document, adding: controller.addsToSelection)
            }
            #if os(visionOS)
            .sheet(isPresented: $presenter.isPresented) {
                NavigationStack {
                    LooksCuesPanel(controller: controller, editor: editor)
                        .navigationTitle("Looks & Cues")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { presenter.isPresented = false }
                            }
                        }
                }
                .frame(minWidth: 620, idealWidth: 700, minHeight: 640, idealHeight: 820)
            }
            #else
            .overlay(alignment: .topTrailing) {
                if presenter.isPresented {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Looks & Cues").font(.headline)
                            Spacer()
                            Button {
                                presenter.isPresented = false
                            } label: {
                                Label("Close", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close the panel")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        Divider()
                        LooksCuesPanel(controller: controller, editor: editor)
                    }
                    .frame(width: 380)
                    .frame(maxHeight: 720)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                    .shadow(radius: 12)
                    .padding(12)
                    // Space = GO only inside the panel: a handler on the whole window could take
                    // spaces typed in other text fields (inspector, patch search).
                    .focusable()
                    .focusEffectDisabled()
                    .onKeyPress(.space) {
                        guard !controller.isEditingText else { return .ignored }
                        controller.go()
                        return .handled
                    }
                }
            }
            #endif
    }
}

// MARK: - The panel

struct LooksCuesPanel: View {
    @Bindable var controller: CuePlaybackController
    let editor: StageEditor
    @State private var selectedCueID: CueID?
    @State private var showFixtures = false
    @FocusState private var textFocus: Bool

    private var program: LightingProgram { editor.document.lightingProgram }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                playbackSection
                cueListSection
                Divider()
                programmerSection
                Divider()
                looksSection
            }
            .padding(14)
        }
        .onChange(of: textFocus) { _, editing in controller.isEditingText = editing }
        .onDisappear { controller.isEditingText = false }
    }

    // MARK: Playback

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    controller.back()
                } label: {
                    Label("Back", systemImage: "backward.end.fill")
                }
                .disabled(controller.currentCueID == nil)
                .help("Fade back to the previous cue")
                Button {
                    controller.go()
                } label: {
                    Label("GO", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(controller.nextCueID == nil)
                .help("Fire the next cue (Space)")
                Button {
                    controller.release()
                } label: {
                    Label("Release", systemImage: "stop.fill")
                }
                .help("Fade every fixture back to its designed state")
            }
            HStack {
                Text("Current: \(cueTitle(controller.currentCueID))")
                Spacer()
                Text("Next: \(cueTitle(controller.nextCueID))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let progress = controller.fadeProgress {
                ProgressView(value: progress)
            }
        }
    }

    private func cueTitle(_ id: CueID?) -> String {
        guard let id, let i = program.cueIndex(id) else { return "—" }
        let label = program.label(of: program.cues[i])
        return label.isEmpty ? "\(i + 1)" : "\(i + 1) · \(label)"
    }

    // MARK: Cue list

    private var cueListSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Cue List").font(.headline)
                Spacer()
                Button("Record Cue") { selectedCueID = controller.recordCue() }
                    .help("Store what is on stage as a new look and add a cue for it")
            }
            if program.cues.isEmpty {
                Text("No cues yet. Set a look with the programmer, then Record Cue.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(program.cues.enumerated()), id: \.element.id) { index, cue in
                    cueRow(cue, index: index)
                }
            }
            if let id = selectedCueID, let i = program.cueIndex(id) {
                CueEditor(controller: controller, cue: program.cues[i], looks: program.looksByName, textFocus: $textFocus,
                          canMoveUp: i > 0, canMoveDown: i + 1 < program.cues.count,
                          onDelete: { controller.deleteCues([id]); selectedCueID = nil })
            }
        }
    }

    private func cueRow(_ cue: Cue, index: Int) -> some View {
        let isCurrent = controller.currentCueID == cue.id
        let isNext = controller.nextCueID == cue.id
        return HStack(spacing: 8) {
            Image(systemName: isCurrent ? "play.fill" : (isNext ? "chevron.right" : "circle"))
                .font(.caption)
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                .frame(width: 14)
            Text(verbatim: "\(index + 1)").monospacedDigit().frame(width: 22, alignment: .trailing)
            Text(program.label(of: cue)).lineLimit(1)
            Spacer()
            Text(timingSummary(cue)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button {
                controller.playCue(cue.id)
            } label: {
                Label("Play", systemImage: "play.circle").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Jump to this cue")
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(selectedCueID == cue.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { selectedCueID = selectedCueID == cue.id ? nil : cue.id }
        .contextMenu {
            Button("Jump to Cue") { controller.playCue(cue.id) }
            Button("Delete Cue", role: .destructive) { controller.deleteCues([cue.id]) }
        }
    }

    private func timingSummary(_ cue: Cue) -> String {
        let f = cue.fadeTime.formatted(.number.precision(.fractionLength(0...1)))
        var s = String(localized: "\(f) s", comment: "A fade time in seconds, short.")
        if cue.delay > 0 {
            let d = cue.delay.formatted(.number.precision(.fractionLength(0...1)))
            s += " " + String(localized: "delay \(d) s", comment: "A cue's delay in seconds, short.")
        }
        if let follow = cue.followTime {
            let t = follow.formatted(.number.precision(.fractionLength(0...1)))
            s += " " + String(localized: "follow \(t) s", comment: "A cue's auto-follow time in seconds, short.")
        }
        return s
    }

    // MARK: Programmer

    private var fixtures: [LookProgrammer.FixtureItem] { LookProgrammer.fixtures(in: editor.document) }

    private var programmerSection: some View {
        let order = fixtures.map(\.id)
        let shown = controller.programmer.displayed(order: order, onStage: controller.playbackOutput)
        let hasSelection = !controller.programmer.selection.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Programmer").font(.headline)
                Spacer()
                Button("Clear") { controller.programmer.clear() }
                    .disabled(controller.programmer.isEmpty)
                    .help("Remove every programmer value (playback shows again)")
            }
            HStack {
                Text("\(controller.programmer.selection.count) fixtures selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Add to Selection", isOn: $controller.addsToSelection)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Clicking fixtures in the 3D view, plan or patch sheet adds or removes them")
            }
            DisclosureGroup("Fixtures", isExpanded: $showFixtures) {
                HStack {
                    Button("Select All") { controller.programmer.selection = Set(order) }
                    Button("Select None") { controller.programmer.selection = [] }
                }
                .controlSize(.small)
                ForEach(fixtures) { item in
                    Toggle(isOn: Binding(get: { controller.programmer.selection.contains(item.id) },
                                         set: { _ in controller.programmer.toggle(item.id) })) {
                        HStack {
                            Text(item.label).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 30, alignment: .leading)
                            Text(item.name).lineLimit(1)
                        }
                    }
                }
            }
            Group {
                attributeRow("Intensity", attribute: .intensity) {
                    Slider(value: Binding(get: { shown.intensity ?? 1 }, set: { controller.programmer.setIntensity($0) }), in: 0...1)
                    Text((shown.intensity ?? 1).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                attributeRow("Colour", attribute: .color) {
                    ColorPicker("Colour", selection: Binding(get: { Color(lookColor: shown.color ?? .white) },
                                                              set: { if let c = LookColor($0) { controller.programmer.setColor(c) } }),
                                supportsOpacity: false)
                        .labelsHidden()
                    Spacer()
                }
                attributeRow("Pan / Tilt", attribute: .panTilt) {
                    PanTiltPad(pan: shown.pan ?? 0, tilt: shown.tilt ?? 0) { pan, tilt in
                        controller.programmer.setPanTilt(pan: pan, tilt: tilt)
                    }
                    .frame(height: 120)
                    VStack(alignment: .trailing) {
                        Text("Pan \((shown.pan ?? 0).formatted(.number.precision(.fractionLength(0))))°")
                        Text("Tilt \((shown.tilt ?? 0).formatted(.number.precision(.fractionLength(0))))°")
                    }
                    .font(.caption).monospacedDigit()
                }
                attributeRow("Zoom", attribute: .zoom) {
                    Slider(value: Binding(get: { shown.zoom ?? 25 }, set: { controller.programmer.setZoom($0) }), in: 2...60)
                    Text(verbatim: "\((shown.zoom ?? 25).formatted(.number.precision(.fractionLength(0))))°")
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                attributeRow("Strobe", attribute: .strobe) {
                    Slider(value: Binding(get: { shown.strobe ?? 0 }, set: { controller.programmer.setStrobe($0) }), in: 0...20)
                    Text(verbatim: (shown.strobe ?? 0) > 0 ? "\((shown.strobe ?? 0).formatted(.number.precision(.fractionLength(0)))) Hz" : String(localized: "Off", comment: "Strobe switched off."))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            .disabled(!hasSelection)
        }
    }

    private func attributeRow<Content: View>(_ title: LocalizedStringKey, attribute: LookProgrammer.Attribute,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                if controller.programmer.isSet(attribute) {
                    Button {
                        controller.programmer.release(attribute)
                    } label: {
                        Label("Release", systemImage: "xmark.circle").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Stop setting this on the selected fixtures")
                }
            }
            HStack { content() }
        }
    }

    // MARK: Looks

    private var looksSection: some View {
        let looks = program.looksByName
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Looks").font(.headline)
                Spacer()
                Button("Store Look") { controller.storeLook() }
                    .help("Save what is on stage (programmer over playback) as a new look")
            }
            if looks.isEmpty {
                Text("Stored looks appear here.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(looks) { look in
                HStack {
                    Image(systemName: controller.selectedLookID == look.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(controller.selectedLookID == look.id ? Color.accentColor : .secondary)
                    Text(look.name).lineLimit(1)
                    Spacer()
                    Text("\(look.states.count) fixtures").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { controller.selectedLookID = controller.selectedLookID == look.id ? nil : look.id }
                .contextMenu {
                    Button("Recall") { controller.selectedLookID = look.id; controller.recallSelectedLook() }
                    Button("Add Cue") { controller.addCue(playing: look.id) }
                    Button("Delete Look", role: .destructive) { controller.deleteLook(look.id) }
                }
            }
            if let id = controller.selectedLookID, let look = program.looks[id] {
                LookNameField(name: look.name, textFocus: $textFocus) { controller.renameLook(id, to: $0) }
                HStack {
                    Button("Recall") { controller.recallSelectedLook() }
                        .help("Load this look into the programmer to edit it")
                    Button("Update") { controller.updateSelectedLook() }
                        .disabled(controller.programmer.isEmpty)
                        .help("Merge the programmer's values into this look")
                    Button("Add Cue") { controller.addCue(playing: id) }
                        .help("Add a cue that plays this look after the current cue")
                    Spacer()
                    Button(role: .destructive) {
                        controller.deleteLook(id)
                    } label: {
                        Label("Delete Look", systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .help("Delete this look and its cues")
                }
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Pieces

/// Edits one cue's name, look and timing.
private struct CueEditor: View {
    let controller: CuePlaybackController
    let cue: Cue
    let looks: [Look]
    var textFocus: FocusState<Bool>.Binding
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onDelete: () -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Cue Name", text: $name)
                .focused(textFocus)
                .onSubmit { commitName() }
                .onAppear { name = cue.name }
                .onChange(of: cue.id) { _, _ in name = cue.name }
            Picker("Look", selection: Binding(get: { cue.lookID }, set: { id in controller.editCue(cue.id) { $0.lookID = id } })) {
                ForEach(looks) { Text($0.name).tag($0.id) }
            }
            timeField("Fade", value: cue.fadeTime) { v in controller.editCue(cue.id) { $0.fadeTime = max(v, 0) } }
            timeField("Delay", value: cue.delay) { v in controller.editCue(cue.id) { $0.delay = max(v, 0) } }
            HStack {
                Toggle("Follow", isOn: Binding(get: { cue.followTime != nil },
                                               set: { on in controller.editCue(cue.id) { $0.followTime = on ? max(cue.duration, 0) : nil } }))
                if let follow = cue.followTime {
                    TextField("Seconds", value: Binding(get: { follow }, set: { v in controller.editCue(cue.id) { $0.followTime = max(v, 0) } }),
                              format: .number.precision(.fractionLength(0...2)))
                        .focused(textFocus)
                        .frame(width: 70)
                    Text("s after GO").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button {
                    controller.moveCues(fromOffsets: indexSet, toOffset: currentIndex - 1)
                } label: { Label("Move Up", systemImage: "arrow.up") }
                    .disabled(!canMoveUp)
                Button {
                    controller.moveCues(fromOffsets: indexSet, toOffset: currentIndex + 2)
                } label: { Label("Move Down", systemImage: "arrow.down") }
                    .disabled(!canMoveDown)
                Spacer()
                Button("Delete Cue", role: .destructive, action: onDelete)
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .onDisappear { commitName() }
    }

    private var currentIndex: Int {
        controller.indexOfCue(cue.id) ?? 0
    }
    private var indexSet: IndexSet { IndexSet(integer: currentIndex) }

    private func commitName() {
        guard name != cue.name else { return }
        controller.editCue(cue.id) { $0.name = name }
    }

    private func timeField(_ title: LocalizedStringKey, value: Double, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: Binding(get: { value }, set: set), format: .number.precision(.fractionLength(0...2)))
                .labelsHidden()
                .focused(textFocus)
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
            Text("s").foregroundStyle(.secondary)
        }
    }
}

/// The selected look's name, committed on Return or when focus leaves.
private struct LookNameField: View {
    let name: String
    var textFocus: FocusState<Bool>.Binding
    let commit: (String) -> Void
    @State private var text = ""

    var body: some View {
        TextField("Look Name", text: $text)
            .focused(textFocus)
            .onAppear { text = name }
            .onChange(of: name) { _, new in text = new }
            .onSubmit { commit(text) }
            .onDisappear { if text != name { commit(text) } }
    }
}

/// A square pad: drag sets pan (horizontal, −270…270°) and tilt (vertical, −135…135°).
private struct PanTiltPad: View {
    let pan: Double
    let tilt: Double
    let set: (Double, Double) -> Void
    static let panRange = -270.0...270.0
    static let tiltRange = -135.0...135.0

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let x = (pan - Self.panRange.lowerBound) / (Self.panRange.upperBound - Self.panRange.lowerBound) * size.width
            let y = (1 - (tilt - Self.tiltRange.lowerBound) / (Self.tiltRange.upperBound - Self.tiltRange.lowerBound)) * size.height
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                Path { p in
                    p.move(to: CGPoint(x: size.width / 2, y: 0)); p.addLine(to: CGPoint(x: size.width / 2, y: size.height))
                    p.move(to: CGPoint(x: 0, y: size.height / 2)); p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                }
                .stroke(.secondary.opacity(0.4), lineWidth: 1)
                Circle().fill(Color.accentColor).frame(width: 14, height: 14).position(x: x, y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let fx = min(max(v.location.x / max(size.width, 1), 0), 1)
                let fy = min(max(v.location.y / max(size.height, 1), 0), 1)
                let p = Self.panRange.lowerBound + fx * (Self.panRange.upperBound - Self.panRange.lowerBound)
                let t = Self.tiltRange.lowerBound + (1 - fy) * (Self.tiltRange.upperBound - Self.tiltRange.lowerBound)
                set(p.rounded(), t.rounded())
            })
            .onTapGesture(count: 2) { set(0, 0) }
            .accessibilityElement()
            .accessibilityLabel(Text("Pan and tilt"))
            .accessibilityValue(Text("Pan \(Int(pan))°, tilt \(Int(tilt))°"))
        }
    }
}

extension Color {
    init(lookColor c: LookColor) {
        self.init(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }
}

extension LookColor {
    /// The colour as sRGB components (nil if it can't be converted).
    init?(_ color: Color) {
        let cg = color.resolve(in: EnvironmentValues()).cgColor
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = cg.converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components, comps.count >= 3 else { return nil }
        self.init(red: Double(comps[0]), green: Double(comps[1]), blue: Double(comps[2]))
    }
}
