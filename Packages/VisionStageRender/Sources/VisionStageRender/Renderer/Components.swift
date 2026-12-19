import Foundation
import RealityKit
import VisionStageCore

/// Marks the entity of a scene node. ``DocumentRenderer/nodeID(for:)`` walks up to it from any hit
/// entity (content, symbol content, highlight).
public struct StageNodeComponent: Component {
    public var nodeID: NodeID
    public init(nodeID: NodeID) { self.nodeID = nodeID }
}

/// Names of the entities the renderer creates, for debugging and tests.
public enum RenderEntityName {
    /// The rotated root (model Z up → RealityKit Y up). Add ``DocumentRenderer/root`` to the scene.
    public static let root = "document"
    /// A node's own geometry, collision and input target (child of the node entity).
    public static let content = "content"
    /// The selection outline (child of the node entity).
    public static let selection = "selection"
    /// The beam layer (child of the root): one instanced entity per colour bucket.
    public static let beams = "beams"
    /// Instanced products (child of the root, ``RenderOptions/instancing``): one entity per product spec.
    public static let instances = "instances"
    /// Merged 2D curves (child of the root, PERF-02): one entity per chunk of a layer/colour/weight bucket.
    public static let curves = "curves"
    public static func node(_ id: NodeID) -> String { "node_\(id.uuidString)" }
}

/// Render settings.
public struct RenderOptions: Sendable, Equatable {
    public enum BeamStyle: Sendable, Equatable {
        /// No beams.
        case off
        /// R-06 first version: one cone per fixture, instanced per colour bucket and drawn additively
        /// once ``DocumentRenderer/prepareBeamMaterials()`` has run (alpha-blended before). A change
        /// rewrites only the moved beams (F-10); real beams (dimmer, pan/tilt, gobos, haze) are Phase 4.
        case simple
    }

    public var beams: BeamStyle
    /// Draw cameras, focus points and plain lights as small markers.
    public var showHelpers: Bool
    /// Smallest real-world hit box side for ordinary objects (metres); see ``HitShape``.
    public var minRealHitSize: Float
    /// Selection outline colour and thickness (model metres at 1:1).
    public var highlightColor: RenderColor
    public var highlightThickness: Float
    /// Smallest real-world outline thickness when shown scaled down (metres).
    public var minRealHighlightThickness: Float
    /// Draw catalog products (parametric objects and fixtures with a product spec) as GPU instances,
    /// one draw per product mesh part instead of one entity each (F-10; about 9× faster frames at
    /// 10,000 objects on the Mac). Node entities keep their collision and input target for picking,
    /// but the `content` entity has no `ModelComponent`, so `HoverEffectComponent` has nothing to
    /// highlight on visionOS. Off by default until the hover trade-off is checked on device.
    public var instancing: Bool
    /// Merge plain 2D curve nodes (free geometry with curves only and no children: DXF lines,
    /// polylines, arcs …) into a few meshes per layer, colour and line weight instead of one entity
    /// each (PERF-02). Those nodes then have no entity: use ``DocumentRenderer/pickCurve(rayOrigin:direction:tolerance:angularTolerance:)``,
    /// ``DocumentRenderer/curveBounds(of:)`` and ``DocumentRenderer/isBatchedCurve(_:)``.
    public var batchCurves: Bool

    public init(beams: BeamStyle = .simple, showHelpers: Bool = true, minRealHitSize: Float = 0.03,
                highlightColor: RenderColor = RenderColor(red: 1, green: 0.8, blue: 0),
                highlightThickness: Float = 0.02, minRealHighlightThickness: Float = 0.002, instancing: Bool = false,
                batchCurves: Bool = true) {
        self.beams = beams; self.showHelpers = showHelpers; self.minRealHitSize = minRealHitSize
        self.highlightColor = highlightColor; self.highlightThickness = highlightThickness
        self.minRealHighlightThickness = minRealHighlightThickness
        self.instancing = instancing
        self.batchCurves = batchCurves
    }
}

/// Counters for tests and the F-10 benchmark.
public struct RenderStatistics: Sendable, Equatable {
    /// Full builds (``DocumentRenderer/load(_:)`` and `.replace` events).
    public var fullBuilds = 0
    /// Content (geometry) builds of single nodes, including those inside full builds.
    public var contentBuilds = 0
    /// Content builds during the last incremental update.
    public var lastUpdateContentBuilds = 0
    /// Transform writes during the last incremental update.
    public var lastUpdateTransformWrites = 0
    /// Scene node entities currently alive.
    public var nodeEntities = 0
    /// Beam-layer updates (each recomputes only the dirty nodes' beams).
    public var beamBuilds = 0
    /// Unlisted nodes whose geometry key the last update recomputed because a table entry they use
    /// changed (F-10: unrelated table edits check none).
    public var lastUpdateKeyChecks = 0
    /// Nodes whose beams (and product instances) the last update recomputed.
    public var lastUpdateBeamNodes = 0
    /// Fixtures whose beams the last live-state update redrew (L2-01).
    public var lastLiveBeamNodes = 0
    /// Plain curve nodes drawn merged (PERF-02), and the merged chunk meshes built so far.
    public var batchedCurves = 0
    public var curveChunkBuilds = 0
    /// Chunk meshes rebuilt by the last full build or update, and their segments (F-10 rule: one
    /// edit rebuilds the chunks of the edited curves only).
    public var lastUpdateCurveChunkBuilds = 0
    public var lastUpdateCurveSegments = 0
    /// Batched curve nodes whose geometry, key or visibility the last update re-evaluated.
    public var lastUpdateCurveNodes = 0
    public init() {}
}
