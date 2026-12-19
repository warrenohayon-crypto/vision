import Foundation
import simd

// Numbers a document may hold (review-01 #1). A damaged or hostile file (a DXF arc at ±1.7e308, a
// saved transform of 1e308, NaN from an old build) used to open cleanly and then trap the plan or
// the renderer on every open. Importers drop such values; the file reader repairs them and reports
// a problem, so a poisoned document still opens.

/// The ranges model values must stay within. Far larger than any stage (and than the Earth), and
/// far enough below `Float.greatestFiniteMagnitude` that the renderer's single precision and the
/// tessellators' arithmetic stay finite.
public enum ModelLimits {
    /// Largest coordinate, translation, radius or elevation, in metres.
    public static let maxCoordinate: Double = 1e9
    /// Largest entry of a transform's rotation / scale part.
    public static let maxLinearFactor: Double = 1e6
    /// Largest magnitude of a parametric number (sizes, counts, angles).
    public static let maxParameterMagnitude: Double = 1e6
    /// Deepest node nesting the reader keeps; deeper nodes are moved up (recursive walks in the
    /// plan, renderer and exporters would run out of stack).
    public static let maxNestingDepth = 256

    /// True for a finite value within ``maxCoordinate`` (also for points, per component).
    @inlinable public static func isCoordinate(_ x: Double) -> Bool { x.isFinite && abs(x) <= maxCoordinate }
    @inlinable public static func isCoordinate(_ p: SIMD2<Double>) -> Bool { isCoordinate(p.x) && isCoordinate(p.y) }
    @inlinable public static func isCoordinate(_ p: SIMD3<Double>) -> Bool { isCoordinate(p.x) && isCoordinate(p.y) && isCoordinate(p.z) }
}

extension StageTransform {
    /// True when every entry is finite, the translation is within ``ModelLimits/maxCoordinate``
    /// and the rotation / scale entries within ``ModelLimits/maxLinearFactor``.
    public var isWithinModelLimits: Bool {
        let m = matrix
        for c in 0..<3 {
            let col = m[c]
            guard col.x.isFinite, col.y.isFinite, col.z.isFinite, col.w.isFinite,
                  abs(col.x) <= ModelLimits.maxLinearFactor, abs(col.y) <= ModelLimits.maxLinearFactor,
                  abs(col.z) <= ModelLimits.maxLinearFactor, abs(col.w) <= ModelLimits.maxLinearFactor else { return false }
        }
        let t = m.columns.3
        return ModelLimits.isCoordinate(SIMD3(t.x, t.y, t.z)) && t.w.isFinite && abs(t.w) <= ModelLimits.maxLinearFactor
    }
}

extension Curve2D {
    /// True when every point, radius and angle is finite and every point and radius is within
    /// ``ModelLimits/maxCoordinate``. Angles of any finite size are allowed (they are reduced).
    public var isWithinModelLimits: Bool {
        switch self {
        case let .line(a, b): ModelLimits.isCoordinate(a) && ModelLimits.isCoordinate(b)
        case let .arc(c, r, s, e): ModelLimits.isCoordinate(c) && ModelLimits.isCoordinate(r) && s.isFinite && e.isFinite
        case let .circle(c, r): ModelLimits.isCoordinate(c) && ModelLimits.isCoordinate(r)
        case let .polyline(points, _), let .cubicBezier(points, _): points.allSatisfy(ModelLimits.isCoordinate)
        }
    }

    /// The curve with arc angles of a million degrees or more reduced below 360 (the same arc).
    /// Other curves, and ordinary angles, are returned unchanged.
    public var withReducedAngles: Curve2D {
        guard case let .arc(c, r, s, e) = self, abs(s) >= 1e6 || abs(e) >= 1e6 else { return self }
        return .arc(center: c, radius: r, startAngle: Self.reducedDegrees(s), endAngle: Self.reducedDegrees(e))
    }
}

