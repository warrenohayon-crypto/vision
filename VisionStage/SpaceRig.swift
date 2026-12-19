//
//  SpaceRig.swift
//  VisionStage
//
//  The 3D space's entities around the document renderer (card F-08, replacing the Phase 0
//  `SceneCache`): the scaled presentation (P0-12), the in-space control's anchor, the selection
//  label (P0-10) and the drag state (P0-09). The document itself is drawn by VisionStageRender's
//  `DocumentRenderer`, which follows the active document's `DocumentStore`.
//
//  F-09: also used by the Mac and iPad window (`ViewportObjects`), unscaled and unplaced.
//  D5-01: a dragged fixture snaps onto truss chords (`TrussSnapper` in the core), with the
//  target span outlined and a guide line along the chord; it is reparented when the drag ends.
//

import CoreText
import Foundation
import RealityKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import os
import VisionStageCore
import VisionStageRender

// MARK: - Timing markers

/// Signposts for the device test (docs/DEVICE_TEST.md, 4.1). They appear in Instruments under
/// Points of Interest, subsystem `WeProds.VisionStage`:
/// - `SpaceOpen`: the RealityView's make closure, through the first document build.
/// - `ApplyScale`: regrowing hit boxes, the outline and the label for a new display scale.
/// The renderer adds `DocumentBuild` (a full build) and `DocumentUpdate` (one change applied),
/// which replace the Phase 0 `SceneSync` and `ModelBuild`.
enum StageSignpost {
    static let signposter = OSSignposter(subsystem: "WeProds.VisionStage", category: .pointsOfInterest)
}

// MARK: - Space rig

@MainActor
final class SpaceRig {
    /// Holds the display scale and the placement (P0-12). Add this to the RealityView content.
    let presentation = Entity()
    /// Stage space: real metres, Y up (RealityKit's axes), whatever the display scale. The floor
    /// grid and the renderer's root (model space, Z up) sit here.
    let stageRoot = Entity()
    /// Parent of the in-space control panel. Added to the content next to `presentation` (not
    /// under it) so the panel is never scaled.
    let controlAnchor = Entity()
    let renderer = DocumentRenderer()

    /// Real-world metres per model metre (the presentation's scale).
    private(set) var displayScale: Float = 1
    /// The last placement given to `place`.
    private(set) var placement: StagePresentation.Placement?

    private weak var editor: StageEditor?
    private var observers: [DocumentStore.ObserverToken] = []

    // Selection label: one billboard label, a child of the selected node's entity so it follows
    // drags. The renderer draws the outline.
    private let labelPivot = Entity()
    private var labelText: String?
    private var labelledID: NodeID?
    /// The outlines last given to the renderer (which draws them even while hidden): the
    /// selection, plus the truss a dragged fixture is snapped to.
    private var outlinedIDs: Set<NodeID> = []
    /// The truss the dragged fixture is snapped to, outlined while the drag lasts (D5-01).
    private var snapTargetID: NodeID?
    /// The guide along the snapped chord: a thin bar and a dot at the fixture's mounting point,
    /// in model space under the renderer's root. Built on first use; no collision or input.
    private var snapGuide: (root: Entity, line: Entity, dot: Entity)?

    init() {
        presentation.name = "presentation"
        stageRoot.name = "stage"
        presentation.addChild(stageRoot)
        stageRoot.addChild(renderer.root)
        controlAnchor.name = "controls"
        labelPivot.name = "label"
        labelPivot.components.set(BillboardComponent())
    }

    // MARK: Document

    /// Builds `editor`'s document and follows its changes and selection until ``detach()``.
    func attach(_ editor: StageEditor) {
        detach()
        self.editor = editor
        observers.append(renderer.attach(to: editor.store))
        // Registered after the renderer's, so it runs after the entities are updated.
        observers.append(editor.store.addChangeObserver { [weak self] _ in self?.refreshSelection() })
        editor.onSelectionChange = { [weak self] _ in self?.refreshSelection() }
        refreshSelection()
    }

    func detach() {
        guard let editor else { observers.removeAll(); return }
        for token in observers { editor.store.removeChangeObserver(token) }
        observers.removeAll()
        editor.onSelectionChange = nil
        self.editor = nil
        showSnap(nil)
        renderer.setSelection([])
        outlinedIDs = []
        labelledID = nil
        labelPivot.removeFromParent()
    }

    /// The scene node a tapped or dragged entity belongs to.
    func nodeID(for entity: Entity) -> NodeID? { renderer.nodeID(for: entity) }

