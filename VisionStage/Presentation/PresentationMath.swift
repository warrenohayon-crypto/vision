//
//  PresentationMath.swift
//  VisionStage
//
//  Client presentation (card P3-02): how a saved view (`PresentationViewpoint`, model space) turns
//  into a camera on Mac and iPad or a model placement on Vision Pro, how the current view is
//  captured, and how transitions between views are interpolated. Pure maths (Foundation, simd and
//  VisionStageCore), checked on a Mac by AppLogicTests.
//
//  Spaces: a view's eye and target are model space (metres, Z up). The Mac/iPad `OrbitCamera` and
//  the headset's `StagePresentation.Placement` work in stage space (Y up): model (x, y, z) is stage
//  (x, z, −y), the renderer root's −90° turn about X.
//
//  Vision Pro readings of a view:
//  - Full size (1:1): an audience position. The model is placed so the viewer's floor point is
//    under the eye and the viewer faces the target. An eye at standing height keeps the model's
//    floor on the real floor; a higher eye (a VIP platform, a balcony) lowers the model so the
//    viewer's real eyes are at the view's eye.
//  - On the table (1:20, 1:50): the model's centre on the table is the target, and the model is
//    turned so the viewer, at the table's edge, looks at it from the eye's side.
//

import Foundation
import simd
import VisionStageCore

// MARK: - Scale modes

extension DisplayScale {
    init(_ scale: PresentationScale) {
        switch scale {
        case .overview: self = .overview
        case .tabletop: self = .tabletop
        case .fullSize: self = .walk
        }
    }

    var presentationScale: PresentationScale {
        switch self {
        case .overview: .overview
        case .tabletop: .tabletop
        case .walk: .fullSize
        }
    }
}

/// An eye and a target in model space: a view's camera without its name and settings.
nonisolated struct ViewpointPose: Equatable {
    var eye: SIMD3<Double>
    var target: SIMD3<Double>
}

enum ViewpointMath {
    // MARK: Spaces

    /// Model space (Z up) to stage space (Y up).
    static func stagePoint(_ p: SIMD3<Double>) -> SIMD3<Float> {
        SIMD3(Float(p.x), Float(p.z), Float(-p.y))
    }

    /// Stage space (Y up) to model space (Z up).
    static func modelPoint(_ s: SIMD3<Float>) -> SIMD3<Double> {
        SIMD3(Double(s.x), Double(-s.z), Double(s.y))
    }

    // MARK: Mac and iPad camera

    /// The orbit camera at the view's eye, looking at its target. A view looking more steeply
    /// down (or up) than the camera allows keeps its target and distance, at the camera's limit.
    static func camera(for pose: ViewpointPose) -> OrbitCamera {
        let target = stagePoint(pose.target)
        let offset = stagePoint(pose.eye) - target
        let distance = simd_length(offset)
        guard distance > 1e-6 else { return OrbitCamera(target: target) }
        let pitch = asin(max(-1, min(1, offset.y / distance)))
        let yaw = (abs(offset.x) < 1e-9 && abs(offset.z) < 1e-9) ? 0 : atan2(offset.x, offset.z)
        return OrbitCamera(target: target, yaw: yaw, pitch: pitch, distance: distance)
    }

    /// The view an orbit camera shows (its eye and target, model space).
    static func pose(of camera: OrbitCamera) -> ViewpointPose {
        ViewpointPose(eye: modelPoint(camera.position), target: modelPoint(camera.target))
    }

    // MARK: Headset placement

