import Foundation
import VisionStageCore

/// Cue playback support (card L3-01). Playback draws through the same live-state path as DMX
/// input (``DocumentRenderer/setLiveStates(_:time:)``): no geometry is rebuilt, and only the
/// fixtures whose state changed since the last frame are redrawn.
extension DocumentRenderer {
    /// What a fixture shows without a look, as a look state: the designed beam's colour and full
    /// beam angle (intensity full). Cue fades use it so a fade to "unset" is continuous instead
    /// of snapping. Pan and tilt are left unset: the designed aim is the focus point, which has
    /// no pan/tilt value. Nil for nodes that draw no beam.
    public func designedLookState(of id: NodeID) -> FixtureLookState? {
        guard let hint = records[id]?.beams.first, hint.length > 0 else { return nil }
        let angle = Double(2 * atan(hint.radius / hint.length)) * 180 / .pi
        let c = hint.color
        return FixtureLookState(color: LookColor(red: Double(c.red), green: Double(c.green), blue: Double(c.blue)),
                                zoom: angle)
    }

    /// ``designedLookState(of:)`` for every fixture that draws a beam.
    public func designedLookStates() -> [NodeID: FixtureLookState] {
        var out: [NodeID: FixtureLookState] = [:]
        for id in records.keys { if let s = designedLookState(of: id) { out[id] = s } }
        return out
    }
}
