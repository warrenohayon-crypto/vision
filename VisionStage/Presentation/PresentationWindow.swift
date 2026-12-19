//
//  PresentationWindow.swift
//  VisionStage
//
//  Presentation mode in the document window (card P3-02): the Present button and menu, the
//  Views & Options sheet, hiding the sidebar while presenting, ending the presentation when the
//  window closes, and (Vision Pro) the window turning into the presenter's remote.
//

import SwiftUI
import VisionStageCore

extension FocusedValues {
    /// The presentation of the focused document window, for the menu bar.
    @Entry var presentationSession: PresentationSession?
}

extension View {
    /// Presentation support for a document window: the menu-bar target, the Views & Options
    /// sheet, the sidebar hidden while presenting, and the presentation ended with the window.
    func presentationWindow(editor: StageEditor, columnVisibility: Binding<NavigationSplitViewVisibility>) -> some View {
        modifier(PresentationWindowModifier(editor: editor, columnVisibility: columnVisibility))
    }
}

private struct PresentationWindowModifier: ViewModifier {
    let editor: StageEditor
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @State private var visibilityBefore: NavigationSplitViewVisibility?

    func body(content: Content) -> some View {
        @Bindable var session = PresentationSession.for(editor)
        content
            .focusedSceneValue(\.presentationSession, session)
            .sheet(isPresented: $session.isSetupSheetPresented) {
                PresentationSetupSheet(editor: editor)
            }
            .onChange(of: session.isPresenting, initial: true) { _, presenting in
                if presenting {
                    if visibilityBefore == nil { visibilityBefore = columnVisibility }
                    columnVisibility = .detailOnly
                    session.isSetupSheetPresented = false
                } else if let before = visibilityBefore {
                    columnVisibility = before
                    visibilityBefore = nil
                }
            }
            // The window is closing: its document can't be presented any more.
            .onDisappear { session.exit() }
    }
}

/// The toolbar's Present button: starts presenting (on Vision Pro, in the 3D space, opening it
/// if needed); its menu also opens Views & Options.
struct PresentToolbarButton: View {
    let editor: StageEditor
    @Environment(StageViewModel.self) private var model
    #if os(visionOS)
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    #endif

    var body: some View {
        let session = PresentationSession.for(editor)
        Menu {
            Button {
                start()
            } label: {
                Label("Start Presentation", systemImage: "play.fill")
            }
            Button {
                session.isSetupSheetPresented = true
            } label: {
                Label("Views & Options…", systemImage: "rectangle.stack")
            }
        } label: {
            Label("Present", systemImage: "play.rectangle")
        } primaryAction: {
            start()
        }
        .help(Text("Present to a client (views, options, dark venue)"))
        .disabled(session.isPresenting)
    }

    private func start() {
        let session = PresentationSession.for(editor)
        #if os(visionOS)
        // The presentation happens in the space: show this document there first.
        Task {
            if !(model.isImmersiveSpaceOpen && model.activeEditor === editor) {
                model.activeEditor = editor
                if !model.isImmersiveSpaceOpen {
                    guard case .opened = await openImmersiveSpace(id: StageViewModel.immersiveSpaceID) else { return }
                    model.isImmersiveSpaceOpen = true
                }
            }
            session.start()
        }
        #else
        session.start()
        #endif
    }
}

#if !os(visionOS)
/// The menu-bar commands (Mac, and iPad with a keyboard).
struct PresentationMenuCommands: Commands {
    @FocusedValue(\.presentationSession) private var session

    var body: some Commands {
        CommandMenu(Text("Present", comment: "Menu-bar menu for client presentations.")) {
            Button("Start Presentation") { session?.start() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(session == nil || session?.isPresenting == true)
            Button("Views & Options…") { session?.isSetupSheetPresented = true }
                .disabled(session == nil || session?.isPresenting == true)
            Divider()
            Button("Next View") { session?.next() }
                .disabled(session?.canGoNext != true)
            Button("Previous View") { session?.previous() }
                .disabled(session?.canGoPrevious != true)
            Button("Dark Venue") { session?.setDarkVenue(!(session?.isDarkVenue ?? true)) }
                .disabled(session?.isPresenting != true)
            Button("End Presentation") { session?.isExitRequested = true }
                .disabled(session?.isPresenting != true)
        }
    }
}
#endif

#if os(visionOS)
extension View {
    /// Vision Pro: while presenting, the document window shows the presenter's remote instead of
    /// the inspector (the wearer must not be able to edit from it either), without its toolbar.
    func presentationRemote(editor: StageEditor) -> some View {
        modifier(PresentationRemoteModifier(editor: editor))
    }
}

private struct PresentationRemoteModifier: ViewModifier {
    let editor: StageEditor

    func body(content: Content) -> some View {
        let session = PresentationSession.for(editor)
        Group {
            if session.isPresenting {
                PresentationRemoteView(session: session)
            } else {
                content
            }
        }
        .toolbar(session.isPresenting ? .hidden : .automatic, for: .navigationBar)
        .presentationExitConfirmation(session)
    }
}

/// The presenter's remote in the document window: the controls, large, and the list of views to
/// jump to.
struct PresentationRemoteView: View {
    @Bindable var session: PresentationSession

    var body: some View {
        VStack(spacing: 24) {
            PresentationNavigator(session: session)
                .padding(.top, 24)
            if !session.setup.options.isEmpty {
                PresentationOptionSwitcher(session: session)
            }
            HStack(spacing: 16) {
                DarkVenueToggle(session: session)
                HoldToExitButton(session: session)
            }
            if session.viewpointCount > 0 {
                List {
                    Section("Views") {
                        ForEach(Array(session.setup.viewpoints.enumerated()), id: \.element.id) { i, viewpoint in
                            Button {
                                session.go(to: i)
                            } label: {
                                HStack {
                                    Text(verbatim: "\(i + 1)").monospacedDigit().foregroundStyle(.secondary)
                                    Text(viewpoint.name)
                                    Spacer()
                                    Text(verbatim: DisplayScale(viewpoint.scale).shortTitle).foregroundStyle(.secondary)
                                    if session.index == i {
                                        Image(systemName: "eye.fill").foregroundStyle(.tint)
                                    }
                                }
                                .font(.title3)
                            }
                        }
                    }
                }
            } else {
                Text("No saved views: walk around freely, or add views in Views & Options.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer()
            }
        }
        .padding(.horizontal, 24)
        .navigationTitle(Text("Presenting"))
    }
}
#endif
