import Foundation
import simd
import VisionStageCore

extension NodeKind {
    /// Returns the kind with every inline ``GeometryItem`` passed through `transform`
    /// (free geometry, imported parametric geometry, fixture and focus-point geometry).
    func mappingGeometryItems(_ transform: (GeometryItem) throws -> GeometryItem) rethrows -> NodeKind {
        switch self {
        case .geometry(var g):
            g.items = try g.items.map(transform)
            return .geometry(g)
        case .parametric(var p):
            p.importedGeometry = try p.importedGeometry.map(transform)
            return .parametric(p)
        case .fixture(var f):
            f.geometry = try f.geometry.map(transform)
            return .fixture(f)
        case .focusPoint(var f):
            f.geometry = try f.geometry.map(transform)
            return .focusPoint(f)
        case .group, .symbolInstance, .lightSource, .camera, .annotation:
            return self
        }
    }
}

extension StageDocument {
    /// Every node ID, scene and symbol content, in a stable order (scene pre-order, then each
    /// symbol by ID in pre-order).
    func allNodeIDsInOrder() -> [NodeID] {
        var ids = sceneNodeIDs()
        for symbol in symbols.sortedByID {
            for root in symbol.rootNodeIDs { ids += subtreeIDs(of: root) }
        }
        return ids
    }
}

/// Bounds of document content, for origin alignment, the import report and scale checks.
public enum DocumentBounds {
    /// Bounds of the scene in model space (metres): every mesh's box through its world transform,
    /// symbols included; nodes without geometry (fixtures from GDTF, focus points, lights)
    /// count as their origin. Nil for an empty scene.
    public static func sceneBounds(of document: StageDocument) -> ModelBounds? {
        let world = document.worldTransforms()
        var result: ModelBounds?
        func add(_ b: ModelBounds?) {
            guard let b else { return }
            result = result.map { $0.union(b) } ?? b
        }
        for id in document.sceneNodeIDs() {
            guard let node = document.node(id), let w = world[id] else { continue }
            add(localBounds(of: node, in: document, depth: 0).map { transformed($0, by: w) })
        }
        return result
    }

    /// The bounds of a node's own content in its local frame (not its children).
    static func localBounds(of node: StageNode, in document: StageDocument, depth: Int) -> ModelBounds? {
        var result: ModelBounds?
        func add(_ b: ModelBounds?) {
            guard let b else { return }
            result = result.map { $0.union(b) } ?? b
        }
        for item in node.kind.geometryItems {
            switch item.source {
            case .mesh(let ref):
                guard let mb = document.meshes[ref.meshID]?.bounds else { continue }
                add(transformed(ModelBounds(min: SIMD3<Double>(mb.min), max: SIMD3<Double>(mb.max)), by: item.transform))
            case .symbol(let symbolID):
                add(symbolBounds(symbolID, in: document, depth: depth + 1).map { transformed($0, by: item.transform) })
            }
        }
        if case .symbolInstance(let s) = node.kind {
            add(symbolBounds(s.symbolID, in: document, depth: depth + 1))
        }
        // 2D curves lie in the node's local XY plane.
        if case .geometry(let g) = node.kind, let curves = g.curves {
            for curve in curves.curves {
                guard let b = curve.bounds2D else { continue }
                add(ModelBounds(min: SIMD3(b.min, 0), max: SIMD3(b.max, 0)))
            }
        }
        if result == nil, node.kind != .group {
            result = ModelBounds(min: .zero, max: .zero)
        }
        return result
    }

    /// Bounds of a symbol's content relative to the symbol origin.
    static func symbolBounds(_ id: SymbolID, in document: StageDocument, depth: Int) -> ModelBounds? {
        guard depth < 32, let symbol = document.symbol(id) else { return nil }
        var result: ModelBounds?
        func visit(_ nodeID: NodeID, parent: StageTransform) {
            guard let node = document.node(nodeID) else { return }
            let t = parent * node.transform
            if let b = localBounds(of: node, in: document, depth: depth) {
                let tb = transformed(b, by: t)
                result = result.map { $0.union(tb) } ?? tb
            }
            for child in node.childIDs { visit(child, parent: t) }
        }
        for root in symbol.rootNodeIDs { visit(root, parent: .identity) }
        return result
    }

    static func transformed(_ b: ModelBounds, by t: StageTransform) -> ModelBounds {
        ModelBounds(points: b.corners.map { t.apply(toPoint: $0) })!
    }
}

extension Curve2D {
    /// Bounds of the curve in its plane (arcs exactly; Béziers by their control points).
    var bounds2D: (min: SIMD2<Double>, max: SIMD2<Double>)? {
        func box(_ pts: [SIMD2<Double>]) -> (SIMD2<Double>, SIMD2<Double>)? {
            guard var lo = pts.first else { return nil }
            var hi = lo
            for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
            return (lo, hi)
        }
        switch self {
        case let .line(a, b): return box([a, b])
        case let .circle(c, r): return (c - r, c + r)
        case let .arc(c, r, start, end):
            var pts = [c + r * SIMD2(cos(start * .pi / 180), sin(start * .pi / 180)),
                       c + r * SIMD2(cos(end * .pi / 180), sin(end * .pi / 180))]
            var sweep = (end - start).truncatingRemainder(dividingBy: 360)
            if sweep <= 0 { sweep += 360 }
            for k in 0..<8 {
                let angle = Double(k) * 90
                var delta = (angle - start).truncatingRemainder(dividingBy: 360)
                if delta < 0 { delta += 360 }
                if delta <= sweep { pts.append(c + r * SIMD2(cos(angle * .pi / 180), sin(angle * .pi / 180))) }
            }
            return box(pts)
        case let .polyline(pts, _), let .cubicBezier(pts, _): return box(pts)
        }
    }
}