    // MARK: Placement and display scale

    /// Places and scales the rig (see `StagePresentation.placement`), and moves the control panel.
    /// Cancels a drag in progress, since the space under the user's fingers just moved.
    func place(_ placement: StagePresentation.Placement) {
        cancelDrag()
        self.placement = placement
        presentation.position = placement.position
        presentation.orientation = StagePresentation.rotation(yaw: placement.yaw)
        presentation.scale = SIMD3(repeating: placement.scale)
        stageRoot.position = placement.rootOffset
        controlAnchor.position = placement.controlPosition
        controlAnchor.orientation = placement.controlOrientation
        setDisplayScale(placement.scale)
    }

    /// Keeps hit targets, the outline and the label at their minimum real-world size for `scale`.
    func setDisplayScale(_ scale: Float) {
        guard scale > 0, scale != displayScale else { return }
        let signposter = StageSignpost.signposter
        let state = signposter.beginInterval("ApplyScale", id: signposter.makeSignpostID(), "1:\(Int((1 / scale).rounded()))")
        defer { signposter.endInterval("ApplyScale", state) }
        displayScale = scale
        presentation.scale = SIMD3(repeating: scale)
        renderer.setDisplayScale(scale)
        layoutLabel()
    }

    /// The point of the rig that goes on the table (stage space): the middle of the visible
    /// nodes' positions, on the floor.
    func pivot() -> SIMD3<Float> {
        guard let doc = renderer.document else { return .zero }
        let world = doc.worldTransforms()
        let points = doc.visibleSceneNodeIDs().compactMap { world[$0]?.translation }.map(Self.stagePoint)
        return StagePresentation.pivot(of: points)
    }

    /// The rig's footprint in stage space: the X/Z extent of every visible node's selection box
    /// (the physical objects, without beams), as placed now. Nil when there is nothing to show.
    func rigFootprint() -> StagePresentation.Footprint? {
        guard let doc = renderer.document else { return nil }
        var corners: [SIMD2<Float>] = []
        for id in doc.visibleSceneNodeIDs() {
            guard let entity = renderer.entity(for: id), let b = renderer.selectionBounds(for: id), !b.isEmpty else { continue }
            for p in Self.corners(of: b) {
                let s = entity.convert(position: p, to: stageRoot)
                corners.append([s.x, s.z])
            }
        }
        return StagePresentation.Footprint(points: corners)
    }

    /// Model space (Z up) to stage space (Y up): the renderer root's −90° turn about X.
    static func stagePoint(_ p: SIMD3<Double>) -> SIMD3<Float> {
        SIMD3(Float(p.x), Float(p.z), Float(-p.y))
    }

