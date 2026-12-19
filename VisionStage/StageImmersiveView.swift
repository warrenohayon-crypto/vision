//
//  StageImmersiveView.swift
//  VisionStage
//
//  visionOS only: the immersive space, its gestures and ARKit head tracking. On Mac and iPad the
//  document window shows `StageWorkspaceView` instead (card F-09).
//
//  P3-02, client presentation: while the document's `PresentationSession` presents, a tap lights
//  the laser pointer instead of selecting, nothing can be dragged, and each view moves the model:
//  between table views it turns, slides and rescales (about a second); any move to, from or between
//  full-size views fades out and back in, with the viewer standing at the view's eye (moving the
//  world around someone standing is uncomfortable). Dark venue keeps the mixed immersion style and
//  asks for the `.ultraDark` surroundings effect, which dims passthrough strongly, plus stronger
//  beams. Progressive and full immersion were left out on purpose: they stop the scene a short walk
//  from where the space opened, which breaks walking a full-size audience position, and they need
//  an environment the app doesn't have yet.
//

#if os(visionOS)
import SwiftUI
import RealityKit
import ARKit
import Combine
import os
import QuartzCore
import UIKit
import VisionStageCore
import VisionStageRender

// MARK: - 3D Immersive View

/// The space's content: the active document's stage, rebuilt when another document takes over
/// the space. Empty if no document is active (its window closed; the space is then dismissed).
struct ImmersiveSpaceRoot: View {
    @Environment(StageViewModel.self) private var model
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        Group {
            if let editor = model.activeEditor {
                StageImmersiveView(editor: editor)
                    .id(ObjectIdentifier(editor))
            }
        }
        // Without a document there is nothing to show, not even the in-space controls: close.
        .onChange(of: model.activeEditor == nil, initial: true) { _, noDocument in
            if noDocument { Task { await dismissImmersiveSpace() } }
        }
    }
}

struct StageImmersiveView: View {
    @Environment(StageViewModel.self) private var model
    let editor: StageEditor
    /// Built once for the life of the view (not on every view init).
    @StateObject private var space = SpaceObjects()
    private var rig: SpaceRig { space.rig }
    private var head: HeadTracker { space.head }
    /// True while a drag gesture is in progress. SwiftUI resets it when the
    /// gesture ends *or is cancelled*; `onEnded` only runs on a normal end.
    @GestureState private var isDragGestureActive = false
    /// Where the user was when the model was last placed (see Recenter).
    @State private var pose = StagePresentation.Pose.origin
    /// The document's client presentation (P3-02).
    private var session: PresentationSession { .for(editor) }

    private static let controlsID = "controls"

