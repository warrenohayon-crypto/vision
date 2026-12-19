import Foundation
import simd

// Client presentation data (card P3-02): saved viewpoints ("Views") and option layouts ("Options"),
// stored in the document (`StageDocument.presentation`).
//
// - A **view** is where the audience looks from: an eye point and a target point in model space
//   (metres, Z up), a scale mode, the layer and class visibility to show, and optionally the options
//   to switch to. Each device reads it its own way: the Mac and iPad camera sits at the eye and
//   looks at the target; on Vision Pro at full size the viewer stands at the eye's floor point
//   facing the target (an audience position such as FOH or a VIP seat); on the table the model is
//   centred on the target and turned so the viewer looks at it from the eye's side.
// - An **option** is a named set of visibility overrides for nodes, layers and classes (LED wall vs
//   projection, two truss designs). Options in the same `group` are alternatives: at most one of a
//   group is active. Options never change the document: the renderer shows them as an overlay.
//
// What the presentation shows, from bottom to top: the document's own visibility, then the
// current view's layer and class visibility, then the active options, in the document's option
// order (a later option wins). IDs that no longer exist in the document are ignored, never errors.
//
// Encoding: everything is ordered arrays (the user's order is meaningful), and overrides encode as
// arrays sorted by ID, so the saved JSON is deterministic. An empty setup is stored as nil, so
// documents without views or options save byte for byte as before.

public enum ViewpointTag {}
public enum PresentationOptionTag {}
public typealias ViewpointID = StageID<ViewpointTag>
public typealias PresentationOptionID = StageID<PresentationOptionTag>

/// How big the model is shown when a view is presented on Vision Pro. The Mac and iPad camera
/// ignores it (it always shows the model from the eye).
public enum PresentationScale: String, Sendable, Codable, CaseIterable, Hashable {
    /// 1:50, the whole site on a table.
    case overview
    /// 1:20, a scale model on a table.
    case tabletop
    /// 1:1, life size: the viewer stands at the view's eye point.
    case fullSize

    /// Real-world metres per model metre.
    public var factor: Double {
        switch self {
        case .overview: 1.0 / 50
        case .tabletop: 1.0 / 20
        case .fullSize: 1
        }
    }

    /// Shown on a table in front of the viewer rather than around them.
    public var isOnTable: Bool { self != .fullSize }
}

// MARK: - Visibility overrides

/// Shown or hidden, per node, layer and class, over the document's own flags. A missing entry
/// leaves the document's flag as it is.
public struct VisibilityOverrides: Sendable, Equatable, Hashable {
    public var nodes: [NodeID: Bool]
    public var layers: [LayerID: Bool]
    public var classes: [ClassID: Bool]

    public init(nodes: [NodeID: Bool] = [:], layers: [LayerID: Bool] = [:], classes: [ClassID: Bool] = [:]) {
        self.nodes = nodes; self.layers = layers; self.classes = classes
    }

    public static let none = VisibilityOverrides()

    public var isEmpty: Bool { nodes.isEmpty && layers.isEmpty && classes.isEmpty }

    /// These overrides with `other` on top (its entries win).
    public func merging(_ other: VisibilityOverrides) -> VisibilityOverrides {
        var result = self
        result.nodes.merge(other.nodes) { _, new in new }
        result.layers.merge(other.layers) { _, new in new }
        result.classes.merge(other.classes) { _, new in new }
        return result
    }

    /// Whether `node` itself is shown, its layer and its class (ancestors are not looked at: a
    /// renderer's hierarchy, or ``StageDocument/isVisibleInScene(_:overrides:)``, does that).
    public func isLocallyVisible(_ node: StageNode, in document: StageDocument) -> Bool {
        guard nodes[node.id] ?? node.isVisible else { return false }
        if let layerID = node.layerID {
            if let shown = layers[layerID] {
                if !shown { return false }
            } else if let layer = document.layer(layerID), !layer.isVisible {
                return false
            }
        }
        if let shown = classes[node.classID] { return shown }
        if let cls = document.classes[node.classID], !cls.isVisible { return false }
        return true
    }

