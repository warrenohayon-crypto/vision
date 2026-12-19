//
//  PresentationSession.swift
//  VisionStage
//
//  Client presentation mode (card P3-02): the state of one document's presentation, UI-free so
//  AppLogicTests can drive it. One session per editor (`PresentationSession.for(_:)`).
//
//  - `start` snapshots the document's views and options, locks editing (`StageEditor.isEditingLocked`)
//    and clears the selection; `exit` undoes all of that. The document is never edited while
//    presenting: the view's visibility and the active options reach the renderer as overrides.
//  - `next`/`previous`/`go(to:)` move between views. Each move publishes a `Transition` (a serial,
//    from, to, and how to animate); the 3D view animates it and calls `finishTransition`. A move
//    during a transition simply publishes a newer one: the view retargets from where it is.
//  - Keys and clickers map to commands through `command(for:)` (arrows, Page Up/Down, Space,
//    Home/End, Escape asks to exit, D for dark venue, 1–9 toggle options).
//

import CoreGraphics
import Foundation
import Observation
import VisionStageCore

/// A key from a keyboard or presentation clicker (clickers send Page Up/Down or the arrows).
enum PresentationInput: Equatable {
    case rightArrow, leftArrow, upArrow, downArrow, pageUp, pageDown, space, home, end, escape
    case character(Character)
}

/// What the presenter asked for.
enum PresentationCommand: Equatable {
    case next, previous, first, last
    /// Ask to leave (the UI confirms, so a stray key never ends a pitch).
    case requestExit
    case toggleDarkVenue
    /// Toggle the option at this position in the document's option list (0-based).
    case toggleOption(Int)
}

@Observable
final class PresentationSession {
    enum Phase: Equatable { case idle, presenting }

    /// A move to a view, for the 3D view to animate.
    struct Transition: Equatable {
        /// Increases with every move; the 3D view finishes the newest one.
        let serial: Int
        let from: PresentationViewpoint?
        let to: PresentationViewpoint
        let style: ViewpointMath.TransitionStyle
    }

    let platform: ViewpointMath.Platform
    @ObservationIgnored private(set) weak var editor: StageEditor?

    private(set) var phase: Phase = .idle
    /// The views and options as they were when the presentation started.
    private(set) var setup = PresentationSetup()
    /// The view shown (an index in `setup.viewpoints`), nil before the first or without views.
    private(set) var index: Int?
    private(set) var activeOptions: [PresentationOptionID] = []
    private(set) var isDarkVenue = false
    /// The newest move; nil once it is finished (or when nothing moved yet).
    private(set) var transition: Transition?
    /// True after Escape (or the exit button) until the presenter confirms or cancels.
    var isExitRequested = false

    @ObservationIgnored private var serial = 0

    /// The current view of the 3D view that shows this document, for "Add View": set by that view
    /// while it is on screen.
    @ObservationIgnored var captureCurrentView: (() -> (pose: ViewpointPose, scale: PresentationScale)?)?
    /// Mac and iPad: a tap in the 3D view while presenting (point, view size), which lights the
    /// laser pointer instead of selecting. Set by the presentation overlay.
    @ObservationIgnored var laserTap: ((CGPoint, CGSize) -> Void)?
    /// The Views & Options sheet of this document's window is shown.
    var isSetupSheetPresented = false

    init(editor: StageEditor, platform: ViewpointMath.Platform) {
        self.editor = editor
        self.platform = platform
    }

    // MARK: One per document

    @ObservationIgnored private static var sessions: [ObjectIdentifier: PresentationSession] = [:]

    static var currentPlatform: ViewpointMath.Platform {
        #if os(visionOS)
        .headset
        #else
        .window
        #endif
    }

    /// The session of `editor` (made on first use).
    static func `for`(_ editor: StageEditor) -> PresentationSession {
        let key = ObjectIdentifier(editor)
        if let session = sessions[key], session.editor === editor { return session }
        sessions = sessions.filter { $0.value.editor != nil }
        let session = PresentationSession(editor: editor, platform: currentPlatform)
        sessions[key] = session
        return session
    }

    // MARK: State

    var isPresenting: Bool { phase == .presenting }

    var currentViewpoint: PresentationViewpoint? {
        guard let index, setup.viewpoints.indices.contains(index) else { return nil }
        return setup.viewpoints[index]
    }

    var viewpointCount: Int { setup.viewpoints.count }

    var canGoNext: Bool { isPresenting && (index.map { $0 + 1 < viewpointCount } ?? (viewpointCount > 0)) }
    var canGoPrevious: Bool { isPresenting && (index ?? 0) > 0 }