extension Annotation {
    /// True when the text height and leader points are finite and within ``ModelLimits``.
    public var isWithinModelLimits: Bool {
        ModelLimits.isCoordinate(textHeight) && leader.allSatisfy(ModelLimits.isCoordinate)
    }
}

extension PropertyValue {
    /// False for a number that is not finite or larger than ``ModelLimits/maxParameterMagnitude``.
    public var isWithinModelLimits: Bool {
        switch self {
        case .double(let v), .length(let v), .angle(let v): v.isFinite && abs(v) <= ModelLimits.maxParameterMagnitude
        case .int(let v): v.magnitude <= UInt(ModelLimits.maxParameterMagnitude)
        case .vector3(let v): ModelLimits.isCoordinate(v)
        case .array(let a): a.allSatisfy(\.isWithinModelLimits)
        case .dictionary(let d): d.values.allSatisfy(\.isWithinModelLimits)
        default: true
        }
    }
}

/// What ``StageDocument/sanitizeNumbers()`` repaired.
public enum NumberRepair: Sendable, Equatable, Hashable {
    /// A node transform that was not finite or out of range was reset to identity.
    case nodeTransform(NodeID)
    /// Curves of a node that were not finite or out of range were removed (`count` of them).
    case curves(NodeID, count: Int)
    /// Geometry item transforms of a node that were out of range were reset to identity.
    case geometryItems(NodeID, count: Int)
    /// An annotation's text height or leader was out of range and was reset.
    case annotation(NodeID)
    /// Parametric parameters that were out of range were removed (their defaults apply).
    case parameters(NodeID, names: [String])
    /// A layer elevation that was out of range was reset to 0.
    case layerElevation(LayerID)
    /// Nodes nested deeper than ``ModelLimits/maxNestingDepth`` were moved up under `ancestor`
    /// (their world placement kept).
    case nestingTooDeep(ancestor: NodeID, moved: Int)
}

extension StageDocument {
    /// The node's numbers that break ``ModelLimits``, as the repairs ``sanitizeNumbers()`` would make
    /// (empty for a sound node). Importers use it to drop entities before they reach the document.
    public static func numberRepairs(for node: StageNode) -> [NumberRepair] {
        var repairs: [NumberRepair] = []
        if !node.transform.isWithinModelLimits { repairs.append(.nodeTransform(node.id)) }
        switch node.kind {
        case .geometry(let g):
            let bad = g.curves?.curves.filter { !$0.isWithinModelLimits }.count ?? 0
            if bad > 0 { repairs.append(.curves(node.id, count: bad)) }
            if let w = g.curves?.lineWeight, !(w.isFinite && abs(w) <= ModelLimits.maxParameterMagnitude) {
                repairs.append(.curves(node.id, count: 0))
            }
        case .annotation(let a):
            if !a.isWithinModelLimits { repairs.append(.annotation(node.id)) }
        case .parametric(let p):
            let names = p.parameters.filter { !$0.value.isWithinModelLimits }.keys.sorted()
            if !names.isEmpty { repairs.append(.parameters(node.id, names: names)) }
        default:
            break
        }
        let badItems = node.kind.geometryItems.filter { !$0.transform.isWithinModelLimits }.count
        if badItems > 0 { repairs.append(.geometryItems(node.id, count: badItems)) }
        return repairs
    }

    /// Repairs numbers that break ``ModelLimits`` (see ``NumberRepair``) and flattens nesting deeper
    /// than ``ModelLimits/maxNestingDepth``. A document within the limits is left exactly as it is.
    /// The file reader calls this, so a document saved with poisoned values opens instead of
    /// trapping the plan or the renderer.
    @discardableResult
    public mutating func sanitizeNumbers() -> [NumberRepair] {
        var repairs: [NumberRepair] = []
        for i in layers.indices where !ModelLimits.isCoordinate(layers[i].elevation) {
            layers[i].elevation = 0
            repairs.append(.layerElevation(layers[i].id))
        }
        for id in nodes.ids.sorted() {
            guard let node = nodes[id] else { continue }
            let found = Self.numberRepairs(for: node)
            guard !found.isEmpty else { continue }
            repairs += found
            try? updateNode(id) { Self.repairNumbers(of: &$0) }
        }
        repairs += flattenDeepNesting()
        return repairs
    }

