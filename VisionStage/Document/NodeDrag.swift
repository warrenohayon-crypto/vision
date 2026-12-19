//
//  NodeDrag.swift
//  VisionStage
//
//  One 3D drag of a node (P0-09), with truss snapping for fixtures (D5-01) and rigging points
//  (chain hoists, DEMO-02: hook on top of the span, centred): what the drag knew
//  when it started, where each sample puts the node, and the command that settles the node's
//  parent when it ends. UI-free, so the headset's and the Mac/iPad viewport's drags (both in
//  `SpaceRig`) can be checked on a Mac.
//

import Foundation
import simd
import VisionStageCore

nonisolated struct NodeDrag {
    let id: NodeID
    /// The coalescing key of this drag (one per gesture): every sample and the settle command use
    /// it, so the drag is one undo step.
    let key = UUID()
    /// The node's local transform when the drag started.
    let startTransform: StageTransform
    /// The parent's world transform (nil for a scene root).
    let parentWorld: StageTransform?
    /// Where the pinch (or cursor) started, in model space.
    let startPinch: SIMD3<Double>
    /// The frame the local transform is relative to (`world = parentFrame * local`).
    let parentFrame: StageTransform
    /// The node's world transform when the drag started.
    let startWorld: StageTransform
    /// The truss spans a dragged fixture or rigging point can snap to, built once (nil for other
    /// nodes, or when there is no span).
    let trussIndex: TrussSnapIndex?
    let mounting: TrussMounting
    /// The transform last sent to the store.
    var last: StageTransform
    /// Where the fixture is snapped now, if anywhere.
    private(set) var snap: TrussSnapResult?
    /// True once the fixture has been on a truss during this drag, including a fixture that
    /// started on its parent truss: only then does ending free of any truss take it off its truss
    /// parent (unsnap).
    private(set) var wasSnapped = false
    /// True once a sample has been processed.
    private(set) var hasSample = false

    /// A drag of `id` starting at `startPinch` (model space); nil if the node is unknown. A fixture
    /// that sits on its parent truss (within `hold`'s release distance) starts held by it.
    init?(document doc: StageDocument, id: NodeID, startPinch: SIMD3<Double>, hold: TrussSnapSettings,
          catalog: ProductCatalog = .bundled) {
        guard let node = doc.node(id), let frame = doc.parentFrame(of: id) else { return nil }
        self.id = id
        startTransform = node.transform
        parentWorld = node.parent.nodeID.flatMap { doc.worldTransform(of: $0) }
        self.startPinch = startPinch
        parentFrame = frame
        startWorld = frame * node.transform
        last = node.transform
        mounting = TrussMounting.of(node, world: startWorld, catalog: catalog)
        var index: TrussSnapIndex?
        if node.kind.fixture != nil || TrussMounting.isRiggingPoint(node, catalog: catalog) {
            let spans = TrussSnapIndex(document: doc, catalog: catalog, excluding: Set(doc.subtreeIDs(of: id)))
            if spans.count > 0 { index = spans }
        }
        trussIndex = index
        if let index, case .node(let parentID) = node.parent, index.span(for: parentID) != nil {
            var seed = hold
            seed.captureDistance = hold.releaseDistance
            if let s = TrussSnapper.snap(.point(startWorld.translation), in: index, mounting: mounting, fixtureWorld: startWorld,
                                         settings: seed), s.trussID == parentID {
                snap = s
                wasSnapped = true
            }
        }
    }

    /// Where the node's origin would be with the pinch at `pinch` (the full 3D offset).
    func originPoint(pinch: SIMD3<Double>) -> SIMD3<Double> {
        startWorld.translation + (pinch - startPinch)
    }

    /// Processes one sample and returns the node's new local transform. A fixture near a truss
    /// chord snaps onto it; otherwise the node moves by the pinch's X/Y offset snapped to 10 cm,
    /// keeping its height. `rayOrigin` (model space) turns the probe into a ray from there through
    /// the node's origin point (the head at full size, the camera on Mac and iPad); without it the
    /// origin point itself is the probe.
    mutating func sample(pinch: SIMD3<Double>, rayOrigin: SIMD3<Double>? = nil, settings: TrussSnapSettings) -> StageTransform {
        hasSample = true
        if let index = trussIndex {
            let point = originPoint(pinch: pinch)
            var probe = SnapProbe.point(point)
            if let o = rayOrigin, simd_distance(o, point) > 1e-6 { probe = .ray(origin: o, direction: point - o) }
            snap = TrussSnapper.snap(probe, in: index, mounting: mounting, fixtureWorld: startWorld, settings: settings, current: snap)
            if snap != nil { wasSnapped = true }
        }
        if let snap { return parentFrame.inverse * snap.worldTransform }
        let offset = TransformEditing.snappedDragOffset(from: startPinch, to: pinch)
        return TransformEditing.moved(startTransform, by: offset, parentWorld: parentWorld)
    }

    /// The command to apply (under ``key``) when the drag ends: the snapped fixture becomes the
    /// truss's child, or one dragged off its truss goes back to the top of the scene. Nil when the
    /// parent stays.
    func settleCommand(in document: StageDocument, actionName: String) -> (any DocumentCommand)? {
        guard hasSample, snap != nil || wasSnapped else { return nil }
        return TrussSnapper.settleCommand(for: id, snap: snap, in: document, actionName: actionName)
    }
}