    /// Whether the layer is shown with these overrides.
    public func isVisible(_ layer: DesignLayer) -> Bool { layers[layer.id] ?? layer.isVisible }

    /// Whether the class is shown with these overrides.
    public func isVisible(_ cls: StageClass) -> Bool { classes[cls.id] ?? cls.isVisible }

    /// Without the entries whose node, layer or class is no longer in `document`.
    public func pruned(to document: StageDocument) -> VisibilityOverrides {
        let layerIDs = Set(document.layers.map(\.id))
        return VisibilityOverrides(nodes: nodes.filter { document.contains($0.key) },
                                   layers: layers.filter { layerIDs.contains($0.key) },
                                   classes: classes.filter { document.classes.contains($0.key) })
    }

    /// The document's current layer and class visibility, as overrides (what a new view records).
    public static func layersAndClasses(of document: StageDocument) -> VisibilityOverrides {
        var result = VisibilityOverrides()
        for layer in document.layers { result.layers[layer.id] = layer.isVisible }
        for cls in document.classes { result.classes[cls.id] = cls.isVisible }
        return result
    }
}

extension VisibilityOverrides: Codable {
    private struct Entry<Tag>: Codable {
        var id: StageID<Tag>
        var visible: Bool
    }

    private enum CodingKeys: String, CodingKey { case nodes, layers, classes }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func table<Tag>(_ key: CodingKeys, _: Tag.Type) throws -> [StageID<Tag>: Bool] {
            let entries = try c.decodeIfPresent([Entry<Tag>].self, forKey: key) ?? []
            return Dictionary(entries.map { ($0.id, $0.visible) }, uniquingKeysWith: { _, last in last })
        }
        nodes = try table(.nodes, NodeTag.self)
        layers = try table(.layers, LayerTag.self)
        classes = try table(.classes, ClassTag.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        func put<Tag>(_ table: [StageID<Tag>: Bool], _ key: CodingKeys) throws {
            guard !table.isEmpty else { return }
            try c.encode(table.keys.sorted().map { Entry(id: $0, visible: table[$0]!) }, forKey: key)
        }
        try put(nodes, .nodes)
        try put(layers, .layers)
        try put(classes, .classes)
    }
}

// MARK: - Views and options

/// A saved viewpoint (a "View"); see the top of this file.
public struct PresentationViewpoint: Sendable, Equatable, Codable, Identifiable {
    public var id: ViewpointID
    public var name: String
    /// Where the viewer's eye is, model space (metres, Z up).
    public var eye: SIMD3<Double>
    /// What the viewer looks at, model space. Never equal to `eye` (see ``init(id:name:eye:target:scale:visibility:optionIDs:)``).
    public var target: SIMD3<Double>
    public var scale: PresentationScale
    /// Layer and class visibility shown at this view (node entries are ignored).
    public var visibility: VisibilityOverrides
    /// The options switched on when this view is reached (the others of their groups go off);
    /// nil keeps whatever options are on.
    public var optionIDs: [PresentationOptionID]?

    public init(id: ViewpointID = ViewpointID(), name: String, eye: SIMD3<Double>, target: SIMD3<Double>,
                scale: PresentationScale = .tabletop, visibility: VisibilityOverrides = .none,
                optionIDs: [PresentationOptionID]? = nil) {
        self.id = id; self.name = name; self.eye = eye
        // A view needs a direction: a target on the eye looks toward upstage (+Y).
        self.target = simd_length_squared(target - eye) < 1e-12 ? eye + SIMD3(0, 1, 0) : target
        self.scale = scale
        self.visibility = VisibilityOverrides(layers: visibility.layers, classes: visibility.classes)
        self.optionIDs = optionIDs
    }

    /// The horizontal direction the view looks in (model X/Y, unit length), or nil when it looks
    /// straight up or down.
    public var horizontalDirection: SIMD2<Double>? {
        let d = SIMD2(target.x - eye.x, target.y - eye.y)
        let length = simd_length(d)
        return length > 1e-9 ? d / length : nil
    }
}