    /// "2 / 5", or nil without views.
    var positionText: String? {
        guard viewpointCount > 0 else { return nil }
        return "\((index ?? -1) + 1) / \(viewpointCount)"
    }

    /// What the renderer shows over the document: nothing while not presenting.
    var overrides: VisibilityOverrides {
        guard isPresenting else { return .none }
        return setup.overrides(viewpoint: currentViewpoint, activeOptions: activeOptions)
    }

    /// The display scale the current view asks for (headset), nil for a free view.
    var requestedScale: DisplayScale? { currentViewpoint.map { DisplayScale($0.scale) } }

    func isOptionActive(_ id: PresentationOptionID) -> Bool { activeOptions.contains(id) }

    // MARK: Start and exit

    /// Starts presenting the editor's document from view `startIndex` (default: the first, if
    /// any). Returns false if already presenting or the document is gone.
    @discardableResult
    func start(at startIndex: Int? = nil) -> Bool {
        guard phase == .idle, let editor else { return false }
        setup = editor.document.presentationSetup
        editor.isEditingLocked = true
        editor.selectedID = nil
        phase = .presenting
        index = nil
        activeOptions = []
        isDarkVenue = false
        isExitRequested = false
        transition = nil
        if !setup.viewpoints.isEmpty {
            go(to: min(max(startIndex ?? 0, 0), setup.viewpoints.count - 1))
        }
        return true
    }

    /// Stops presenting: editing is unlocked and the document shows as it is again.
    func exit() {
        guard phase == .presenting else { return }
        phase = .idle
        editor?.isEditingLocked = false
        index = nil
        activeOptions = []
        isDarkVenue = false
        isExitRequested = false
        transition = nil
    }

    // MARK: Moving between views

    func next() {
        guard canGoNext else { return }
        go(to: (index ?? -1) + 1)
    }

    func previous() {
        guard canGoPrevious, let index else { return }
        go(to: index - 1)
    }

    /// Moves to view `i` (ignored when not presenting or out of range). Going to the view already
    /// shown does nothing.
    func go(to i: Int) {
        guard isPresenting, setup.viewpoints.indices.contains(i), i != index else { return }
        let from = currentViewpoint
        let to = setup.viewpoints[i]
        index = i
        activeOptions = setup.selection(arrivingAt: to, from: activeOptions)
        serial += 1
        transition = Transition(serial: serial, from: from, to: to,
                                style: ViewpointMath.transitionStyle(from: from?.scale, to: to.scale, on: platform))
    }

    /// The 3D view finished animating transition `serial` (an older one is ignored).
    func finishTransition(_ serial: Int) {
        guard transition?.serial == serial else { return }
        transition = nil
    }

    // MARK: Options and dark venue

    func toggleOption(_ id: PresentationOptionID) {
        guard isPresenting else { return }
        activeOptions = setup.toggling(id, in: activeOptions)
    }

    func setDarkVenue(_ on: Bool) {
        guard isPresenting else { return }
        isDarkVenue = on
    }

    // MARK: Keys

    /// The command for a key, if it means anything in a presentation.
    static func command(for input: PresentationInput) -> PresentationCommand? {
        switch input {
        case .rightArrow, .downArrow, .pageDown, .space: return .next
        case .leftArrow, .upArrow, .pageUp: return .previous
        case .home: return .first
        case .end: return .last
        case .escape: return .requestExit
        case .character(let c):
            switch c.lowercased() {
            case "d": return .toggleDarkVenue
            case "n": return .next
            case "p": return .previous
            default:
                if let digit = c.wholeNumberValue, (1...9).contains(digit) { return .toggleOption(digit - 1) }
                return nil
            }
        }
    }

    /// Carries out `command`. Returns false when it did nothing (so the key can go elsewhere).
    @discardableResult
    func perform(_ command: PresentationCommand) -> Bool {
        guard isPresenting else { return false }
        switch command {
        case .next:
            guard canGoNext else { return false }
            next()
        case .previous:
            guard canGoPrevious else { return false }
            previous()
        case .first:
            guard viewpointCount > 0 else { return false }
            go(to: 0)
        case .last:
            guard viewpointCount > 0 else { return false }
            go(to: viewpointCount - 1)
        case .requestExit:
            isExitRequested = true
        case .toggleDarkVenue:
            isDarkVenue.toggle()
        case .toggleOption(let i):
            guard setup.options.indices.contains(i) else { return false }
            toggleOption(setup.options[i].id)
        }
        return true
    }

    /// Handles a key: true if it was used.
    @discardableResult
    func handle(_ input: PresentationInput) -> Bool {
        guard let command = Self.command(for: input) else { return false }
        return perform(command)
    }
}
