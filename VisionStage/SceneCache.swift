//
//  SceneCache.swift
//  VisionStage
//

import Foundation
import RealityKit
import UIKit
import os

// MARK: - Timing markers

/// Signposts for the device test (docs/DEVICE_TEST.md, 4.1). They appear in
/// Instruments under Points of Interest, subsystem `WeProds.VisionStage`:
/// - `SpaceOpen`: the RealityView's make closure, through the first sync.
/// - `SceneSync`: one `SceneCache.sync`.
/// - `ModelBuild`: building one element's entity (inside a sync).
/// - `ApplyScale`: regrowing hit boxes and the selection for a new scale.
enum StageSignpost {
    static let signposter = OSSignposter(subsystem: "WeProds.VisionStage", category: .pointsOfInterest)
}

// MARK: - Scene cache

/// Keeps one entity per stage element and only rebuilds an element's model
/// when something that changes its geometry changes (moving it just updates
/// the transform), so big rigs stay smooth while you edit them.
@MainActor
final class SceneCache {
    /// Holds the display scale and the placement (P0-12). Add this, not
    /// `root`, to the RealityView content.
    let presentation = Entity()
    /// Element space: real metres, whatever the display scale. Drags and
    /// taps are converted to this space.
    let root = Entity()
    /// Parent of the in-space control panel. Added to the content next to
    /// `presentation` (not under it) so the panel is never scaled.
    let controlAnchor = Entity()
    private var entries: [UUID: Entry] = [:]

    private struct Entry {
        var signature: String
        var entity: Entity
        /// Box the selection highlight goes around, in the entity's space.
        var selectionBounds: BoundingBox
        /// The builder's hit boxes, so the collision can be regrown when
        /// the display scale changes.
        var hit: StageEntityBuilder.HitShape
        /// The element's position in the model at the last sync, where a
        /// cancelled drag puts the entity back.
        var modelPosition: SIMD3<Float>
    }

    /// Real-world metres per model metre (the presentation's scale).
    private(set) var displayScale: Float = 1
    /// The last placement given to `place`.
    private(set) var placement: StagePresentation.Placement?

    // Selection: one label and one highlight, moved onto the selected
    // element's container so they follow it (drags included).
    private let selectionAnchor = Entity()
    private let labelPivot = Entity()
    private var labelText: String?
    private weak var highlightedEntity: Entity?
    /// Display scale the current highlight was built for.
    private var highlightScale: Float = 0
    private var selectedID: UUID?

    /// The element being dragged, if any. Kept here (not in SwiftUI state or
    /// the model) so a drag doesn't re-render the panel on every frame.
    struct Drag {
        let id: UUID
        /// The element's position when the drag started (root space).
        let startPosition: SIMD3<Float>
        /// Where the pinch started (root space).
        let startPinch: SIMD3<Float>
        /// Where the entity is now (root space).
        var position: SIMD3<Float>
    }
    private(set) var drag: Drag?

    /// Grid the drag snaps to, in meters.
    static let dragSnap: Float = 0.1

    func elementID(for entity: Entity) -> UUID? {
        var e: Entity? = entity
        while let current = e {
            if current.name.hasPrefix("stage_"), let id = UUID(uuidString: String(current.name.dropFirst(6))) {
                return id
            }
            e = current.parent
        }
        return nil
    }

    init() {
        presentation.name = "presentation"
        presentation.addChild(root)
        controlAnchor.name = "controls"
        selectionAnchor.name = "selection"
        labelPivot.components.set(BillboardComponent())
        selectionAnchor.addChild(labelPivot)
    }

    func sync(with elements: [StageElement], selectedID: UUID?) {
        let signposter = StageSignpost.signposter
        let syncState = signposter.beginInterval("SceneSync", id: signposter.makeSignpostID(),
                                                 "\(elements.count) elements")
        defer { signposter.endInterval("SceneSync", syncState) }
        let visible = elements.filter(\.isActive)
        let ids = Set(visible.map(\.id))
        for (id, entry) in entries where !ids.contains(id) {
            entry.entity.removeFromParent()
            entries[id] = nil
        }
        for element in visible {
            let sig = signature(of: element)
            let entity: Entity
            if let entry = entries[element.id], entry.signature == sig {
                entity = entry.entity
            } else {
                entries[element.id]?.entity.removeFromParent()
                let buildState = signposter.beginInterval("ModelBuild", id: signposter.makeSignpostID(),
                                                          "\(element.productID ?? element.type.rawValue, privacy: .public)")
                let built = StageEntityBuilder.build(element)
                signposter.endInterval("ModelBuild", buildState)
                entity = built.entity
                let bounds = StageEntityBuilder.selectionBounds(for: element, container: entity)
                root.addChild(entity)
                let entry = Entry(signature: sig, entity: entity, selectionBounds: bounds,
                                  hit: built.hit, modelPosition: element.position)
                entries[element.id] = entry
                if displayScale != 1 { applyHitSize(entry) }
            }
            entries[element.id]?.modelPosition = element.position
            // The dragged entity is moved directly; don't snap it back to the
            // model's (stale) position if something else changes mid-drag.
            if let drag, drag.id == element.id {
                entity.position = drag.position
            } else {
                entity.position = element.position
            }
            entity.orientation = simd_quatf(angle: element.rotation * .pi / 180, axis: [0, 1, 0])
        }
        updateSelection(selectedID.flatMap { id in visible.first { $0.id == id } })
    }