    /// Where the model goes for `pose` at `scale`, for a viewer standing at `viewer` (their floor
    /// point and facing). `footprint` (root space) keeps the control panel out of a table model.
    static func placement(for pose: ViewpointPose, scale: DisplayScale, viewer: StagePresentation.Pose,
                                      footprint: StagePresentation.Footprint? = nil) -> StagePresentation.Placement {
        let eye = stagePoint(pose.eye), target = stagePoint(pose.target)
        let controlTurn = StagePresentation.controlOrientation(for: scale, pose: viewer)
        if !scale.isOnTable {
            // The eye's floor point under the viewer, the view's direction along the viewer's.
            let direction = target - eye
            let viewYaw = StagePresentation.yaw(facing: direction) ?? 0
            let yaw = wrapAngle(viewer.yaw - viewYaw)
            return StagePresentation.Placement(
                position: [viewer.position.x, 0, viewer.position.z], yaw: yaw, scale: 1,
                rootOffset: [-eye.x, -seatLift(eyeHeight: pose.eye.z), -eye.z],
                controlPosition: StagePresentation.controlPosition(for: scale, pose: viewer),
                controlOrientation: controlTurn)
        }
        // The usual table placement around the target, turned so the eye's side faces the viewer.
        var placement = StagePresentation.placement(for: scale, pose: viewer, pivot: [target.x, 0, target.z])
        let toEye = SIMD2(eye.x - target.x, eye.z - target.z)
        if simd_length(toEye) > 1e-6 {
            // Rotating the model by `yaw` must bring the target→eye direction (stage XZ) onto the
            // direction from the table back to the viewer, which is the viewer's +Z turned by their yaw.
            let eyeYaw = atan2(toEye.x, toEye.y)
            placement.yaw = wrapAngle(viewer.yaw - eyeYaw)
        }
        placement.controlPosition = StagePresentation.controlPosition(for: scale, pose: viewer, rig: placement, footprint: footprint)
        return placement
    }

    /// The view the headset shows now: the viewer's head (`head`, space coordinates) and the way
    /// it faces (`forward`), in model space, under `placement`. At full size the target is a few
    /// metres ahead at eye height; on the table it is the model point at the table's centre.
    static func capture(head: SIMD3<Float>, forward: SIMD3<Float>, placement: StagePresentation.Placement,
                                    scale: DisplayScale) -> ViewpointPose {
        let eyeStage = rootPoint(fromSpace: head, placement: placement)
        if scale.isOnTable {
            let centre = SIMD3<Float>(-placement.rootOffset.x, 0, -placement.rootOffset.z)
            var eye = modelPoint(eyeStage), target = modelPoint(centre)
            if simd_length(eye - target) < 1e-6 { eye = target + SIMD3(0, -10, 5) }
            return ViewpointPose(eye: eye, target: target)
        }
        // Full size: the horizontal facing, turned into the model.
        let turn = StagePresentation.rotation(yaw: placement.yaw).inverse
        var flat = turn.act(SIMD3(forward.x, 0, forward.z))
        if simd_length(flat) < 1e-6 { flat = turn.act([0, 0, -1]) }
        flat = simd_normalize(flat)
        let targetStage = eyeStage + flat * lookAhead
        return ViewpointPose(eye: modelPoint(eyeStage), target: modelPoint(targetStage))
    }

    /// A standing viewer's eye height (metres).
    static let standingEyeHeight: Double = 1.65

    /// How far a full-size view lowers the model so a raised eye (above about 2.4 m: a platform,
    /// a balcony) is at the viewer's real eyes. 0 for an eye at standing or seated height.
    static func seatLift(eyeHeight: Double) -> Float {
        eyeHeight > 2.4 ? Float(eyeHeight - standingEyeHeight) : 0
    }

    /// How far ahead of a full-size viewer a captured view's target is (metres).
    static let lookAhead: Float = 5

    /// A point in the space under `placement`, back in root (stage) coordinates.
    static func rootPoint(fromSpace p: SIMD3<Float>, placement: StagePresentation.Placement) -> SIMD3<Float> {
        guard placement.scale > 0 else { return p }
        let turn = StagePresentation.rotation(yaw: placement.yaw).inverse
        return turn.act(p - placement.position) / placement.scale - placement.rootOffset
    }

    /// The scale a view captured on the Mac or iPad is presented at on Vision Pro: an eye at a
    /// person's height (below 3 m) is an audience position (full size); anything higher is a
    /// bird's-eye view, shown as the tabletop model.
    static func suggestedScale(for pose: ViewpointPose) -> PresentationScale {
        pose.eye.z < 3 ? .fullSize : .tabletop
    }

    // MARK: A default view

