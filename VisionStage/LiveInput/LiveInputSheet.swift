//
//  LiveInputSheet.swift
//  VisionStage
//
//  The "Live Input" panel of a document window (card L2-01): switch sACN / Art-Net input on and
//  off, pick the network interface, see the universes received (sources, packet rates) and what
//  each driven fixture is doing. Entry points: a toolbar button and the menu command
//  "Live Input…" (⇧⌘L). Platform-neutral SwiftUI (visionOS, iPad, Mac); the logic is in
//  `LiveInputController`.
//

import SwiftUI
import VisionStageCore
import VisionStageDMX

extension View {
    /// Adds the Live Input panel for `editor`'s document. Attach next to `.patchSheet`.
    func liveInput(editor: StageEditor) -> some View {
        modifier(LiveInputModifier(editor: editor))
    }
}

extension FocusedValues {
    /// The live input of the focused document window, for the menu bar.
    @Entry var liveInputPresenter: LiveInputPresenter?
}

/// Whether the panel is shown (one per window).
@MainActor @Observable final class LiveInputPresenter {
    var isPresented = false
}

/// The menu-bar command (Mac, and iPad with a keyboard).
struct LiveInputCommands: Commands {
    @FocusedValue(\.liveInputPresenter) private var presenter

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Live Input…") { presenter?.isPresented = true }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(presenter == nil)
        }
    }
}

private struct LiveInputModifier: ViewModifier {
    let editor: StageEditor
    @State private var presenter = LiveInputPresenter()

    func body(content: Content) -> some View {
        @Bindable var presenter = presenter
        let controller = LiveInputController.for(editor)
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        presenter.isPresented = true
                    } label: {
                        Label("Live Input", systemImage: controller.isRunning ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                    }
                    .help("Drive fixtures from a lighting console (sACN, Art-Net)")
                }
            }
            .focusedSceneValue(\.liveInputPresenter, presenter)
            .sheet(isPresented: $presenter.isPresented) {
                LiveInputSheet(controller: controller, editor: editor)
                    .liveInputSheetFrame()
            }
    }
}

extension View {
    fileprivate func liveInputSheetFrame() -> some View {
        #if os(macOS)
        frame(minWidth: 620, idealWidth: 760, minHeight: 520, idealHeight: 700)
        #elseif os(visionOS)
        frame(minWidth: 760, idealWidth: 860, minHeight: 620, idealHeight: 760)
        #else
        presentationSizing(.page)
        #endif
    }
}

// MARK: - The sheet

struct LiveInputSheet: View {
    @Bindable var controller: LiveInputController
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                inputSection
                networkSection
                if !controller.problems.isEmpty { problemsSection }
                universesSection
                fixturesSection
                Section {
                    Text("Art-Net™ Designed by and Copyright Artistic Licence.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Live Input")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { controller.refreshInterfaces() }
    }

    // MARK: Sections

