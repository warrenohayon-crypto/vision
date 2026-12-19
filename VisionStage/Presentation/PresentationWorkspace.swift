//
//  PresentationWorkspace.swift
//  VisionStage
//
//  Presentation mode in the Mac and iPad window (card P3-02). The window's own 3D view stays (no
//  second scene is built): while presenting, the inspector, sidebar and toolbar are hidden, the 3D
//  view is forced, a large control bar floats at the bottom, the Mac window goes full screen, and:
//  - views fly the camera there (`ViewpointMath.interpolate`, eased); a newer move retargets from
//    wherever the camera is;
//  - a click or tap lights the laser pointer instead of selecting (the 3D view asks
//    `PresentationSession.laserTap`); dragging still orbits, scrolling and pinching still zoom, but
//    objects can't be moved (`StageEditor.isEditingLocked`, `SpaceRig.beginDrag`);
//  - keys and clickers: arrows, Page Up/Down and Space move between views, Home/End jump, D is
//    dark venue, 1–9 toggle options, Escape asks to exit. On the Mac a local key monitor catches
//    them (and swallows ⌘Z/⇧⌘Z, so a stray undo can't change the design mid-pitch); on the iPad a
//    focused key handler does;
//  - dark venue dims the two lights and the background and turns the beams up.
//

#if !os(visionOS)
import SwiftUI
import RealityKit
import VisionStageCore
import VisionStageRender
#if os(macOS)
import AppKit
#endif

extension View {
    /// Presentation mode for the workspace's 3D/plan area (`StageWorkspaceView`).
    func presentationHost(editor: StageEditor, objects: ViewportObjects,
                          mode: Binding<StageWorkspaceView.Mode>) -> some View {
        modifier(PresentationHostModifier(editor: editor, objects: objects, mode: mode))
    }
}

/// What presenting changed in the window, to put back when it ends.
@MainActor
private final class PresentationHostState {
    let laser = LaserPointer()
    var tween: Task<Void, Never>?
    var previousMode: StageWorkspaceView.Mode?
    var lightIntensities: [String: Float] = [:]
    #if os(macOS)
    weak var window: NSWindow?
    var enteredFullScreen = false
    var keyMonitor: Any?
    #endif
}

private struct PresentationHostModifier: ViewModifier {
    let editor: StageEditor
    let objects: ViewportObjects
    @Binding var mode: StageWorkspaceView.Mode

    @State private var state = PresentationHostState()
    @FocusState private var hasKeyFocus: Bool

    private var session: PresentationSession { .for(editor) }

    func body(content: Content) -> some View {
        let session = self.session
        content
            .overlay(alignment: .bottom) {
                if session.isPresenting {
                    PresentationControlBar(session: session)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(radius: 12)
                        .padding(.bottom, 28)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: session.isPresenting)
            .presentationExitConfirmation(session)
            #if os(macOS)
            .toolbar(session.isPresenting ? .hidden : .automatic, for: .windowToolbar)
            #else
            .toolbar(session.isPresenting ? .hidden : .automatic, for: .navigationBar)
            .statusBarHidden(session.isPresenting)
            .persistentSystemOverlays(session.isPresenting ? .hidden : .automatic)
            .focusable(session.isPresenting)
            .focused($hasKeyFocus)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                guard session.isPresenting, !session.isExitRequested, let input = Self.input(for: press) else { return .ignored }
                return session.handle(input) ? .handled : .ignored
            }
            #endif
            .onAppear {
                session.captureCurrentView = { [objects] in
                    let pose = ViewpointMath.pose(of: objects.camera)
                    return (pose, ViewpointMath.suggestedScale(for: pose))
                }
                session.laserTap = { [weak objects, state] point, size in
                    guard let objects else { return }
                    Self.pointLaser(state.laser, objects: objects, at: point, viewSize: size)
                }
                if session.isPresenting { begin() }
            }
            .onDisappear {
                end()   // unconditionally: the window may have ended the presentation first
                session.captureCurrentView = nil
                session.laserTap = nil
            }
            .onChange(of: session.isPresenting) { _, presenting in
                presenting ? begin() : end()
            }
            .onChange(of: session.transition?.serial) {
                if let transition = session.transition { animate(transition) }
            }
            .onChange(of: session.overrides) { _, overrides in
                objects.rig.renderer.setVisibilityOverrides(overrides)
            }
            .onChange(of: session.isDarkVenue) { _, dark in
                applyDarkVenue(dark)
            }
    }

    // MARK: Start and end

    private func begin() {
        if state.previousMode == nil { state.previousMode = mode }
        mode = .model3D
        if state.laser.root.parent == nil { objects.scene.addChild(state.laser.root) }
        objects.rig.cancelDrag()
        objects.rig.renderer.setVisibilityOverrides(session.overrides)
        applyDarkVenue(session.isDarkVenue)
        #if os(macOS)
        enterFullScreen()
        installKeyMonitor()
        #else
        hasKeyFocus = true
        #endif
        if let transition = session.transition { animate(transition) }
    }