    var body: some View {
        RealityView { content, attachments in
            let signposter = StageSignpost.signposter
            let openState = signposter.beginInterval("SpaceOpen", id: signposter.makeSignpostID())
            defer { signposter.endInterval("SpaceOpen", openState) }
            content.add(rig.presentation)
            content.add(rig.controlAnchor)
            content.add(space.laser.root)
            rig.stageRoot.addChild(FloorGrid.make())
            if let panel = attachments.entity(for: Self.controlsID) {
                // Faces the user through `controlAnchor`'s orientation (a real
                // transform, so taps land where the panel is drawn).
                rig.controlAnchor.addChild(panel)
            }
            // Build first, so `place` knows the rig's footprint.
            rig.attach(editor)
            place()
        } attachments: {
            Attachment(id: Self.controlsID) {
                StageSpaceControls(session: session, onRecenter: recenter)
                    .environment(model)
            }
        }
        // Dark venue (P3-02): passthrough dimmed hard.
        .preferredSurroundingsEffect(session.isDarkVenue ? .ultraDark : nil)
        // Tap an element to select it in the control panel; while presenting, to point at it.
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
            if editor.isEditingLocked {
                let point = value.convert(value.location3D, from: .local, to: .scene)
                pointLaser(at: point)
                return
            }
            // A merged curve chunk (PERF-02) is one tap target: the curve under the finger is found
            // from the tap location.
            let point = value.convert(value.location3D, from: .local, to: rig.renderer.root)
            if let id = rig.nodeID(for: value.entity, at: point) {
                editor.selectedID = id
            }
        })
        // Drag an element across the floor. The node follows the pinch by the
        // offset from where the pinch started (so an off-center grab doesn't
        // jump); every sample goes to the store under the drag's key, so the
        // whole drag is one undo step and the panel updates when you let go.
        // The pinch is converted to model space (the renderer's root), which is
        // real metres at every display scale. A fixture brought near a truss
        // snaps onto it (D5-01): on the table the pinch itself looks for the
        // truss; at full size, where the truss is out of reach, the line from
        // the head through the pinch does (point at the truss).
        .gesture(DragGesture().targetedToAnyEntity()
            .updating($isDragGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard let id = rig.nodeID(for: value.entity) else { return }
                let start = SIMD3<Double>(value.convert(value.startLocation3D, from: .local, to: rig.renderer.root))
                if !rig.isDragging(id, startPinch: start) {
                    // Locked nodes (roofs, decks, tents) can be selected but not moved.
                    guard rig.beginDrag(id, startPinch: start) else { return }
                }
                let pinch = value.convert(value.location3D, from: .local, to: rig.renderer.root)
                rig.updateDrag(pinch: SIMD3<Double>(pinch), rayOrigin: pointingOrigin())
            }
            .onEnded { _ in
                rig.endDrag()
            })
        .onChange(of: isDragGestureActive) { _, active in
            // A cancelled gesture never reaches onEnded: revert the drag. Wait
            // one main-actor turn first, so a normal end's onEnded runs whatever
            // order SwiftUI uses, and cancel only if that same drag is still in
            // progress.
            guard !active, let pending = rig.drag else { return }
            Task { @MainActor in
                if rig.isDragging(pending.id, startPinch: pending.startPinch) {
                    rig.cancelDrag()
                }
            }
        }
        .onChange(of: model.displayScale) {
            // A presentation view places the model itself (see runTransition).
            guard session.currentViewpoint == nil else { return }
            // Use where the user is now: they may have walked since the last placement.
            pose = head.currentPose(fallbackYaw: pose.yaw) ?? pose
            place()
        }
        .onChange(of: session.transition?.serial) {
            if let transition = session.transition { runTransition(transition) }
        }
        .onChange(of: session.overrides, initial: true) { _, overrides in
            rig.renderer.setVisibilityOverrides(overrides)
        }
        .onChange(of: session.isDarkVenue, initial: true) { _, dark in
            rig.renderer.setBeamIntensity(dark ? Self.darkBeamIntensity : 1)
        }
        .task {
            // Additive beams (R-06); until then they are alpha-blended.
            await rig.renderer.prepareBeamMaterials()
            registerViewCapture()
            await head.run()
            // The space opens with the model placed from the space origin
            // (the floor under the user). Once head tracking reports a pose,
            // put the table model in front of where the user actually looks.
            // Walk mode keeps the original placement. A presentation that
            // started before the space opened goes to its view now.
            if session.isPresenting, let transition = session.transition {
                if let p = await head.firstPose(fallbackYaw: pose.yaw) { pose = p }
                runTransition(transition)
            } else if model.displayScale.isOnTable, let p = await head.firstPose(fallbackYaw: pose.yaw) {
                pose = p
                place()
            }
            await keepControlNearUser()
        }
        .onDisappear {
            // The space closed (or shows another document): the presentation can't go on.
            space.transitionTask?.cancel()
            session.captureCurrentView = nil
            session.exit()
            rig.renderer.setVisibilityOverrides(.none)
            rig.cancelDrag()
            rig.detach()
            head.stop()
        }
    }

    /// At full size: the head, in model space, so the truss search is a ray from the eyes through
    /// the dragged fixture (it finds a truss overhead). On the table, or without head tracking
    /// (the simulator): nil, so the pinch point itself is the probe.
    private func pointingOrigin() -> SIMD3<Double>? {
        guard model.displayScale == .walk, rig.drag?.trussIndex != nil, let eye = head.currentHeadPosition() else { return nil }
        return SIMD3<Double>(rig.renderer.root.convert(position: eye, from: nil))
    }

    /// Places the rig for the current scale mode around `pose`.
    private func place() {
        space.shownPlacement = nil
        rig.place(StagePresentation.placement(for: model.displayScale, pose: pose, pivot: rig.pivot(),
                                              footprint: rig.rigFootprint()))
    }

    /// Puts the model in front of the user again (the space origin if head
    /// tracking is unavailable, e.g. in the simulator).
    private func recenter() {
        pose = head.currentPose(fallbackYaw: pose.yaw) ?? .origin
        if session.isPresenting, let viewpoint = session.currentViewpoint {
            space.transitionTask?.cancel()
            space.shownPlacement = nil
            rig.presentation.components.set(OpacityComponent(opacity: 1))
            rig.place(Self.placement(for: viewpoint, viewer: pose))
            return
        }
        place()
    }

    // MARK: Presentation (P3-02)

    /// Beams this much stronger in a dark venue.
    private static let darkBeamIntensity: Float = 2.5

    private static func placement(for viewpoint: PresentationViewpoint, viewer: StagePresentation.Pose) -> StagePresentation.Placement {
        ViewpointMath.placement(for: ViewpointPose(eye: viewpoint.eye, target: viewpoint.target),
                                scale: DisplayScale(viewpoint.scale), viewer: viewer)
    }

    /// Lets Views & Options save what the wearer sees now: their head in the model, and the scale.
    private func registerViewCapture() {
        let rig = self.rig, head = self.head, model = self.model
        session.captureCurrentView = { [pose] in
            guard let placement = rig.placement else { return nil }
            let viewer = head.currentPose(fallbackYaw: pose.yaw) ?? pose
            let eye = head.currentHeadPosition() ?? SIMD3(viewer.position.x, 1.6, viewer.position.z)
            let forward = StagePresentation.rotation(yaw: viewer.yaw).act([0, 0, -1])
            let mode = model.displayScale
            return (ViewpointMath.capture(head: eye, forward: forward, placement: placement, scale: mode), mode.presentationScale)
        }
    }

    /// The laser pointer at `point` (space coordinates), sized for how far it is from the eyes.
    private func pointLaser(at point: SIMD3<Float>) {
        let distance = head.currentHeadPosition().map { simd_distance($0, point) } ?? 1
        space.laser.show(at: point, radius: max(0.004, distance * 0.008))
    }

    /// Animates the move to a presentation view, then tells the session it is done. A newer move
    /// cancels this one and starts from wherever the model is.
    private func runTransition(_ transition: PresentationSession.Transition) {
        space.transitionTask?.cancel()
        let viewpoint = transition.to, serial = transition.serial
        let scale = DisplayScale(viewpoint.scale)
        // Decided from what is on screen: never tween a life-size or half-faded model.
        let shown = space.shownPlacement ?? rig.placement
        let opacity = rig.presentation.components[OpacityComponent.self]?.opacity ?? 1
        switch ViewpointMath.headsetStyle(requested: transition.style, shownScale: shown?.scale, opacity: opacity) {
        case .modelTween:
            // The table stays where it is (around `pose`); the model turns, slides and rescales.
            let target = Self.placement(for: viewpoint, viewer: pose)
            let from = space.shownPlacement ?? rig.placement ?? target
            let duration = ViewpointMath.duration(for: .modelTween)
            space.transitionTask = Task { @MainActor in
                rig.cancelDrag()
                rig.presentation.components.set(OpacityComponent(opacity: 1))
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    let k = min(1, (ContinuousClock.now - start) / .seconds(duration))
                    let p = ViewpointMath.interpolate(from, target, t: Float(ViewpointMath.ease(k)))
                    showPlacement(p)
                    if k >= 1 { break }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                guard !Task.isCancelled else { return }
                finishTransition(at: target, scale: scale, serial: serial)
            }
        case .fadeThrough, .cameraTween:
            space.transitionTask = Task { @MainActor in
                rig.cancelDrag()
                await fade(to: 0)
                guard !Task.isCancelled else { return }
                // The viewer stands where they are now; the view comes to them.
                pose = head.currentPose(fallbackYaw: pose.yaw) ?? pose
                finishTransition(at: Self.placement(for: viewpoint, viewer: pose), scale: scale, serial: serial)
                await fade(to: 1)
            }
        }
    }

    private func finishTransition(at placement: StagePresentation.Placement, scale: DisplayScale, serial: Int) {
        space.shownPlacement = nil
        rig.place(placement)   // also regrows hit boxes for the new scale, once
        model.displayScale = scale
        session.finishTransition(serial)
    }

    /// Writes an in-between placement to the entities only (no hit-box regrowing per frame).
    private func showPlacement(_ p: StagePresentation.Placement) {
        space.shownPlacement = p
        rig.presentation.position = p.position
        rig.presentation.orientation = StagePresentation.rotation(yaw: p.yaw)
        rig.presentation.scale = SIMD3(repeating: p.scale)
        rig.stageRoot.position = p.rootOffset
        rig.controlAnchor.position = p.controlPosition
        rig.controlAnchor.orientation = p.controlOrientation
    }

    /// Fades the model (not the control panel) to `opacity` from where it is.
    private func fade(to opacity: Float) async {
        let from = rig.presentation.components[OpacityComponent.self]?.opacity ?? 1
        let steps = 12
        for i in 1...steps {
            if Task.isCancelled { return }
            let k = Float(i) / Float(steps)
            rig.presentation.components.set(OpacityComponent(opacity: from + (opacity - from) * k))
            try? await Task.sleep(for: .seconds(ViewpointMath.fadeDuration / Double(steps)))
        }
    }

    /// Brings the control panel back in front of the user when they walk
    /// away from it (the model stays), so Exit and Recenter are always in reach.
    /// On the table it lands on the user's side of the model, not inside it.
    private func keepControlNearUser() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard let here = head.currentPose(fallbackYaw: pose.yaw) else { continue }
            let control = rig.controlAnchor.position
            let gap = simd_distance(SIMD2(control.x, control.z), SIMD2(here.position.x, here.position.z))
            if gap > StagePresentation.controlFollowDistance {
                let mode = model.displayScale
                rig.controlAnchor.position = StagePresentation.controlPosition(
                    for: mode, pose: here, rig: rig.placement, footprint: rig.rigFootprint())
                rig.controlAnchor.orientation = StagePresentation.controlOrientation(for: mode, pose: here)
            }
        }
    }
}