    private static func corners(of b: BoundingBox) -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        for x in [b.min.x, b.max.x] { for y in [b.min.y, b.max.y] { for z in [b.min.z, b.max.z] { result.append([x, y, z]) } } }
        return result
    }

    // MARK: Selection

    /// Label font size, in metres at 1:1.
    static let labelFontSize: CGFloat = 0.1
    /// Gap between the top of the selected object and the label's centre, in metres at 1:1 (it
    /// grows with the label).
    private static let labelLift: Float = 0.15

    /// Draws the outline and moves the label to the editor's selection; called on every change.
    private func refreshSelection() {
        guard let editor else { return }
        let doc = editor.store.document
        let id = editor.selectedID.flatMap { doc.isInScene($0) ? $0 : nil }
        let outlined = Set([id, snapTargetID].compactMap { $0 })
        if outlined != outlinedIDs {
            renderer.setSelection(outlined)
            outlinedIDs = outlined
        }
        guard let id, let node = doc.node(id), let entity = renderer.entity(for: id) else {
            labelPivot.removeFromParent()
            labelledID = nil
            return
        }
        labelledID = id
        if labelPivot.parent !== entity { entity.addChild(labelPivot) }
        let text = node.name.isEmpty ? node.kind.tag.displayName : node.name
        if text != labelText {
            rebuildLabel(text)
            labelText = text
        }
        layoutLabel()
    }

    /// Puts the label above the selected object, facing the viewer at a readable size.
    private func layoutLabel() {
        guard let id = labelledID, let entity = renderer.entity(for: id) else { return }
        let k = StagePresentation.labelScale(fontSize: Float(Self.labelFontSize), scale: displayScale)
        var top: SIMD3<Float>
        if let b = renderer.selectionBounds(for: id), !b.isEmpty {
            let points = Self.corners(of: b).map { entity.convert(position: $0, to: stageRoot) }
            let lo = points.reduce(points[0], simd_min), hi = points.reduce(points[0], simd_max)
            top = [(lo.x + hi.x) / 2, hi.y, (lo.z + hi.z) / 2]
        } else {
            top = entity.convert(position: .zero, to: stageRoot)
        }
        top.y += Self.labelLift * k
        labelPivot.setPosition(top, relativeTo: stageRoot)
        labelPivot.setScale(SIMD3(repeating: k), relativeTo: stageRoot)
    }

    /// Centred white text on a dark backing; the parent faces the viewer.
    private func rebuildLabel(_ text: String) {
        labelPivot.children.removeAll()
        let label = ModelEntity(
            mesh: .generateText(text, extrusionDepth: 0.001,
                                font: .systemFont(ofSize: Self.labelFontSize, weight: .semibold),
                                alignment: .center),
            materials: [UnlitMaterial(color: .white)]
        )
        let b = label.visualBounds(relativeTo: nil)
        label.position = [-b.center.x, -b.center.y, 0.002]
        let pad: Float = 0.04
        let backing = ModelEntity(
            mesh: .generatePlane(width: b.extents.x + 2 * pad, height: b.extents.y + 2 * pad,
                                 cornerRadius: (b.extents.y + 2 * pad) / 2),
            materials: [UnlitMaterial(color: Material.Color(white: 0, alpha: 0.6))]  // UIColor or NSColor
        )
        labelPivot.addChild(backing)
        labelPivot.addChild(label)
    }

    // MARK: Dragging (P0-09, D5-01)

    /// The node being dragged. Each sample is applied to the store under `key`, so the drag is one
    /// undo step; the panel only catches up when it ends (see `StageEditor`).
    struct Drag {
        let id: NodeID
        /// The coalescing key of this drag (one per gesture).
        let key = UUID()
        /// The node's local transform when the drag started.
        let startTransform: StageTransform
        /// The parent's world transform (nil for a scene root).
        let parentWorld: StageTransform?
        /// Where the pinch started, in model space.
        let startPinch: SIMD3<Double>
        /// The transform last sent to the store.
        var last: StageTransform
        /// The frame the local transform is relative to (`world = parentFrame * local`).
        let parentFrame: StageTransform
        /// The node's world transform when the drag started.
        let startWorld: StageTransform
        /// The truss spans a dragged fixture can snap to, built once (nil for other nodes).
        let trussIndex: TrussSnapIndex?
        let mounting: TrussMounting
        /// Where the fixture is snapped now, if anywhere.
        var snap: TrussSnapResult?
        /// True once the fixture has been on a truss during this drag: only then does ending
        /// free of any truss take it off its truss parent (unsnap).
        var wasSnapped = false
        /// True once a sample has been processed.
        var hasSample = false
    }
    private(set) var drag: Drag?

    /// True if a drag of `id` that started at `startPinch` (model space) is in progress.
    func isDragging(_ id: NodeID, startPinch: SIMD3<Double>) -> Bool {
        drag?.id == id && drag?.startPinch == startPinch
    }

    /// Starts a drag of `id` from `startPinch` (model space), cancelling any earlier one (a safety
    /// net: the view also cancels when the gesture resets). Refuses locked nodes. Returns false
    /// when the node can't be dragged. For a fixture, the truss spans it can snap to are indexed
    /// here, once (D5-01).
    @discardableResult
    func beginDrag(_ id: NodeID, startPinch: SIMD3<Double>) -> Bool {
        cancelDrag()
        guard let editor, !editor.isMoveLocked(id) else { return false }
        let doc = editor.store.document
        guard let node = doc.node(id), let frame = doc.parentFrame(of: id) else { return false }
        let parentWorld = node.parent.nodeID.flatMap { doc.worldTransform(of: $0) }
        let startWorld = frame * node.transform
        var index: TrussSnapIndex?
        if node.kind.fixture != nil {
            let spans = TrussSnapIndex(document: doc, catalog: .bundled, excluding: Set(doc.subtreeIDs(of: id)))
            if spans.count > 0 { index = spans }
        }
        drag = Drag(id: id, startTransform: node.transform, parentWorld: parentWorld, startPinch: startPinch,
                    last: node.transform, parentFrame: frame, startWorld: startWorld, trussIndex: index,
                    mounting: TrussMounting.of(node, world: startWorld, catalog: .bundled))
        return true
    }

    /// Moves the dragged node by the pinch's X/Y offset from where it started (model space),
    /// snapped to 10 cm; the height is kept. A fixture near a truss chord snaps onto it instead:
    /// `probe` is what looks for the truss (default: where the full 3D pinch offset would put the
    /// fixture; at full size the view passes a ray from the head through the pinch), with
    /// `settings` (default: the headset's, for the current display scale).
    func updateDrag(pinch: SIMD3<Double>, probe: SnapProbe? = nil, settings: TrussSnapSettings? = nil) {
        guard var d = drag, let editor else { return }
        d.hasSample = true
        if let index = d.trussIndex {
            let probe = probe ?? .point(d.startWorld.translation + (pinch - d.startPinch))
            let settings = settings ?? .headset(displayScale: Double(displayScale))
            d.snap = TrussSnapper.snap(probe, in: index, mounting: d.mounting, fixtureWorld: d.startWorld,
                                       settings: settings, current: d.snap)
            if d.snap != nil { d.wasSnapped = true }
        }
        let target: StageTransform
        if let snap = d.snap {
            target = d.parentFrame.inverse * snap.worldTransform
        } else {
            let offset = TransformEditing.snappedDragOffset(from: d.startPinch, to: pinch)
            target = TransformEditing.moved(d.startTransform, by: offset, parentWorld: d.parentWorld)
        }
        drag = d
        showSnap(d.snap)
        guard target != d.last else { return }
        if editor.update(SetTransformsCommand.setTransform(target, of: d.id, actionName: String(localized: "Move")), interaction: d.key) {
            d.last = target
            drag = d
        }
    }

    /// Ends the drag: one undo step. A fixture snapped to a truss becomes its child (so moving the
    /// truss carries it); one dragged off its truss goes back to the top of the scene, where it is.
    func endDrag() {
        guard let d = drag else { return }
        drag = nil
        showSnap(nil)
        if let editor, d.hasSample, d.snap != nil || d.wasSnapped,
           let settle = TrussSnapper.settleCommand(for: d.id, snap: d.snap, in: editor.store.document,
                                                   actionName: String(localized: "Move")) {
            editor.update(settle, interaction: d.key)
        }
        editor?.endInteraction(d.key)
    }

    /// Drops the current drag and puts the node back where it was, without an undo step.
    func cancelDrag() {
        guard let d = drag else { return }
        drag = nil
        showSnap(nil)
        editor?.cancelInteraction(d.key)
    }

    // MARK: Snap feedback (D5-01)

    /// Thickness of the guide line, in real-world metres.
    private static let guideThickness: Float = 0.004

    /// Outlines the snapped truss and draws the guide along its chord, or hides both.
    private func showSnap(_ snap: TrussSnapResult?) {
        if snap?.trussID != snapTargetID {
            snapTargetID = snap?.trussID
            refreshSelection()
        }
        guard let snap else {
            snapGuide?.root.isEnabled = false
            return
        }
        let guide = snapGuide ?? makeSnapGuide()
        let a = SIMD3<Float>(snap.lineStart), b = SIMD3<Float>(snap.lineEnd)
        let length = simd_distance(a, b)
        guard length > 1e-4 else { guide.root.isEnabled = false; return }
        let t = max(Self.guideThickness, Self.guideThickness / max(displayScale, 1e-6))
        guide.line.position = (a + b) / 2
        guide.line.orientation = simd_quatf(from: [1, 0, 0], to: (b - a) / length)
        guide.line.scale = [length, t, t]
        guide.dot.position = SIMD3<Float>(snap.point)
        guide.dot.scale = SIMD3(repeating: 4 * t)
        guide.root.isEnabled = true
    }

    private func makeSnapGuide() -> (root: Entity, line: Entity, dot: Entity) {
        let root = Entity()
        root.name = "truss snap guide"
        let material = UnlitMaterial(color: Material.Color(red: 0.2, green: 0.85, blue: 1, alpha: 1))
        let line = ModelEntity(mesh: .generateBox(size: 1), materials: [material])
        let dot = ModelEntity(mesh: .generateSphere(radius: 0.5), materials: [material])
        root.addChild(line)
        root.addChild(dot)
        // Model space (Z up): a child of the renderer's root, which survives rebuilds.
        renderer.root.addChild(root)
        let guide = (root: root, line: line as Entity, dot: dot as Entity)
        snapGuide = guide
        return guide
    }
}
