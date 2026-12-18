//
//  OrbitCamera.swift
//  VisionStage
//
//  The windowed 3D view's camera on Mac and iPad (card F-09): it orbits a target point, pans and
//  zooms. Pure math (Foundation and simd), so it can be checked on a Mac.
//
//  Works in stage space: RealityKit's axes, Y up, metres (`SpaceRig.stageRoot`). The model's
//  (x, y, z) is stage (x, z, −y), so the default camera, on stage +Z looking toward −Z, looks
//  from the audience (model −Y) toward the back of the stage (model +Y).
//

import CoreGraphics
import Foundation
import simd

nonisolated struct OrbitCamera: Equatable {
    /// The point the camera looks at and orbits around (stage space).
    var target: SIMD3<Float>
    /// Rotation about +Y in radians. 0 puts the camera on the +Z side of the target.
    var yaw: Float
    /// Elevation above the horizon in radians, kept in `pitchRange`.
    var pitch: Float
    /// Distance from the target in metres, kept in `distanceRange`.
    var distance: Float

    /// Vertical field of view, in degrees.
    static let fieldOfView: Float = 50
    /// Just below the horizon up to just short of straight down (a plan-like view).
    static let pitchRange: ClosedRange<Float> = (-0.15)...(1.55)
    static let distanceRange: ClosedRange<Float> = 0.5...500
    /// Radians of orbit per point dragged.
    static let orbitSensitivity: Float = 0.008

    init(target: SIMD3<Float> = .zero, yaw: Float = 0, pitch: Float = 0.45, distance: Float = 25) {
        self.target = target
        self.yaw = yaw
        self.pitch = pitch.clamped(to: Self.pitchRange)
        self.distance = distance.clamped(to: Self.distanceRange)
    }

    // MARK: Pose

    /// Unit vector from the target to the camera.
    var offsetDirection: SIMD3<Float> {
        SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
    }

    var position: SIMD3<Float> { target + distance * offsetDirection }

    /// The camera's rotation: its −Z axis points at the target and its X axis stays level.
    var orientation: simd_quatf {
        simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: -pitch, axis: [1, 0, 0])
    }

    /// The camera's right, up and forward (toward the target) unit vectors.
    var right: SIMD3<Float> { orientation.act([1, 0, 0]) }
    var up: SIMD3<Float> { orientation.act([0, 1, 0]) }
    var forward: SIMD3<Float> { orientation.act([0, 0, -1]) }

    // MARK: Controls

    /// Orbits by a drag of `translation` points (screen axes: x right, y down). Dragging right
    /// turns the stage to the right; dragging down raises the camera.
    mutating func orbit(by translation: SIMD2<Float>) {
        yaw -= translation.x * Self.orbitSensitivity
        pitch = (pitch + translation.y * Self.orbitSensitivity).clamped(to: Self.pitchRange)
    }

    /// Metres in the target's plane covered by one point of a view `viewHeight` points tall.
    func metresPerPoint(viewHeight: Float) -> Float {
        guard viewHeight > 0 else { return 0 }
        return 2 * distance * tan(Self.fieldOfView * .pi / 360) / viewHeight
    }

    /// Pans by a drag of `translation` points (x right, y down) so the stage under the pointer
    /// follows it.
    mutating func pan(by translation: SIMD2<Float>, viewHeight: Float) {
        let k = metresPerPoint(viewHeight: viewHeight)
        target += (-translation.x * right + translation.y * up) * k
    }

    /// Zooms in by `factor` (> 1 moves closer, < 1 moves away).
    mutating func zoom(by factor: Float) {
        guard factor > 0, factor.isFinite else { return }
        distance = (distance / factor).clamped(to: Self.distanceRange)
    }

    // MARK: Framing and picking

    /// A camera that shows the whole box `min`…`max` (stage space) in a view of `aspect`
    /// (width / height), from `yaw` and `pitch`, as close as the box's corners allow (with a
    /// small margin).
    static func framing(min lo: SIMD3<Float>, max hi: SIMD3<Float>, aspect: Float,
                        yaw: Float = 0, pitch: Float = 0.45) -> OrbitCamera {
        var camera = OrbitCamera(target: (lo + hi) / 2, yaw: yaw, pitch: pitch)
        let tanV = tan(fieldOfView * .pi / 360) / margin
        let tanH = tanV * Swift.max(aspect, 0.1)
        // A corner c (from the target) is at depth d + c·forward; it fits when its offsets along
        // right and up are within the half-angles at that depth.
        var distance: Float = 1
        for x in [lo.x, hi.x] { for y in [lo.y, hi.y] { for z in [lo.z, hi.z] {
            let c = SIMD3(x, y, z) - camera.target
            let depth = simd_dot(c, camera.forward)
            distance = Swift.max(distance,
                                 abs(simd_dot(c, camera.right)) / tanH - depth,
                                 abs(simd_dot(c, camera.up)) / tanV - depth)
        } } }
        camera.distance = distance.clamped(to: distanceRange)
        return camera
    }

    /// How much of the view framing leaves around the box (1.1 = 10 %).
    private static let margin: Float = 1.1

    /// The ray (stage space) through `point` of a view of `size` points, origin top-left.
    func ray(through point: CGPoint, viewSize: CGSize) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let tanHalf = tan(Self.fieldOfView * .pi / 360)
        let aspect = Float(viewSize.width / viewSize.height)
        let ndcX = Float(point.x / viewSize.width) * 2 - 1
        let ndcY = 1 - Float(point.y / viewSize.height) * 2
        let local = SIMD3<Float>(ndcX * tanHalf * aspect, ndcY * tanHalf, -1)
        return (position, simd_normalize(orientation.act(local)))
    }
}

extension Comparable {
    nonisolated func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