    // MARK: Placement and display scale

    /// Places and scales the rig (see `StagePresentation.placement`), and
    /// moves the control panel. Cancels a drag in progress, since the space
    /// under the user's fingers just moved.
    func place(_ placement: StagePresentation.Placement) {
        cancelDrag()
        self.placement = placement
        presentation.position = placement.position
        presentation.orientation = StagePresentation.rotation(yaw: placement.yaw)
        presentation.scale = SIMD3(repeating: placement.scale)
        root.position = placement.rootOffset
        controlAnchor.position = placement.controlPosition
        controlAnchor.orientation = placement.controlOrientation
        setDisplayScale(placement.scale)
    }

    /// The rig's footprint in root space: the X/Z extent of every element's
    /// selection box (the physical objects, without beams), as placed now.
    /// Nil when there are no elements.
    func rigFootprint() -> StagePresentation.Footprint? {
        var corners: [SIMD2<Float>] = []
        for entry in entries.values {
            let b = entry.selectionBounds
            for x in [b.min.x, b.max.x] {
                for z in [b.min.z, b.max.z] {
                    let p = entry.entity.convert(position: [x, 0, z], to: root)
                    corners.append([p.x, p.z])
                }
            }
        }
        return StagePresentation.Footprint(points: corners)
    }

    /// Keeps hit targets, the selection outline and the label at their
    /// minimum real-world size for `scale`. Runs right away (not on the next
    /// `sync`), and does nothing if the scale is unchanged.
    func setDisplayScale(_ scale: Float) {
        guard scale > 0, scale != displayScale else { return }
        let signposter = StageSignpost.signposter
        let state = signposter.beginInterval("ApplyScale", id: signposter.makeSignpostID(), "1:\(Int((1 / scale).rounded()))")
        defer { signposter.endInterval("ApplyScale", state) }
        displayScale = scale
        presentation.scale = SIMD3(repeating: scale)
        for entry in entries.values {
            applyHitSize(entry)
        }
        if let selectedID, let entry = entries[selectedID] {
            layoutSelection(on: entry)
        }
    }

    /// Regrows the entry's collision for the display scale (see
    /// `StageEntityBuilder.HitShape.minSize(at:)`).
    private func applyHitSize(_ entry: Entry) {
        entry.entity.components.set(entry.hit.collision(at: displayScale))
    }

    // MARK: Selection

    /// Label font size and highlight edge thickness, in meters.
    static let labelFontSize: CGFloat = 0.1
    static let highlightThickness: Float = 0.02
    private static let highlightMargin: Float = 0.04

    /// Gap between the top of the selected object and the label's centre, in
    /// metres at 1:1 (it grows with the label).
    private static let labelLift: Float = 0.15

    private func updateSelection(_ element: StageElement?) {
        guard let element, let entry = entries[element.id] else {
            selectionAnchor.removeFromParent()
            highlightedEntity = nil
            selectedID = nil
            return
        }
        selectedID = element.id
        if highlightedEntity !== entry.entity || highlightScale != displayScale {
            entry.entity.addChild(selectionAnchor)
            highlightedEntity = entry.entity
            layoutSelection(on: entry)
        }
        let text = element.name.isEmpty ? element.type.displayName : element.name
        if text != labelText {
            rebuildLabel(text)
            labelText = text
        }
    }

    /// Sizes the outline and the label for the current display scale, so
    /// they keep a readable real-world size (`StagePresentation` minimums).
    private func layoutSelection(on entry: Entry) {
        rebuildHighlight(around: entry.selectionBounds)
        highlightScale = displayScale
        let k = StagePresentation.labelScale(fontSize: Float(Self.labelFontSize), scale: displayScale)
        let b = entry.selectionBounds
        labelPivot.position = [b.center.x, b.max.y + Self.labelLift * k, b.center.z]
        // Relative to `root`, so element and container scales don't matter.
        labelPivot.setScale(SIMD3(repeating: k), relativeTo: root)
    }