/// The 3D view's long-lived objects (the scene and the ARKit session),
/// held by `@StateObject` so they're created once, not on each view init.
@MainActor
final class SpaceObjects: ObservableObject {
    let rig = SpaceRig()
    let head = HeadTracker()
    /// P3-02: the laser pointer, the running view transition, and the placement it shows now
    /// (nil when the model sits at `rig.placement`).
    let laser = LaserPointer()
    var transitionTask: Task<Void, Never>?
    var shownPlacement: StagePresentation.Placement?
}

// MARK: - Control inside the space

/// Scale, recenter and exit, floating in the 3D space. While presenting: the presentation's
/// controls instead (the scale comes from the views, and exiting means ending the presentation).
struct StageSpaceControls: View {
    @Environment(StageViewModel.self) private var model
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    let session: PresentationSession
    let onRecenter: () -> Void

    var body: some View {
        if session.isPresenting {
            VStack(spacing: 12) {
                PresentationControlBar(session: session, vertical: true)
                if session.isExitRequested {
                    // A tap on the exit button asks here too (the window asks as well).
                    HStack(spacing: 12) {
                        Button("End Presentation", role: .destructive) { session.exit() }
                        Button("Cancel") { session.isExitRequested = false }
                    }
                    .controlSize(.large)
                }
                if session.currentViewpoint == nil { scalePicker }
                Button("Recentre", systemImage: "scope", action: onRecenter)
            }
            .padding(16)
            .frame(width: 560)
            .glassBackgroundEffect()
            // (Exit is confirmed in the document window, which shows the presenter's remote.)
        } else {
            editingControls
        }
    }