    private func end() {
        state.tween?.cancel()
        state.tween = nil
        state.laser.hide()
        objects.rig.renderer.setVisibilityOverrides(.none)
        applyDarkVenue(false)
        if let previous = state.previousMode { mode = previous }
        state.previousMode = nil
        #if os(macOS)
        removeKeyMonitor()
        leaveFullScreen()
        #else
        hasKeyFocus = false
        #endif
    }

    // MARK: Camera flights

    private func animate(_ transition: PresentationSession.Transition) {
        state.tween?.cancel()
        let from = objects.camera
        let to = ViewpointMath.camera(for: ViewpointPose(eye: transition.to.eye, target: transition.to.target))
        let duration = ViewpointMath.duration(for: .cameraTween, from: from, to: to)
        let serial = transition.serial
        let objects = self.objects, session = self.session
        state.tween = Task { @MainActor in
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let k = min(1, (ContinuousClock.now - start) / .seconds(duration))
                objects.camera = ViewpointMath.interpolate(from, to, t: Float(ViewpointMath.ease(k)))
                if k >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled else { return }
            objects.hasFramedCamera = true
            session.finishTransition(serial)
        }
    }

    // MARK: Laser pointer

    /// Lights the laser where the ray through `point` meets the scene (or the floor).
    private static func pointLaser(_ laser: LaserPointer, objects: ViewportObjects, at point: CGPoint, viewSize: CGSize) {
        guard let ray = objects.camera.ray(through: point, viewSize: viewSize) else { return }
        var spot: SIMD3<Float>?
        if let hit = objects.hit(at: point, viewSize: viewSize) {
            spot = ray.origin + ray.direction * hit.distance
        } else if ray.direction.y < -1e-4 {
            spot = ray.origin + ray.direction * (-ray.origin.y / ray.direction.y)
        }
        guard let spot else { return }
        // About 0.6 % of the distance: a few pixels whatever the zoom.
        laser.show(at: spot, radius: max(0.01, simd_distance(spot, ray.origin) * 0.006))
    }

    // MARK: Dark venue

    private static let lightNames = ["key light", "fill light"]
    /// Lights at this fraction in a dark venue; beams this much stronger.
    private static let darkLightFactor: Float = 0.08
    private static let darkBeamIntensity: Float = 2.5

    private func applyDarkVenue(_ dark: Bool) {
        for name in Self.lightNames {
            guard let light = objects.scene.children.first(where: { $0.name == name }) as? DirectionalLight else { continue }
            if state.lightIntensities[name] == nil { state.lightIntensities[name] = light.light.intensity }
            let normal = state.lightIntensities[name] ?? light.light.intensity
            light.light.intensity = dark ? normal * Self.darkLightFactor : normal
        }
        objects.rig.renderer.setBeamIntensity(dark ? Self.darkBeamIntensity : 1)
    }

    // MARK: Keys

    #if os(iOS)
    private static func input(for press: KeyPress) -> PresentationInput? {
        switch press.key {
        case .rightArrow: return .rightArrow
        case .leftArrow: return .leftArrow
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .pageUp: return .pageUp
        case .pageDown: return .pageDown
        case .space: return .space
        case .home: return .home
        case .end: return .end
        case .escape: return .escape
        default:
            guard press.modifiers.isEmpty || press.modifiers == .shift, let c = press.characters.first else { return nil }
            return .character(c)
        }
    }
    #endif

    #if os(macOS)
    private static func input(for event: NSEvent) -> PresentationInput? {
        switch event.keyCode {
        case 123: return .leftArrow
        case 124: return .rightArrow
        case 125: return .downArrow
        case 126: return .upArrow
        case 116: return .pageUp
        case 121: return .pageDown
        case 49: return .space
        case 115: return .home
        case 119: return .end
        case 53: return .escape
        default:
            guard let c = event.charactersIgnoringModifiers?.first else { return nil }
            return .character(c)
        }
    }

    private func installKeyMonitor() {
        guard state.keyMonitor == nil else { return }
        let session = self.session, state = self.state
        state.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard session.isPresenting, !session.isExitRequested,
                  state.window == nil || event.window === state.window else { return event }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers.contains(.command) {
                // ⌘Z and ⇧⌘Z: no undo or redo in front of a client.
                return event.charactersIgnoringModifiers?.lowercased() == "z" ? nil : event
            }
            guard modifiers.isDisjoint(with: [.control, .option]), let input = Self.input(for: event) else { return event }
            return session.handle(input) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = state.keyMonitor { NSEvent.removeMonitor(monitor) }
        state.keyMonitor = nil
    }

    private func enterFullScreen() {
        // The document window: the main window (the key window may be a closing sheet).
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow else { return }
        state.window = window
        if !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            state.enteredFullScreen = true
        }
    }

    private func leaveFullScreen() {
        if state.enteredFullScreen, let window = state.window, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        state.enteredFullScreen = false
        state.window = nil
    }
    #endif
}
#endif