    /// An outline box: 12 thin edges around `bounds`, at least
    /// `minRealStroke` thick in the real world.
    private func rebuildHighlight(around bounds: BoundingBox) {
        selectionAnchor.children.filter { $0 !== labelPivot }.forEach { $0.removeFromParent() }
        let s = displayScale
        let m = SIMD3<Float>(repeating: StagePresentation.modelLength(
            base: Self.highlightMargin, minReal: StagePresentation.minRealMargin, scale: s))
        let lo = bounds.min - m, hi = bounds.max + m
        let size = hi - lo, center = (lo + hi) / 2
        let t = StagePresentation.modelLength(
            base: Self.highlightThickness, minReal: StagePresentation.minRealStroke, scale: s)
        let material = UnlitMaterial(color: .systemYellow)
        for axis in 0..<3 {
            var edge = SIMD3<Float>(repeating: t)
            edge[axis] = size[axis] + t
            let mesh = MeshResource.generateBox(size: edge)
            let (a, b) = ((axis + 1) % 3, (axis + 2) % 3)
            for sa: Float in [-0.5, 0.5] {
                for sb: Float in [-0.5, 0.5] {
                    var p = center
                    p[a] += sa * size[a]
                    p[b] += sb * size[b]
                    let e = ModelEntity(mesh: mesh, materials: [material])
                    e.position = p
                    selectionAnchor.addChild(e)
                }
            }
        }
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
            materials: [UnlitMaterial(color: UIColor(white: 0, alpha: 0.6))]
        )
        labelPivot.addChild(backing)
        labelPivot.addChild(label)
    }

    // MARK: Dragging

    /// True if a drag of `id` that started at `startPinch` is in progress.
    func isDragging(_ id: UUID, startPinch: SIMD3<Float>) -> Bool {
        drag?.id == id && drag?.startPinch == startPinch
    }

    /// Starts a drag of `id` from `startPinch`, discarding any earlier drag
    /// (a safety net: the view also cancels when the gesture resets).
    func beginDrag(_ id: UUID, from position: SIMD3<Float>, startPinch: SIMD3<Float>) {
        cancelDrag()
        guard entries[id] != nil else { return }
        drag = Drag(id: id, startPosition: position, startPinch: startPinch, position: position)
    }

    /// Drops the current drag and puts its entity back at the element's
    /// current model position (which may have changed since the drag began).
    func cancelDrag() {
        guard let d = drag else { return }
        drag = nil
        if let position = entries[d.id]?.modelPosition {
            moveEntity(d.id, to: position)
        }
    }

    /// Moves the dragged entity to follow the pinch, without touching the model.
    func updateDrag(pinch: SIMD3<Float>) {
        guard var d = drag else { return }
        d.position = Self.dragTarget(start: d.startPosition, startPinch: d.startPinch, pinch: pinch)
        drag = d
        moveEntity(d.id, to: d.position)
    }

    /// Ends the drag and returns where the element ended up (root space).
    func endDrag() -> Drag? {
        defer { drag = nil }
        return drag
    }

    /// Moves an element's entity directly (root space), without a rebuild.
    func moveEntity(_ id: UUID, to position: SIMD3<Float>) {
        entries[id]?.entity.position = position
    }

    /// The element's start position moved by the pinch's X/Z offset, snapped
    /// to `dragSnap`. The offset is snapped (not the result) so an element
    /// that sits off the grid doesn't hop when the drag starts. Height is kept.
    static func dragTarget(start: SIMD3<Float>, startPinch: SIMD3<Float>, pinch: SIMD3<Float>) -> SIMD3<Float> {
        let snap = { (v: Float) in (v / dragSnap).rounded() * dragSnap }
        return [start.x + snap(pinch.x - startPinch.x), start.y, start.z + snap(pinch.z - startPinch.z)]
    }

    private func signature(of e: StageElement) -> String {
        // Everything the builder reads except position/rotation (set on the
        // transform) and name (shown by the selection label). Type counts even
        // for catalog products: the builder branches on it. `spec` gives the
        // resolved hung state, which depends on height for `.auto`.
        let spec = StageEntityBuilder.spec(for: e)
        return "\(e.productID ?? "-")|\(e.type.rawValue)|\(e.mounting.rawValue)|\(spec.elevated)|\(e.scale)|\(e.color.rawValue)|\(e.quantity)"
    }
}
