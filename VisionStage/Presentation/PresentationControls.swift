//
//  PresentationControls.swift
//  VisionStage
//
//  The presentation's controls, shared by the Mac/iPad overlay, the Vision Pro window and the
//  panel in the space (card P3-02): previous / next view, the option switcher, dark venue, and a
//  deliberate exit (hold the button, or tap it and confirm).
//

import SwiftUI
import VisionStageCore

/// Previous, the current view, next, the options, dark venue and exit, in one bar.
struct PresentationControlBar: View {
    @Bindable var session: PresentationSession
    /// Stacks the options under the navigation (the narrow panel in the space).
    var vertical = false

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 24))
        layout {
            PresentationNavigator(session: session)
            if !session.setup.options.isEmpty {
                PresentationOptionSwitcher(session: session)
            }
            HStack(spacing: 16) {
                DarkVenueToggle(session: session)
                HoldToExitButton(session: session)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
    }
}

/// Previous, the current view's name and position, next.
struct PresentationNavigator: View {
    @Bindable var session: PresentationSession

    var body: some View {
        HStack(spacing: 18) {
            Button {
                session.previous()
            } label: {
                Image(systemName: "chevron.backward.circle.fill")
                    .font(.system(size: 44))
            }
            .buttonStyle(.plain)
            .disabled(!session.canGoPrevious)
            .accessibilityLabel(Text("Previous View"))
            .help(Text("Previous View"))

            VStack(spacing: 2) {
                Text(session.currentViewpoint?.name ?? String(localized: "Free View", comment: "Presentation without a saved viewpoint: the viewer moves freely."))
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                if let position = session.positionText {
                    Text(verbatim: position)
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 160)

            Button {
                session.next()
            } label: {
                Image(systemName: "chevron.forward.circle.fill")
                    .font(.system(size: 44))
            }
            .buttonStyle(.plain)
            .disabled(!session.canGoNext)
            .accessibilityLabel(Text("Next View"))
            .help(Text("Next View"))
        }
    }
}

/// One picker per group of alternative options ("As Designed" or one of them); a single option
/// in its group is an on/off button.
struct PresentationOptionSwitcher: View {
    @Bindable var session: PresentationSession

    var body: some View {
        HStack(spacing: 14) {
            ForEach(session.setup.optionGroups, id: \.self) { group in
                let options = session.setup.options.filter { $0.group == group }
                if options.count == 1, let option = options.first {
                    Toggle(isOn: Binding(get: { session.isOptionActive(option.id) },
                                         set: { _ in session.toggleOption(option.id) })) {
                        Text(option.name)
                    }
                    .toggleStyle(.button)
                    .controlSize(.large)
                } else {
                    Picker(selection: Binding<PresentationOptionID?>(
                        get: { options.first { session.isOptionActive($0.id) }?.id },
                        set: { newValue in
                            if let newValue {
                                if !session.isOptionActive(newValue) { session.toggleOption(newValue) }
                            } else if let active = options.first(where: { session.isOptionActive($0.id) }) {
                                session.toggleOption(active.id)
                            }
                        })) {
                        Text("As Designed", comment: "Option switcher: no option layout, the design as drawn.")
                            .tag(PresentationOptionID?.none)
                        ForEach(options) { option in
                            Text(option.name).tag(Optional(option.id))
                        }
                    } label: {
                        Text(group.isEmpty ? String(localized: "Options") : group)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
    }
}

/// Darkens the venue and turns the beams up.
struct DarkVenueToggle: View {
    @Bindable var session: PresentationSession

    var body: some View {
        Toggle(isOn: Binding(get: { session.isDarkVenue }, set: { session.setDarkVenue($0) })) {
            Label("Dark Venue", systemImage: session.isDarkVenue ? "moon.stars.fill" : "moon.stars")
        }
        .toggleStyle(.button)
        .controlSize(.large)
        .help(Text("Darken the venue and turn the beams up (D)"))
    }
}

/// Ends the presentation only on purpose: hold it for a second, or tap it and confirm.
struct HoldToExitButton: View {
    @Bindable var session: PresentationSession
    @State private var progress: CGFloat = 0

    static let holdDuration: Double = 1.0

    var body: some View {
        Label("Hold to Exit", systemImage: "xmark")
            .labelStyle(.titleAndIcon)
            .font(.headline)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.red.opacity(0.18))
                        Capsule().fill(.red.opacity(0.55))
                            .frame(width: geometry.size.width * progress)
                    }
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onTapGesture { session.isExitRequested = true }
            .onLongPressGesture(minimumDuration: Self.holdDuration) {
                progress = 0
                session.exit()
            } onPressingChanged: { pressing in
                withAnimation(pressing ? .linear(duration: Self.holdDuration) : .easeOut(duration: 0.2)) {
                    progress = pressing ? 1 : 0
                }
            }
            .accessibilityLabel(Text("End Presentation"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.isExitRequested = true }
            .help(Text("Hold to end the presentation, or click and confirm"))
    }
}

extension View {
    /// Asks before ending the presentation (after Escape or a tap on the exit button).
    func presentationExitConfirmation(_ session: PresentationSession) -> some View {
        confirmationDialog(
            Text("End the presentation?"),
            isPresented: Binding(get: { session.isExitRequested && session.isPresenting },
                                 set: { if !$0 { session.isExitRequested = false } }),
            titleVisibility: .visible
        ) {
            Button("End Presentation", role: .destructive) { session.exit() }
            Button("Cancel", role: .cancel) { session.isExitRequested = false }
        }
    }
}
