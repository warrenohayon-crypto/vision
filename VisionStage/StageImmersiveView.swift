//
//  StageImmersiveView.swift
//  VisionStage
//
//  visionOS only: the immersive space, its gestures and ARKit head tracking. On Mac and iPad the
//  document window shows `StageWorkspaceView` instead (card F-09).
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

    private static let controlsID = "controls"

    var body: some View {
        RealityView { content, attachments in
            let signposter = StageSignpost.signposter
            let openState = signposter.beginInterval("SpaceOpen", id: signposter.makeSignpostID())
            defer { signposter.endInterval("SpaceOpen", openState) }
            content.add(rig.presentation)
            content.add(rig.controlAnchor)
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
                StageSpaceControls(onRecenter: recenter)
                    .environment(model)
            }
        }
        // Tap an element to select it in the control panel.
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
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
            // Use where the user is now: they may have walked since the last placement.
            pose = head.currentPose(fallbackYaw: pose.yaw) ?? pose
            place()
        }
        .task {
            // Additive beams (R-06); until then they are alpha-blended.
            await rig.renderer.prepareBeamMaterials()
            await head.run()
            // The space opens with the model placed from the space origin
            // (the floor under the user). Once head tracking reports a pose,
            // put the table model in front of where the user actually looks.
            // Walk mode keeps the original placement.
            if model.displayScale.isOnTable, let p = await head.firstPose(fallbackYaw: pose.yaw) {
                pose = p
                place()
            }
            await keepControlNearUser()
        }
        .onDisappear {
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
        rig.place(StagePresentation.placement(for: model.displayScale, pose: pose, pivot: rig.pivot(),
                                              footprint: rig.rigFootprint()))
    }

    /// Puts the model in front of the user again (the space origin if head
    /// tracking is unavailable, e.g. in the simulator).
    private func recenter() {
        pose = head.currentPose(fallbackYaw: pose.yaw) ?? .origin
        place()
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
}

// MARK: - Control inside the space

/// Scale, recenter and exit, floating in the 3D space.
struct StageSpaceControls: View {
    @Environment(StageViewModel.self) private var model
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    let onRecenter: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 12) {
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