/// A named set of visibility overrides (an "Option"); see the top of this file.
public struct PresentationOption: Sendable, Equatable, Codable, Identifiable {
    public var id: PresentationOptionID
    public var name: String
    /// Options with the same group are alternatives (at most one is on). Empty is a group too.
    public var group: String
    public var overrides: VisibilityOverrides

    public init(id: PresentationOptionID = PresentationOptionID(), name: String, group: String = "",
                overrides: VisibilityOverrides = .none) {
        self.id = id; self.name = name; self.group = group; self.overrides = overrides
    }
}

/// The document's views and options, in the user's order.
public struct PresentationSetup: Sendable, Equatable, Codable {
    public var viewpoints: [PresentationViewpoint]
    public var options: [PresentationOption]

    public init(viewpoints: [PresentationViewpoint] = [], options: [PresentationOption] = []) {
        self.viewpoints = viewpoints; self.options = options
    }

    public var isEmpty: Bool { viewpoints.isEmpty && options.isEmpty }

    public func viewpoint(_ id: ViewpointID) -> PresentationViewpoint? { viewpoints.first { $0.id == id } }
    public func option(_ id: PresentationOptionID) -> PresentationOption? { options.first { $0.id == id } }

    /// The option groups, in the order their first option appears.
    public var optionGroups: [String] {
        var seen = Set<String>(), result: [String] = []
        for o in options where seen.insert(o.group).inserted { result.append(o.group) }
        return result
    }

    /// `ids` cleaned up: unknown IDs dropped, at most one option per group (the last one given
    /// wins), in the document's option order.
    public func normalizedSelection(_ ids: [PresentationOptionID]) -> [PresentationOptionID] {
        var byGroup: [String: PresentationOptionID] = [:]
        for id in ids { if let o = option(id) { byGroup[o.group] = id } }
        let chosen = Set(byGroup.values)
        return options.map(\.id).filter(chosen.contains)
    }

    /// `active` with option `id` switched: off if it was on; otherwise on, and the other options
    /// of its group off. An unknown ID leaves the selection as it is (normalized).
    public func toggling(_ id: PresentationOptionID, in active: [PresentationOptionID]) -> [PresentationOptionID] {
        guard option(id) != nil else { return normalizedSelection(active) }
        if active.contains(id) { return normalizedSelection(active.filter { $0 != id }) }
        return normalizedSelection(active + [id])
    }

    /// The options that are on after reaching `viewpoint` with `active` on before.
    public func selection(arrivingAt viewpoint: PresentationViewpoint?, from active: [PresentationOptionID]) -> [PresentationOptionID] {
        guard let ids = viewpoint?.optionIDs else { return normalizedSelection(active) }
        // The view's options replace the others of their groups; other groups keep theirs.
        return normalizedSelection(active + ids)
    }

    /// The overrides the presentation shows: the view's layer and class visibility, then the
    /// active options in document order (unknown IDs ignored).
    public func overrides(viewpoint: PresentationViewpoint?, activeOptions: [PresentationOptionID]) -> VisibilityOverrides {
        var result = viewpoint?.visibility ?? .none
        let active = Set(activeOptions)
        for o in options where active.contains(o.id) { result = result.merging(o.overrides) }
        return result
    }
}

// MARK: - Document queries

extension StageDocument {
    /// The document's views and options (empty when it has none).
    public var presentationSetup: PresentationSetup { presentation ?? PresentationSetup() }

    /// Whether a scene node is shown with `overrides`: itself, its layer and class, and every
    /// ancestor. False for nodes outside the scene.
    public func isVisibleInScene(_ id: NodeID, overrides: VisibilityOverrides) -> Bool {
        var current: NodeID? = id
        var steps = 0
        while let nid = current, steps <= nodeCount {
            guard let node = node(nid), overrides.isLocallyVisible(node, in: self) else { return false }
            switch node.parent {
            case .scene: return true
            case .symbol: return false
            case .node(let parent): current = parent
            }
            steps += 1
        }
        return false
    }
}