    /// A view from the audience when nothing better is known: on the floor-plan centre line of
    /// `points` (model space), far enough back to see them all, at eye height.
    static func audienceView(of points: [SIMD3<Double>]) -> ViewpointPose {
        guard let first = points.first else {
            return ViewpointPose(eye: [0, -15, 1.7], target: [0, 0, 1.5])
        }
        var lo = first, hi = first
        for p in points.dropFirst() { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let centre = (lo + hi) / 2
        let width = max(hi.x - lo.x, hi.z - lo.z, 4)
        let target = SIMD3(centre.x, centre.y, max(1.5, centre.z))
        return ViewpointPose(eye: [centre.x, lo.y - max(8, width * 1.2), 1.7], target: target)
    }

    // MARK: Interpolation

    /// Smooth start and end (smoothstep), for `t` in 0…1 (clamped).
    static func ease(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// `angle` in −π…π.
    static func wrapAngle(_ angle: Float) -> Float {
        var a = fmod(angle + .pi, 2 * .pi)
        if a < 0 { a += 2 * .pi }
        return a - .pi
    }

    /// The shortest turn from `a` to `b` (radians, −π…π).
    static func shortestTurn(from a: Float, to b: Float) -> Float {
        wrapAngle(b - a)
    }

    static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

    /// Geometric (constant-ratio) blend of two positive values: zooms feel even.
    static func logLerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
        guard a > 0, b > 0 else { return lerp(a, b, t) }
        return exp(lerp(log(a), log(b), t))
    }

    /// The camera `t` (0…1, not eased) of the way from `a` to `b`: the target moves straight, the
    /// yaw takes the short way round, the distance zooms evenly.
    static func interpolate(_ a: OrbitCamera, _ b: OrbitCamera, t: Float) -> OrbitCamera {
        let t = min(max(t, 0), 1)
        var camera = a
        camera.target = a.target + (b.target - a.target) * t
        camera.yaw = a.yaw + shortestTurn(from: a.yaw, to: b.yaw) * t
        camera.pitch = lerp(a.pitch, b.pitch, t)
        camera.distance = logLerp(a.distance, b.distance, t)
        return camera
    }

    /// The table placement `t` (0…1) of the way from `a` to `b`. The model point at the table's
    /// centre slides, the model turns the short way, and the scale changes evenly.
    static func interpolate(_ a: StagePresentation.Placement, _ b: StagePresentation.Placement,
                                        t: Float) -> StagePresentation.Placement {
        let t = min(max(t, 0), 1)
        var p = b
        p.position = a.position + (b.position - a.position) * t
        p.yaw = a.yaw + shortestTurn(from: a.yaw, to: b.yaw) * t
        p.scale = logLerp(a.scale, b.scale, t)
        p.rootOffset = a.rootOffset + (b.rootOffset - a.rootOffset) * t
        p.controlPosition = a.controlPosition + (b.controlPosition - a.controlPosition) * t
        p.controlOrientation = simd_slerp(a.controlOrientation, b.controlOrientation, t)
        return p
    }

    // MARK: Transitions

    /// How a device moves from one view to the next.
    enum TransitionStyle: Equatable {
        /// Mac and iPad: the camera flies from view to view.
        case cameraTween
        /// Vision Pro on the table: the model turns, slides and rescales.
        case modelTween
        /// Vision Pro whenever full size is involved: fade out, move, fade in (moving the world
        /// around a standing viewer is uncomfortable).
        case fadeThrough
    }

    /// Where the presentation is shown.
    enum Platform: Equatable { case window, headset }

    static func transitionStyle(from: PresentationScale?, to: PresentationScale, on platform: Platform) -> TransitionStyle {
        guard platform == .headset else { return .cameraTween }
        guard let from else { return to.isOnTable ? .modelTween : .fadeThrough }
        return from.isOnTable && to.isOnTable ? .modelTween : .fadeThrough
    }

    /// The headset's style for a move, from what is on screen rather than which view it left: a
    /// tween only when a fully visible table model is shown (the first move from a full-size
    /// space, or a move that interrupted a fade, fades through instead).
    static func headsetStyle(requested: TransitionStyle, shownScale: Float?, opacity: Float) -> TransitionStyle {
        guard requested == .modelTween, let shownScale, shownScale < 0.5, opacity >= 0.999 else { return .fadeThrough }
        return .modelTween
    }

    /// Seconds for a transition: longer for a long camera flight, never sluggish.
    static func duration(for style: TransitionStyle, from a: OrbitCamera? = nil, to b: OrbitCamera? = nil) -> Double {
        switch style {
        case .fadeThrough: return fadeDuration * 2
        case .modelTween: return 1.2
        case .cameraTween:
            guard let a, let b else { return 1.2 }
            let travel = simd_distance(a.position, b.position) / max(min(a.distance, b.distance), 1)
            return min(2.2, max(0.8, 0.8 + Double(travel) * 0.25))
        }
    }

    /// Seconds to fade out (and again to fade in) in a fade-through.
    static let fadeDuration: Double = 0.35
}
