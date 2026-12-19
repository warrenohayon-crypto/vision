//
//  ViewportObjects.swift
//  VisionStage
//
//  The document window's 3D scene on Mac and iPad (card F-09): the `SpaceRig` (the document
//  renderer, selection outline and label, as in the visionOS space) plus a camera and a light,
//  and what the plan view needs from the renderer (the corners of each object's box).
//

#if !os(visionOS)
import Combine
import Foundation
import RealityKit
import VisionStageCore
import VisionStageRender

@MainActor
final class ViewportObjects: ObservableObject {
    let rig = SpaceRig()
    /// What the RealityView shows: the rig, the camera and the light. Stage space is this
    /// entity's space (the rig is not scaled or moved here, unlike in the immersive space).
    let scene = Entity()
    private let cameraEntity = PerspectiveCamera()

    /// The 3D view's camera. Kept while the window switches between 3D and plan.
    var camera = OrbitCamera() {
        didSet { applyCamera() }
    }
    /// False until the camera has been framed on the document once.
    var hasFramedCamera = false
    /// The plan view's zoom and position per projection; missing until that view first fits the document.
    var plan: [PlanProjection: PlanViewTransform] = [:]

    private weak var editor: StageEditor?
    private var cornerCache: (revision: Int, corners: [NodeID: [SIMD3<Double>]])?

    init() {
        scene.name = "viewport"
        scene.addChild(rig.presentation)
        rig.stageRoot.addChild(FloorGrid.make())

        cameraEntity.name = "camera"
        cameraEntity.camera.fieldOfViewInDegrees = OrbitCamera.fieldOfView
        cameraEntity.camera.near = 0.05
        cameraEntity.camera.far = 2000
        scene.addChild(cameraEntity)

        // A windowed RealityView has no real-world lighting: a key light from the front, above.
        let key = DirectionalLight()
        key.name = "key light"
        key.light.intensity = 4000
        key.look(at: .zero, from: [6, 14, 10], relativeTo: nil)
        scene.addChild(key)
        let fill = DirectionalLight()
        fill.name = "fill light"
        fill.light.intensity = 1200
        fill.look(at: .zero, from: [-8, 6, -6], relativeTo: nil)
        scene.addChild(fill)

        applyCamera()
    }

    // MARK: Document

    /// Builds `editor`'s document and follows it (once per editor).
    func attach(_ editor: StageEditor) {
        guard self.editor !== editor else { return }
        self.editor = editor
        cornerCache = nil
        rig.attach(editor)
    }

    func detach() {
        rig.detach()
        editor = nil
        cornerCache = nil
    }

    // MARK: Camera

    private func applyCamera() {
        cameraEntity.position = camera.position
        cameraEntity.orientation = camera.orientation
    }

    /// Frames the whole document in a view of `aspect` (width / height), keeping the direction
    /// the camera looks from. Without content, frames the floor around the origin.
    func frameAll(aspect: Float) {
        let box = stageBounds() ?? (min: [-5, 0, -11], max: [5, 3, -1])
        let keepYaw = hasFramedCamera ? camera.yaw : 0
        let keepPitch = hasFramedCamera ? camera.pitch : 0.45
        camera = OrbitCamera.framing(min: box.min, max: box.max, aspect: aspect, yaw: keepYaw, pitch: keepPitch)
        hasFramedCamera = true
    }

    /// The scene node under `point` of a 3D view of `size` points, if any.
    func nodeID(at point: CGPoint, viewSize: CGSize) -> NodeID? {
        hit(at: point, viewSize: viewSize)?.id
    }

    /// The nearest scene node under `point` of a 3D view of `size` points, and its distance from
    /// the camera in metres.
    func hit(at point: CGPoint, viewSize: CGSize) -> (id: NodeID, distance: Float)? {
        guard let ray = camera.ray(through: point, viewSize: viewSize), let realityScene = scene.scene else { return nil }
        let hits = realityScene.raycast(origin: ray.origin, direction: ray.direction, length: 2000, query: .all)
        var nearest: (id: NodeID, distance: Float)?
        for hit in hits.sorted(by: { $0.distance < $1.distance }) {
            if let id = rig.nodeID(for: hit.entity) { nearest = (id, hit.distance); break }
        }
        // Merged 2D curves (PERF-02) have no collision of their own: pick them on the CPU, with
        // about 5 points of slack, and keep whichever is nearer. The rig is not scaled here, so
        // model-space distances are scene distances.
        let root = rig.renderer.root
        let origin = root.convert(position: ray.origin, from: nil), direction = root.convert(direction: ray.direction, from: nil)
        let slack = Float(OrbitCamera.fieldOfView) * .pi / 180 / max(Float(viewSize.height), 1) * 5
        if let curve = rig.renderer.pickCurve(rayOrigin: origin, direction: direction, tolerance: 0.005, angularTolerance: slack),
           curve.distance < (nearest?.distance ?? .infinity) {
            nearest = (curve.id, curve.distance)
        }
        return nearest
    }

    // MARK: Object drag (D5-01)