    @ViewBuilder
    private var scalePicker: some View {
        @Bindable var model = model
        Picker("Scale", selection: $model.displayScale) {
            ForEach(DisplayScale.allCases) { scale in
                Text(verbatim: scale.shortTitle)
                    .accessibilityLabel(scale.title)
                    .tag(scale)
            }
        }
        .pickerStyle(.segmented)
    }

    private var editingControls: some View {
        @Bindable var model = model
        return VStack(spacing: 12) {
            Picker("Scale", selection: $model.displayScale) {
                ForEach(DisplayScale.allCases) { scale in
                    Text(verbatim: scale.shortTitle)
                        .accessibilityLabel(scale.title)
                        .tag(scale)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 12) {
                Button("Recentre", systemImage: "scope", action: onRecenter)
                // The document's window stays open while the space shows it
                // (closing it closes the space), so exiting leaves it as the UI.
                Button("Exit", systemImage: "xmark.circle", role: .destructive) {
                    Task { await dismissImmersiveSpace() }
                }
            }
        }
        .padding(16)
        .frame(width: 380)
        .glassBackgroundEffect()
    }
}

// MARK: - Head tracking

/// The user's head pose from ARKit world tracking (no permission needed).
/// Used to place the model in front of the user and to recenter.
@MainActor
final class HeadTracker {
    private let session = ARKitSession()
    private let worldTracking = WorldTrackingProvider()

    func run() async {
        guard WorldTrackingProvider.isSupported else { return }
        do {
            try await session.run([worldTracking])
        } catch {
            print("[HeadTracker] World tracking unavailable: \(error)")
        }
    }

    func stop() {
        session.stop()
    }

    /// The pose now, or nil if tracking isn't running yet.
    func currentPose(fallbackYaw: Float) -> StagePresentation.Pose? {
        guard worldTracking.state == .running,
              let anchor = worldTracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()),
              anchor.isTracked else { return nil }
        return StagePresentation.pose(fromDevice: anchor.originFromAnchorTransform, fallbackYaw: fallbackYaw)
    }

    /// The head's position in the space (the immersive space's origin frame), or nil if tracking
    /// isn't running yet.
    func currentHeadPosition() -> SIMD3<Float>? {
        guard worldTracking.state == .running,
              let anchor = worldTracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()),
              anchor.isTracked else { return nil }
        let c = anchor.originFromAnchorTransform.columns.3
        return SIMD3(c.x, c.y, c.z)
    }

    /// Waits up to about 2 seconds for the first tracked pose.
    func firstPose(fallbackYaw: Float) async -> StagePresentation.Pose? {
        for _ in 0..<20 {
            if let pose = currentPose(fallbackYaw: fallbackYaw) { return pose }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return nil }
        }
        return nil
    }
}

#endif // os(visionOS)
