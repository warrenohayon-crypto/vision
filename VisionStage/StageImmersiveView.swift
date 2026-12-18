//
//  StageImmersiveView.swift
//  VisionStage
//

import SwiftUI
import RealityKit
import ARKit
import QuartzCore
import UIKit

// MARK: - 3D Immersive View

struct StageImmersiveView: View {
    @EnvironmentObject var model: StageViewModel
    /// Built once for the life of the view (not on every view init).
    @StateObject private var space = SpaceObjects()
    private var scene: SceneCache { space.scene }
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
            content.add(scene.presentation)
            content.add(scene.controlAnchor)
            scene.root.addChild(FloorGrid.make())
            if let panel = attachments.entity(for: Self.controlsID) {
                // Faces the user through `controlAnchor`'s orientation (a real
                // transform, so taps land where the panel is drawn).
                scene.controlAnchor.addChild(panel)
            }
            // Sync first, so `place` knows the rig's footprint.
            scene.sync(with: model.elements, selectedID: model.selectedID)
            place()
        } update: { _, _ in
            scene.sync(with: model.elements, selectedID: model.selectedID)
        } attachments: {
            Attachment(id: Self.controlsID) {
                StageSpaceControls(onRecenter: recenter)
                    .environmentObject(model)
            }
        }
        // Tap an element to select it in the control panel.
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
            if let id = scene.elementID(for: value.entity) {
                model.selectedID = id
            }
        })
        // Drag an element across the floor. The entity follows the pinch by
        // the X/Z offset from where the pinch started (so an off-center grab
        // doesn't jump), and the model is written once, on release.
        // Root space is real metres at every display scale.
        .gesture(DragGesture().targetedToAnyEntity()
            .updating($isDragGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard let id = scene.elementID(for: value.entity) else { return }
                let start = value.convert(value.startLocation3D, from: .local, to: scene.root)
                if !scene.isDragging(id, startPinch: start) {
                    // Locked elements (roofs, decks, tents) can be selected but not moved.
                    guard let element = model.elements.first(where: { $0.id == id }),
                          !element.isLocked else { scene.cancelDrag(); return }
                    scene.beginDrag(id, from: element.position, startPinch: start)
                }
                scene.updateDrag(pinch: value.convert(value.location3D, from: .local, to: scene.root))
            }
            .onEnded { _ in
                guard let drag = scene.endDrag(),
                      var element = model.elements.first(where: { $0.id == drag.id }) else { return }
                element.position.x = drag.position.x
                element.position.z = drag.position.z
                model.updateElement(element)
            })
        .onChange(of: isDragGestureActive) { _, active in
            // A cancelled gesture never reaches onEnded: put the entity back
            // at its model position. Wait one main-actor turn first, so a
            // normal end's onEnded runs whatever order SwiftUI uses, and
            // cancel only if that same drag is still in progress.
            guard !active, let pending = scene.drag else { return }
            Task { @MainActor in
                if scene.isDragging(pending.id, startPinch: pending.startPinch) {
                    scene.cancelDrag()
                }
            }
        }
        .onChange(of: model.displayScale) {
            // Use where the user is now: they may have walked since the last placement.
            pose = head.currentPose(fallbackYaw: pose.yaw) ?? pose
            place()
        }
        .task {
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
        .onDisappear { head.stop() }
    }

    /// Places the rig for the current scale mode around `pose`.
    private func place() {
        let pivot = StagePresentation.pivot(of: model.elements.filter(\.isActive).map(\.position))
        scene.place(StagePresentation.placement(for: model.displayScale, pose: pose, pivot: pivot,
                                                footprint: scene.rigFootprint()))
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
            let control = scene.controlAnchor.position
            let gap = simd_distance(SIMD2(control.x, control.z), SIMD2(here.position.x, here.position.z))
            if gap > StagePresentation.controlFollowDistance {
                let mode = model.displayScale
                scene.controlAnchor.position = StagePresentation.controlPosition(
                    for: mode, pose: here, rig: scene.placement, footprint: scene.rigFootprint())
                scene.controlAnchor.orientation = StagePresentation.controlOrientation(for: mode, pose: here)
            }
        }
    }
}

/// The 3D view's long-lived objects (the scene and the ARKit session),
/// held by `@StateObject` so they're created once, not on each view init.
@MainActor
final class SpaceObjects: ObservableObject {
    let scene = SceneCache()
    let head = HeadTracker()
}

// MARK: - Control inside the space

/// Scale, recenter, show panel and exit, floating in the 3D space.
struct StageSpaceControls: View {
    @EnvironmentObject var model: StageViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    let onRecenter: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Picker("Échelle", selection: $model.displayScale) {
                ForEach(DisplayScale.allCases) { scale in
                    Text(scale.shortTitle)
                        .accessibilityLabel(scale.title)
                        .tag(scale)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 12) {
                Button("Recentrer", systemImage: "scope", action: onRecenter)
                // "main" is a single-instance Window: opening it when it is
                // already open just brings it forward.
                Button("Panneau", systemImage: "macwindow") {
                    openWindow(id: "main")
                }
                Button("Quitter", systemImage: "xmark.circle", role: .destructive) {
                    // Leave the panel behind, or the app has no UI left.
                    openWindow(id: "main")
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