    /// The ray through `point` of a 3D view of `size` points, in model space (metres, Z up).
    func modelRay(through point: CGPoint, viewSize: CGSize) -> (origin: SIMD3<Double>, direction: SIMD3<Double>)? {
        guard let ray = camera.ray(through: point, viewSize: viewSize) else { return nil }
        let root = rig.renderer.root
        let origin = root.convert(position: ray.origin, from: nil)
        let direction = root.convert(direction: ray.direction, from: nil)
        return (SIMD3<Double>(origin), SIMD3<Double>(direction))
    }

    /// Starts dragging the node under `point` if it is the selected one (anything else still
    /// orbits). Returns false when nothing was picked up.
    func beginObjectDrag(at point: CGPoint, viewSize: CGSize, selected: NodeID?) -> Bool {
        guard let selected, let hit = hit(at: point, viewSize: viewSize), hit.id == selected,
              let ray = modelRay(through: point, viewSize: viewSize) else { return false }
        let start = ray.origin + Double(hit.distance) * simd_normalize(ray.direction)
        return rig.beginDrag(selected, startPinch: start, settings: snapSettings(viewSize: viewSize))
    }

    /// Truss-snap tolerances for a cursor: a few points of the view, whatever the zoom.
    private func snapSettings(viewSize: CGSize) -> TrussSnapSettings {
        .viewport(radiansPerPoint: Double(OrbitCamera.fieldOfView) * .pi / 180 / max(Double(viewSize.height), 1))
    }

    /// Moves the dragged node to where the cursor ray meets the horizontal plane it was picked up
    /// at; a fixture snaps to a truss the cursor points at.
    func updateObjectDrag(at point: CGPoint, viewSize: CGSize) {
        guard let drag = rig.drag, let ray = modelRay(through: point, viewSize: viewSize) else { return }
        // Where the ray meets the plane of the pick point (nil when it runs parallel or away).
        var pinch = drag.startPinch
        if Swift.abs(ray.direction.z) > 1e-6 {
            let s = (drag.startPinch.z - ray.origin.z) / ray.direction.z
            if s > 0 { pinch = ray.origin + s * ray.direction }
        }
        rig.updateDrag(pinch: pinch, rayOrigin: ray.origin, settings: snapSettings(viewSize: viewSize))
    }

    // MARK: Geometry from the renderer

    /// The selection boxes of every visible node (the physical objects, without beams), in stage
    /// space. Nil when nothing is visible.
    func stageBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard let doc = rig.renderer.document else { return nil }
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for id in doc.visibleSceneNodeIDs() {
            guard let entity = rig.renderer.entity(for: id), let b = rig.renderer.selectionBounds(for: id), !b.isEmpty else { continue }
            for c in Self.corners(of: b) {
                let p = entity.convert(position: c, to: rig.stageRoot)
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }
        // Merged 2D curves (PERF-02) have no entity of their own.
        if let b = rig.renderer.batchedCurveBounds {
            for c in Self.corners(of: b) {
                let p = rig.renderer.root.convert(position: c, to: rig.stageRoot)
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }
        return lo.x.isFinite ? (lo, hi) : nil
    }

    /// The world corners of each visible node's box (the physical objects, without beams), for the
    /// plan and elevations to outline (D2-01). Nodes that draw only 2D content are left out (the
    /// plan draws their curves and text itself); nodes without a box give their origin, unless
    /// they have children, which are drawn themselves. Cached per document revision.
    func objectCorners() -> [NodeID: [SIMD3<Double>]] {
        guard let editor else { return [:] }
        let revision = editor.store.revision
        if let cache = cornerCache, cache.revision == revision { return cache.corners }
        let doc = editor.store.document
        var result: [NodeID: [SIMD3<Double>]] = [:]
        for id in doc.visibleSceneNodeIDs() { result[id] = corners(of: id, in: doc) }
        cornerCache = (revision, result)
        return result
    }

    /// One node's entry of ``objectCorners()``, for an in-place plan update (PERF-02); the caller
    /// knows the node is visible.
    func objectCorners(of id: NodeID) -> [SIMD3<Double>]? {
        guard let editor else { return nil }
        return corners(of: id, in: editor.store.document)
    }

    private func corners(of id: NodeID, in doc: StageDocument) -> [SIMD3<Double>]? {
        guard let node = doc.node(id), !PlanDisplayList.isPurely2D(node, in: doc) else { return nil }
        if let entity = rig.renderer.entity(for: id), let b = rig.renderer.selectionBounds(for: id), !b.isEmpty {
            return Self.corners(of: b).map { SIMD3<Double>(entity.convert(position: $0, to: rig.renderer.root)) }
        }
        guard node.childIDs.isEmpty, let p = doc.worldTransform(of: id)?.translation else { return nil }
        switch node.kind {
        case .geometry, .group: return nil
        default: return [p]
        }
    }

    /// Forgets the cached footprints and corners (after the renderer finished pending work).
    func invalidateFootprints() { cornerCache = nil }

    private static func corners(of b: BoundingBox) -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        for x in [b.min.x, b.max.x] { for y in [b.min.y, b.max.y] { for z in [b.min.z, b.max.z] { result.append([x, y, z]) } } }
        return result
    }
}
#endif
