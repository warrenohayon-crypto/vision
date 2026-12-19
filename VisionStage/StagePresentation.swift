//
//  StagePresentation.swift
//  VisionStage
//
//  Where and how big the rig is shown in the 3D space. Pure maths (no
//  RealityKit), so it can be checked on a Mac.
//

import Foundation
import simd

// MARK: - Display scale

/// How big the rig is shown. Element coordinates always stay in real metres;
/// only the presentation entity above `SceneCache.root` is scaled.
enum DisplayScale: String, CaseIterable, Identifiable {
    case overview   // 1:50, the whole site on a table
    case tabletop   // 1:20, a scale model on a table (default)
    case walk       // 1:1, life size

    var id: String { rawValue }

    /// Real-world metres per model metre.
    var factor: Float {
        switch self {
        case .overview: return 1.0 / 50
        case .tabletop: return 1.0 / 20
        case .walk:     return 1
        }
    }

    /// Shown on the table (in front of the user) rather than around them.
    var isOnTable: Bool { self != .walk }

    var shortTitle: String {
        switch self {
        case .overview: return "1:50"
        case .tabletop: return "1:20"
        case .walk:     return "1:1"
        }
    }

    var title: String {
        switch self {
        case .overview: return String(localized: "Overview 1:50")
        case .tabletop: return String(localized: "Tabletop Model 1:20")
        case .walk:     return String(localized: "Full Size 1:1")
        }
    }
}

// MARK: - Placement

enum StagePresentation {
    /// Where the user stood and which way they faced when the model was last
    /// placed: a point on the floor and a rotation about the vertical axis.
    /// Space coordinates: the origin is on the floor under the user when the
    /// space opened, −Z is forward.
    struct Pose: Equatable {
        var position: SIMD3<Float>
        /// Radians about +Y. 0 faces −Z.
        var yaw: Float

        static let origin = Pose(position: .zero, yaw: 0)
    }

    /// Transform of the presentation entity (parent of `SceneCache.root`),
    /// plus the offset of `root` inside it, plus where the in-space control goes.
    struct Placement: Equatable {
        var position: SIMD3<Float>
        var yaw: Float
        var scale: Float
        /// `root.position`, in model metres (inside the scaled presentation).
        var rootOffset: SIMD3<Float>
        /// Position of the control panel, in space coordinates (not scaled).
        var controlPosition: SIMD3<Float>
        /// Orientation of the control panel: facing the user, leaning back.
        var controlOrientation: simd_quatf
    }

    /// Table modes: the rig's centre sits this far in front of the user...
    static let tableDistance: Float = 1.0
    /// ...with the rig's floor at this height (a normal table).
    static let tableHeight: Float = 0.8
    /// Control panel, relative to the pose: between the user and the table,
    /// a little below the table top so it doesn't hide the model.
    static let tableControlOffset: SIMD3<Float> = [0, 0.7, -0.4]
    /// Control panel in walk mode: in front of the user at about waist height.
    static let walkControlOffset: SIMD3<Float> = [0, 1.0, -0.7]
    /// The control moves back in front of the user when they are farther
    /// than this from it (metres, horizontal).
    static let controlFollowDistance: Float = 1.5
    /// The control leans back by this much (radians) so it faces up toward
    /// the user's eyes: more on the table, where it sits low.
    static let tableControlTilt: Float = 0.6
    static let walkControlTilt: Float = 0.3
    /// Table modes: the control's centre stays at least this far (real
    /// metres, horizontal) outside the model's footprint, so the tilted
    /// panel (about 12 cm deep seen from above) doesn't reach under it...
    static let controlClearance: Float = 0.15
    /// ...but never closer to the user than this. When the model is
    /// closer than that, the control slides sideways out of it instead, by
    /// at most `maxControlSideShift`.
    static let minControlDistance: Float = 0.2
    static let maxControlSideShift: Float = 0.8
    /// Sideways offset of the control when it goes beside the user.
    static let besideControlShift: Float = 0.35

    /// The rig's footprint on the floor: X/Z bounds in root (model) metres.
    struct Footprint: Equatable {
        var min: SIMD2<Float>
        var max: SIMD2<Float>

