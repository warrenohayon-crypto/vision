import Foundation
import RealityKit
import VisionStageCore

/// Presentation overlays (card P3-02): what a client presentation shows differently from the
/// document, without editing it.
///
/// - ``setVisibilityOverrides(_:)`` shows or hides nodes, layers and classes over the document's own
///   flags (a presentation view's layer visibility, then the active option layouts). Like live DMX,
///   it never touches the document, so switching options adds no undo step and cannot dirty a file.
/// - ``setBeamIntensity(_:)`` turns every beam up or down ("dark venue").
extension DocumentRenderer {
    /// Shows the document with `overrides` on top of its visibility flags (``VisibilityOverrides/none``
    /// for the document as it is). Re-enables every node entity, redraws the batched curves and all beams once.
    public func setVisibilityOverrides(_ overrides: VisibilityOverrides) {
        guard overrides != visibilityOverrides else { return }
        visibilityOverrides = overrides
        guard isLoaded, let doc = document else { return }
        for (id, r) in records {
            if let node = doc.node(id) { r.entity.isEnabled = isLocallyVisible(node, in: doc) }
        }
        // Batched curves have no entity: redraw each one (after the entities above, so a nested
        // curve sees its parent's new state), then rebuild the chunks that changed.
        if !curveNodes.isEmpty {
            for id in Array(curveNodes.keys) { refreshCurve(id, in: doc) }
            commitCurves()
        }
        beamsAllDirty = true
        flushBeams()
    }

    /// The overrides currently shown.
    public var currentVisibilityOverrides: VisibilityOverrides { visibilityOverrides }

    /// Multiplies every beam's strength by `intensity` (1 = as designed; clamped to 0…4).
    public func setBeamIntensity(_ intensity: Float) {
        beamLayer.intensity = min(max(intensity, 0), 4)
    }

    /// The current beam strength multiplier.
    public var beamIntensity: Float { beamLayer.intensity }
}
