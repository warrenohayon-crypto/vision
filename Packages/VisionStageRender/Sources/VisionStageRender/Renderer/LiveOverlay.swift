import Foundation
import RealityKit
import simd
import VisionStageCore

/// Live DMX on top of the designed rig (card L2-01).
///
/// ``DocumentRenderer/setLiveStates(_:time:)`` takes one ``FixtureLiveState`` per driven fixture,
/// once per displayed frame, and redraws only the beams of fixtures whose state changed (or that
/// strobe). Nothing is rebuilt: a beam keeps its instance slot in the beam layer; pan, tilt and zoom
/// rewrite its matrix, and dimmer or colour move it to another colour bucket (F-10). The document and
/// the node entities are never touched, so live input adds no undo entries and cannot dirty a file.
///
/// **What moves.** Product models are one merged mesh per material, and GDTF geometry (with its
/// `Axis` parts) is not drawn yet, so there is no yoke or head entity to turn: live pan and tilt
/// turn the beam about the fixture's own axes (GDTF convention: pan about the fixture's Z, then tilt
/// about the yoke's X, both from the designed beam direction), and the body stays still. A fixture
/// with live pan or tilt ignores its focus point while live.
extension DocumentRenderer {
    /// Draws `states` over the design (fixtures not listed go back to their designed beams).
    /// `time` is any monotonic clock in seconds; it phases strobes.
    public func setLiveStates(_ states: [NodeID: FixtureLiveState], time: Double) {
        let previous = liveStates
        liveStates = states
        liveTime = time
        var dirty: [NodeID] = []
        for (id, s) in states where previous[id] != s || s.isAnimated { dirty.append(id) }
        for id in previous.keys where states[id] == nil { dirty.append(id) }
        statistics.lastLiveBeamNodes = dirty.count
        guard !dirty.isEmpty, options.beams == .simple, isLoaded else { return }
        var focusPositions: [NodeID: SIMD3<Float>] = [:]
        for id in dirty { updateBeams(id, focusPositions: &focusPositions) }
        beamLayer.commit()
    }

    /// Fixtures currently drawn with a live state.
    public var liveNodeCount: Int { liveStates.count }

    /// The beams drawn for a node, in model space (tests and diagnostics).
    public func drawnBeams(of id: NodeID) -> [BeamHint] { beamLayer.beams(of: id) }

    /// A designed beam (node frame) with a live state applied; nil when the fixture puts out no light.
    static func applyLive(_ s: FixtureLiveState, to hint: BeamHint, fixture: FixtureData?, time: Double) -> BeamHint? {
        let output = Float(s.output(at: time))
        guard output > 0.002 else { return nil }
        var b = hint
        if s.pan != nil || s.tilt != nil {
            let pan = Float((s.pan ?? 0) * .pi / 180) * (fixture?.invertPan == true ? -1 : 1)
            let tilt = Float((s.tilt ?? 0) * .pi / 180) * (fixture?.invertTilt == true ? -1 : 1)
            let qPan = simd_quatf(angle: pan, axis: [0, 0, 1])
            let q = qPan * simd_quatf(angle: tilt, axis: [1, 0, 0])
            b.direction = simd_normalize(q.act(hint.direction))
            // The lens stays on the pan axis; it does not swing with tilt (the head is not drawn moving).
            b.apex = qPan.act(hint.apex)
        }
        if let angle = s.beamAngle {
            let half = Float(min(max(angle, 0.5), 170) * .pi / 360)
            b.radius = b.length * tan(half)
        }
        if let c = s.color {
            b.color = RenderColor(red: Float(c.x), green: Float(c.y), blue: Float(c.z))
        }
        b.opacity = hint.opacity * output
        return b
    }
}