        /// The smallest footprint holding all `points` (X/Z), or nil if none.
        init?(points: [SIMD2<Float>]) {
            guard let first = points.first else { return nil }
            var lo = first, hi = first
            for p in points.dropFirst() {
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
            self.min = lo
            self.max = hi
        }

        func contains(_ p: SIMD2<Float>) -> Bool {
            all(min .<= p) && all(p .<= max)
        }

        /// Distance along the ray `origin + t * direction` (t ≥ 0) to where it
        /// enters the footprint; 0 if `origin` is inside, nil if it misses.
        func entry(from origin: SIMD2<Float>, direction: SIMD2<Float>) -> Float? {
            span(from: origin, direction: direction)?.enter
        }

        /// Distance along the ray to where it leaves the footprint, nil if it misses.
        func exit(from origin: SIMD2<Float>, direction: SIMD2<Float>) -> Float? {
            span(from: origin, direction: direction)?.exit
        }

        private func span(from origin: SIMD2<Float>, direction: SIMD2<Float>) -> (enter: Float, exit: Float)? {
            var t0: Float = 0, t1 = Float.infinity
            for i in 0..<2 {
                if abs(direction[i]) < 1e-9 {
                    if origin[i] < min[i] || origin[i] > max[i] { return nil }
                    continue
                }
                var a = (min[i] - origin[i]) / direction[i]
                var b = (max[i] - origin[i]) / direction[i]
                if a > b { swap(&a, &b) }
                t0 = Swift.max(t0, a)
                t1 = Swift.min(t1, b)
                if t0 > t1 { return nil }
            }
            return (t0, t1)
        }
    }

    static func rotation(yaw: Float) -> simd_quatf {
        simd_quatf(angle: yaw, axis: [0, 1, 0])
    }

    /// Yaw whose forward (−Z turned by the yaw) points along `forward` (XZ).
    /// Nil when `forward` is (nearly) vertical, e.g. looking straight down.
    static func yaw(facing forward: SIMD3<Float>) -> Float? {
        let flat = SIMD2<Float>(forward.x, forward.z)
        guard simd_length(flat) > 1e-3 else { return nil }
        return atan2(-forward.x, -forward.z)
    }

    /// The user's pose from the device (head) transform: the point on the
    /// floor under the head, and the horizontal direction the head faces.
    /// Keeps `fallbackYaw` when the user looks straight up or down.
    static func pose(fromDevice transform: simd_float4x4, fallbackYaw: Float) -> Pose {
        let p = transform.columns.3
        let forward = -SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        return Pose(position: [p.x, 0, p.z], yaw: yaw(facing: forward) ?? fallbackYaw)
    }

