//
//  TransformEditing.swift
//  VisionStage
//
//  The transform edits the inspector and the 3D drag make (card F-08). Model space: metres,
//  Z up. Pure maths on VisionStageCore types, so it can be checked on a Mac.
//

import Foundation
import simd
import VisionStageCore

nonisolated enum TransformEditing {
    /// Grid the 3D drag snaps its offset to, in metres (P0-09).
    static let dragSnap = 0.1

    /// Rotation about the vertical (Z) axis in degrees, counter-clockwise seen from above, read
    /// from the node's local X axis. A 180° turn about X (a standing fixture) doesn't change it.
    static func yawDegrees(_ t: StageTransform) -> Double {
        let x = t.matrix.columns.0
        return atan2(x.y, x.x) * 180 / .pi
    }

    /// `t` turned about Z through its origin so that ``yawDegrees(_:)`` becomes `degrees`; any
    /// tilt, flip and scale are kept.
    static func withYaw(_ t: StageTransform, degrees: Double) -> StageTransform {
        let delta = (degrees - yawDegrees(t)) * .pi / 180
        let turn = simd_double4x4(simd_quatd(angle: delta, axis: SIMD3(0, 0, 1)))
        var m = turn * t.matrix
        m.columns.3 = t.matrix.columns.3
        return StageTransform(m)
    }

    /// The scale along the node's local X axis (1 for an unscaled node).
    static func uniformScale(_ t: StageTransform) -> Double {
        simd_length(SIMD3(t.matrix.columns.0.x, t.matrix.columns.0.y, t.matrix.columns.0.z))
    }

    /// `t` with each axis rescaled to length `scale` (positive), rotation and position kept.
    static func withUniformScale(_ t: StageTransform, _ scale: Double) -> StageTransform {
        guard scale > 0 else { return t }
        var m = t.matrix
        for i in 0..<3 {
            let c = SIMD3(m[i].x, m[i].y, m[i].z)
            let length = simd_length(c)
            guard length > 1e-12 else { continue }
            m[i] = SIMD4(c / length * scale, 0)
        }
        return StageTransform(m)
    }

    /// True when the node's local up axis points down in the world (the F-07 standing fixture).
    static func isUpsideDown(_ t: StageTransform) -> Bool {
        t.matrix.columns.2.z < 0
    }

    /// `t` turned 180° about its own X axis when needed so that ``isUpsideDown(_:)`` equals
    /// `upsideDown`; yaw and position are kept.
    static func withUpsideDown(_ t: StageTransform, _ upsideDown: Bool) -> StageTransform {
        guard isUpsideDown(t) != upsideDown else { return t }
        return StageTransform(t.matrix * simd_double4x4(simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0))))
    }

    /// `t` with its position set.
    static func withTranslation(_ t: StageTransform, _ p: SIMD3<Double>) -> StageTransform {
        var t = t
        t.translation = p
        return t
    }

    /// A drag offset (model space) snapped to ``dragSnap`` on X and Y, with no vertical part, so
    /// the height is kept. The offset is snapped (not the result), so an item that sits off the
    /// grid doesn't hop when the drag starts.
    static func snappedDragOffset(from start: SIMD3<Double>, to current: SIMD3<Double>) -> SIMD3<Double> {
        let snap = { (v: Double) in (v / dragSnap).rounded() * dragSnap }
        return SIMD3(snap(current.x - start.x), snap(current.y - start.y), 0)
    }

    /// The local transform that moves a node whose local transform was `start` by `offset` in
    /// model (world) space. `parentWorld` is the world transform of the node's parent (nil for a
    /// scene root, whose layer elevation is a pure translation).
    static func moved(_ start: StageTransform, by offset: SIMD3<Double>, parentWorld: StageTransform?) -> StageTransform {
        let local = parentWorld.map { $0.inverse.apply(toVector: offset) } ?? offset
        return withTranslation(start, start.translation + local)
    }
}
