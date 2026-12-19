//
//  AboutView.swift
//  VisionStage
//
//  About VisionStage (CONTENT-01): version, build and the open-source acknowledgements. On the
//  Mac it is the standard About panel (app menu), with the acknowledgements as its credits; on
//  visionOS and iPad a toolbar button in the document window opens a sheet.
//

import SwiftUI

#if os(macOS)
import AppKit

/// App menu > "About VisionStage": the standard panel, with the acknowledgements as credits.
struct AboutCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About VisionStage") {
                var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
                if let text = AboutInfo.acknowledgements() {
                    options[.credits] = NSAttributedString(string: text, attributes: [
                        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                        .foregroundColor: NSColor.labelColor,
                    ])
                }
                NSApplication.shared.orderFrontStandardAboutPanel(options: options)
            }
        }
    }
}
#else

/// The About sheet (visionOS and iPad).
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    private let acknowledgements = AboutInfo.acknowledgements()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Version", value: AboutInfo.versionText())
                }
                Section("Acknowledgements") {
                    if let acknowledgements {
                        Text(verbatim: acknowledgements)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    } else {
                        Text("The acknowledgements file is missing from this build.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("About VisionStage")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The toolbar button that opens ``AboutView``.
private struct AboutButton: ViewModifier {
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .stageLeading) {
                    Button {
                        isPresented = true
                    } label: {
                        Label("About VisionStage", systemImage: "info.circle")
                    }
                }
            }
            .sheet(isPresented: $isPresented) { AboutView() }
    }
}
#endif

extension View {
    /// Adds the About button to the document window's toolbar (visionOS and iPad; the Mac uses
    /// the app menu, see ``AboutCommands``).
    @ViewBuilder
    func aboutButton() -> some View {
        #if os(macOS)
        self
        #else
        modifier(AboutButton())
        #endif
    }
}