    /// The point of the rig that goes on the table: the middle of the
    /// elements' X/Z extent, on the floor. Uses element origins, which is
    /// close enough for framing and stays put while an element is dragged.
    static func pivot(of positions: [SIMD3<Float>]) -> SIMD3<Float> {
        guard let first = positions.first else { return .zero }
        var lo = first, hi = first
        for p in positions.dropFirst() {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        let mid = (lo + hi) / 2
        return [mid.x, 0, mid.z]
    }

    /// The control `offset` ahead of `pose`. In table modes, when `rig`
    /// (the model's placement) and its `footprint` are given, the control is
    /// pulled back toward the user so its centre stays `controlClearance`
    /// outside the model, and at least `minControlDistance` from the user
    /// (if the model is closer, it slides sideways out of it, or else goes
    /// beside the user, short of the model's edge).
    /// If the user stands inside the footprint, it keeps the default offset.
    static func controlPosition(for mode: DisplayScale, pose: Pose,
                                rig: Placement? = nil, footprint: Footprint? = nil) -> SIMD3<Float> {
        var offset = mode.isOnTable ? tableControlOffset : walkControlOffset
        if mode.isOnTable, let rig, let footprint, rig.scale > 0 {
            // Work in root space: the user's floor point and facing there.
            let turn = rotation(yaw: rig.yaw).inverse
            let user = turn.act(pose.position - rig.position) / rig.scale - rig.rootOffset
            let ahead = turn.act(rotation(yaw: pose.yaw).act([0, 0, -1]))
            let origin = SIMD2(user.x, user.z), direction = simd_normalize(SIMD2(ahead.x, ahead.z))
            let pad = SIMD2<Float>(repeating: controlClearance / rig.scale)
            var grown = footprint
            grown.min -= pad
            grown.max += pad
            // Only when the user faces the model: otherwise the default spot is clear.
            if !footprint.contains(origin), footprint.entry(from: origin, direction: direction) != nil,
               let t = grown.entry(from: origin, direction: direction) {
                let room = t * rig.scale   // real metres before the padded edge
                if room >= minControlDistance {
                    offset.z = -Swift.min(-offset.z, room)
                } else {
                    // Too close to the model to fit in front. Slide sideways out
                    // of the padded footprint if that is short; otherwise put the
                    // control beside the user, short of the model's edge.
                    let spot = origin + direction * (minControlDistance / rig.scale)
                    let right = SIMD2(-direction.y, direction.x)   // the user's right (+X), in root space
                    let shifts = [Float(1), -1].compactMap { side -> (side: Float, shift: Float)? in
                        guard grown.contains(spot), let t = grown.exit(from: spot, direction: right * side) else { return nil }
                        return (side, t * rig.scale)
                    }
                    let best = shifts.min { $0.shift < $1.shift }
                    if let best, best.shift <= maxControlSideShift {
                        offset.z = -minControlDistance
                        offset.x = best.side * best.shift
                    } else {
                        offset.z = -Swift.max(0, room)
                        offset.x = (best?.side ?? 1) * besideControlShift
                    }
                }
            }
        }
        return pose.position + rotation(yaw: pose.yaw).act(offset)
    }

    /// The panel's front (+Z) faces back toward the pose, tilted upward.
    static func controlOrientation(for mode: DisplayScale, pose: Pose) -> simd_quatf {
        let tilt = mode.isOnTable ? tableControlTilt : walkControlTilt
        return rotation(yaw: pose.yaw) * simd_quatf(angle: -tilt, axis: [1, 0, 0])
    }

    /// Table modes: the pivot lands `tableDistance` in front of the pose, at
    /// `tableHeight`, scaled. Walk mode: life size, with the rig's own origin
    /// on the pose (at the space origin, that is the placement before P0-12).
    /// `footprint` (root space) keeps the control out of the table model.
    static func placement(for mode: DisplayScale, pose: Pose, pivot: SIMD3<Float>,
                          footprint: Footprint? = nil) -> Placement {
        let controlTurn = controlOrientation(for: mode, pose: pose)
        guard mode.isOnTable else {
            return Placement(position: [pose.position.x, 0, pose.position.z], yaw: pose.yaw,
                             scale: 1, rootOffset: .zero,
                             controlPosition: controlPosition(for: mode, pose: pose),
                             controlOrientation: controlTurn)
        }
        var target = pose.position + rotation(yaw: pose.yaw).act([0, 0, -tableDistance])
        target.y = tableHeight
        var placement = Placement(position: target, yaw: pose.yaw, scale: mode.factor,
                                  rootOffset: [-pivot.x, 0, -pivot.z],
                                  controlPosition: .zero, controlOrientation: controlTurn)
        placement.controlPosition = controlPosition(for: mode, pose: pose, rig: placement, footprint: footprint)
        return placement
    }

    /// Where a point given in root (model) space ends up in the space.
    static func spacePoint(_ p: SIMD3<Float>, placement: Placement) -> SIMD3<Float> {
        placement.position + rotation(yaw: placement.yaw).act((p + placement.rootOffset) * placement.scale)
    }

    // MARK: Real-world minimum sizes

    /// Smallest hit target, in real metres (about 3 cm).
    static let minRealHitSize: Float = 0.03
    /// Smallest label font size, in real metres.
    static let minRealLabelFont: Float = 0.03
    /// Smallest highlight edge thickness, and margin around the object, in real metres.
    static let minRealStroke: Float = 0.003
    static let minRealMargin: Float = 0.004

    /// Smallest hit box side in root (model) metres at `scale`, given the
    /// builder's own minimum (also in model metres).
    static func minHitSize(builderMinimum: Float, scale: Float) -> Float {
        max(builderMinimum, minRealHitSize / scale)
    }

    /// Scale of the label relative to `root`, so that its font is `fontSize`
    /// real metres at 1:1 and never smaller than `minRealLabelFont`.
    static func labelScale(fontSize: Float, scale: Float) -> Float {
        max(1, minRealLabelFont / (fontSize * scale))
    }

    /// A length in model metres that is `base` at 1:1 and at least
    /// `minReal` real metres at any scale.
    static func modelLength(base: Float, minReal: Float, scale: Float) -> Float {
        max(base, minReal / scale)
    }
}