    private var inputSection: some View {
        Section {
            Toggle("Receive Live DMX", isOn: Binding(get: { controller.isRunning },
                                                     set: { $0 ? controller.start() : controller.stop() }))
            Toggle("sACN (E1.31)", isOn: $controller.settings.sACN)
            Toggle("Join sACN Multicast Groups", isOn: $controller.settings.multicast)
                .disabled(!controller.settings.sACN)
            Toggle("Art-Net", isOn: $controller.settings.artNet)
            Picker("Art-Net Numbering", selection: $controller.settings.artNetMapping) {
                Text("Port-Address 1 = Universe 1").tag(ArtNetUniverseMapping.portAddressIsUniverse)
                Text("Port-Address 0 = Universe 1").tag(ArtNetUniverseMapping.portAddressZeroIsUniverseOne)
            }
            .disabled(!controller.settings.artNet)
        } header: {
            Text("Input")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fixtures follow the console while this is on. Nothing is written to the document. Live input follows one document at a time.")
                if LiveInputSettings.platformNeedsMulticastEntitlement {
                    Text("On iPad and Apple Vision Pro, sACN multicast and Art-Net discovery need a permission Apple grants to the app. Without it, set the console to send sACN or Art-Net unicast to this device’s address.")
                }
                if controller.isRunning, let latency = controller.meanLatency {
                    Text("Packet to screen: \(latency, format: .number.precision(.fractionLength(1))) ms on average (receive to beams updated).")
                }
            }
        }
    }

    private var networkSection: some View {
        Section("Network") {
            Picker("Interface", selection: $controller.settings.interfaceName) {
                Text("Automatic").tag(String?.none)
                ForEach(controller.interfaces) { iface in
                    Text(verbatim: "\(iface.name) – \(iface.address)").tag(String?.some(iface.name))
                }
            }
            if !controller.interfaces.isEmpty {
                LabeledContent("This Device") {
                    Text(controller.interfaces.filter { !$0.isLoopback }.map(\.address).joined(separator: ", "))
                        .textSelection(.enabled)
                }
            }
            if controller.isRunning && !controller.joinedUniverses.isEmpty {
                LabeledContent("Multicast Groups Joined") {
                    Text(controller.joinedUniverses.sorted().map(String.init).joined(separator: ", "))
                }
            }
        }
    }

    private var problemsSection: some View {
        Section("Problems") {
            ForEach(Array(controller.problems.enumerated()), id: \.offset) { _, problem in
                Label(Self.text(for: problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var universesSection: some View {
        Section("Universes Received") {
            if controller.universes.isEmpty {
                Text(controller.isRunning ? "Waiting for sACN or Art-Net…" : "Live input is off.")
                    .foregroundStyle(.secondary)
            }
            ForEach(controller.universes) { u in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Circle().fill(u.isLive ? Color.green : Color.gray).frame(width: 8, height: 8)
                        Text("Universe \(u.universe)").bold()
                        Spacer()
                        Text("\(u.packetRate, format: .number.precision(.fractionLength(0))) packets/s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    ForEach(u.sources) { source in
                        Text(verbatim: Self.describe(source))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var fixturesSection: some View {
        Section {
            let map = controller.map
            LabeledContent("Driven Fixtures") { Text(verbatim: "\(map.bindings.count)") }
            if map.unpatchedCount > 0 {
                LabeledContent("Not Patched") { Text(verbatim: "\(map.unpatchedCount)") }
            }
            ForEach(Array(map.skipped.prefix(50).enumerated()), id: \.offset) { _, skipped in
                LabeledContent(skipped.label) {
                    Text(Self.text(for: skipped.reason)).foregroundStyle(.secondary)
                }
            }
            if controller.isRunning {
                ForEach(map.bindings.prefix(200), id: \.nodeID) { binding in
                    LiveFixtureRow(binding: binding, state: controller.states[binding.nodeID])
                }
            }
        } header: {
            Text("Fixtures")
        } footer: {
            Text("Fixtures with a GDTF file follow its channels. Library fixtures without one follow a default layout once the patch sheet has their channel count: moving heads Pan, Tilt, Dimmer, Red, Green, Blue, Shutter, Zoom; others Dimmer, Red, Green, Blue, Shutter, Zoom (3 channels: Red, Green, Blue).")
        }
    }

    // MARK: Text

    static func describe(_ s: UniverseStore.SourceStatus) -> String {
        var parts = [s.name]
        if let a = s.address, a != s.name, !s.name.contains(a) { parts.append(a) }
        parts.append(s.id.proto == .sACN ? "sACN \(s.priority)" : "Art-Net")
        parts.append(String(format: "%.0f/s", s.packetRate))
        return parts.joined(separator: " · ")
    }

    static func text(for problem: DMXReceiver.Problem) -> String {
        switch problem {
        case .bind(_, _, EADDRINUSE):
            return String(localized: "Another app is using the DMX port and does not share it. Quit it, or turn this protocol off.")
        case .socket(let proto, _):
            return String(localized: "Could not open the \(proto == .sACN ? "sACN" : "Art-Net") socket.")
        case .bind(let proto, let port, _):
            return String(localized: "Could not listen on port \(Int(port)) (\(proto == .sACN ? "sACN" : "Art-Net")). Check the app’s network permission.")
        case .multicastJoin(let universe, _):
            return String(localized: "Could not join the multicast group of universe \(universe). On iPad and Vision Pro this needs Apple’s multicast permission; use unicast instead.")
        case .send:
            return String(localized: "Could not answer a console’s Art-Net poll (local network access may be off in Settings).")
        }
    }

    static func text(for reason: LiveFixtureMap.SkipReason) -> String {
        switch reason {
        case .noChannelCount:
            String(localized: "No channel count: set one in the patch sheet")
        case .gdtfMissing(let file):
            String(localized: "GDTF file missing: \(file)")
        case .modeNotFound(let mode):
            String(localized: "DMX mode not in its GDTF: \(mode)")
        case .noUsableChannels(let mode):
            String(localized: "Nothing to drive in mode \(mode)")
        }
    }
}

/// One driven fixture's live values.
private struct LiveFixtureRow: View {
    let binding: LiveFixtureMap.Binding
    let state: FixtureLiveState?

    var body: some View {
        HStack(spacing: 10) {
            Text(binding.label).lineLimit(1)
            Spacer()
            if let s = state {
                Text("\(s.intensity * 100, format: .number.precision(.fractionLength(0))) %")
                    .monospacedDigit()
                if let pan = s.pan {
                    Text("Pan \(pan, format: .number.precision(.fractionLength(0)))°").monospacedDigit()
                }
                if let tilt = s.tilt {
                    Text("Tilt \(tilt, format: .number.precision(.fractionLength(0)))°").monospacedDigit()
                }
                if let angle = s.beamAngle {
                    Text("Zoom \(angle, format: .number.precision(.fractionLength(0)))°").monospacedDigit()
                }
                if case .strobe(let hz) = s.shutter {
                    Text("Strobe \(hz, format: .number.precision(.fractionLength(1))) Hz").monospacedDigit()
                } else if s.shutter == .closed {
                    Text("Shutter Closed")
                }
                if let c = s.color {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(red: c.x, green: c.y, blue: c.z))
                        .frame(width: 16, height: 16)
                }
            } else {
                Text("No data").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}