    static func repairNumbers(of node: inout StageNode) {
        if !node.transform.isWithinModelLimits { node.transform = .identity }
        func repairItems(_ items: inout [GeometryItem]) {
            for i in items.indices where !items[i].transform.isWithinModelLimits { items[i].transform = .identity }
        }
        switch node.kind {
        case .geometry(var g):
            if var set = g.curves {
                set.curves = set.curves.filter(\.isWithinModelLimits).map(\.withReducedAngles)
                if let w = set.lineWeight, !(w.isFinite && abs(w) <= ModelLimits.maxParameterMagnitude) { set.lineWeight = nil }
                g.curves = set
            }
            repairItems(&g.items)
            node.kind = .geometry(g)
        case .annotation(var a):
            if !ModelLimits.isCoordinate(a.textHeight) { a.textHeight = 0.1 }
            a.leader = a.leader.filter(ModelLimits.isCoordinate)
            node.kind = .annotation(a)
        case .parametric(var p):
            p.parameters = p.parameters.filter { $0.value.isWithinModelLimits }
            repairItems(&p.importedGeometry)
            node.kind = .parametric(p)
        case .fixture(var f):
            repairItems(&f.geometry)
            node.kind = .fixture(f)
        case .focusPoint(var f):
            repairItems(&f.geometry)
            node.kind = .focusPoint(f)
        default:
            break
        }
    }

    /// Moves nodes deeper than ``ModelLimits/maxNestingDepth`` up to their ancestor at that depth,
    /// in pre-order (so the drawing order is kept), with their transform relative to it.
    mutating func flattenDeepNesting() -> [NumberRepair] {
        let limit = ModelLimits.maxNestingDepth
        // Pre-order walk with an explicit stack: (node, depth, ancestor at the limit, transform
        // from that ancestor to the node's parent).
        struct Move { var id: NodeID; var ancestor: NodeID; var transform: StageTransform }
        var moves: [Move] = []
        var visited = Set<NodeID>()
        var roots: [(NodeParent, [NodeID])] = [(.scene, sceneRootIDs)]
        for symbol in symbols.sortedByID { roots.append((.symbol(symbol.id), symbol.rootNodeIDs)) }
        for (container, list) in roots {
            var stack: [(id: NodeID, parent: NodeParent, depth: Int, ancestor: NodeID?, toParent: StageTransform)] =
                list.reversed().map { ($0, container, 1, nil, .identity) }
            while let item = stack.popLast() {
                guard let node = nodes[item.id], node.parent == item.parent, visited.insert(item.id).inserted else { continue }
                var ancestor = item.ancestor
                // Children of the node at the limit stay; their descendants move up beside them.
                let relative = item.depth > limit ? item.toParent * node.transform : .identity
                if item.depth > limit + 1, let a = ancestor {
                    moves.append(Move(id: item.id, ancestor: a, transform: relative))
                }
                if item.depth == limit { ancestor = item.id }
                for child in node.childIDs.reversed() {
                    stack.append((child, .node(item.id), item.depth + 1, ancestor, relative))
                }
            }
        }
        guard !moves.isEmpty else { return [] }
        var moved: [NodeID: Int] = [:]
        var order: [NodeID] = []
        for m in moves {
            reparentForRepair(m.id, under: m.ancestor, transform: m.transform)
            if moved[m.ancestor] == nil { order.append(m.ancestor) }
            moved[m.ancestor, default: 0] += 1
        }
        return order.map { .nestingTooDeep(ancestor: $0, moved: moved[$0] ?? 0) }
    }
}
