import Foundation
import simd

// Picking and snapping on a plan display list (D2-01). Everything works in page coordinates of
// the list's projection, so the same code serves the plan and the elevations; snapping uses the
// F-05 `SnapEngine` on the geometry near the cursor only.

extension PlanDisplayList {
    /// The node to select at page point `p`: the nearest stroke, text or dimension within
    /// `tolerance`; else the smallest 3D object outline containing the point; else a marker
    /// object within `tolerance`. Nil when nothing is there.
    public func pick(at p: SIMD2<Double>, tolerance: Double) -> NodeID? {
        let r = SIMD2(repeating: tolerance)
        var bestStroke: (Int, Double)?
        var bestArea: (Int, Double, Double)?
        var bestMarker: (Int, Double)?
        let pf = p - origin
        for i in index.items(intersecting: p - r, p + r) {
            let item = items[i]
            if item.kind == .object, item.outline.count < 3 {
                let d = item.outline.first.map { simd_distance($0, p) } ?? .infinity
                if d <= tolerance, d < (bestMarker?.1 ?? .infinity) { bestMarker = (i, d) }
                continue
            }
            // Strokes, through the item's own segments.
            var d = Double.infinity
            for s in item.segments {
                let seg = segments[s]
                d = Swift.min(d, CurveMath.distance(pf, toSegment: SIMD2<Double>(seg.a), SIMD2<Double>(seg.b)))
                if d == 0 { break }
            }
            if item.kind == .text || item.kind == .dimension, p.x >= item.min.x, p.x <= item.max.x, p.y >= item.min.y, p.y <= item.max.y {
                d = Swift.min(d, item.kind == .text ? 0 : tolerance * 0.5)
            }
            if item.kind != .object, d <= tolerance, d < (bestStroke?.1 ?? .infinity) { bestStroke = (i, d) }
            if item.kind == .object {
                if d <= tolerance * 0.5, d < (bestStroke?.1 ?? .infinity) { bestStroke = (i, d) }
                if ConvexHull2D.contains(item.outline, p) {
                    let area = abs(CurveMath.signedArea(item.outline))
                    if bestArea == nil || (area, -item.depth) < (bestArea!.1, -bestArea!.2) { bestArea = (i, area, item.depth) }
                }
            }
        }
        if let s = bestStroke { return items[s.0].nodeID }
        if let a = bestArea { return items[a.0].nodeID }
        return bestMarker.map { items[$0.0].nodeID }
    }

    /// Snap primitives near page point `p` (within `radius`), in page coordinates with z = 0:
    /// exact curves (arcs keep their centres) for 2D geometry, outlines and centres for 3D objects,
    /// insertion points for texts. Items with more than `maxExactSegments` segments (huge blocks)
    /// give their flattened segments near `p` instead of exact curves.
    public func snapPrimitives(near p: SIMD2<Double>, radius: Double, document: StageDocument,
                               excluding excluded: Set<NodeID> = [], maxExactSegments: Int = 4096) -> [SnapPrimitive] {
        let r = SIMD2(repeating: radius)
        var out: [SnapPrimitive] = []
        let page = { (q: SIMD3<Double>) -> SIMD3<Double> in let v = self.projection.project(q); return SIMD3(v.x, v.y, 0) }
        for i in index.items(intersecting: p - r, p + r) {
            let item = items[i]
            guard !excluded.contains(item.nodeID) else { continue }
            switch item.kind {
            case .object:
                if item.outline.count >= 3 {
                    for k in item.outline.indices {
                        let a = item.outline[k], b = item.outline[(k + 1) % item.outline.count]
                        out.append(.segment(SIMD3(a.x, a.y, 0), SIMD3(b.x, b.y, 0), owner: item.nodeID))
                    }
                    let c = item.outline.reduce(.zero, +) / Double(item.outline.count)
                    out.append(.marker(SIMD3(c.x, c.y, 0), kind: .center, owner: item.nodeID))
                } else if let q = item.outline.first {
                    out.append(.marker(SIMD3(q.x, q.y, 0), kind: .endpoint, owner: item.nodeID))
                }
            case .text:
                for t in item.texts { out.append(.marker(SIMD3(texts[t].position.x, texts[t].position.y, 0), kind: .endpoint, owner: item.nodeID)) }
            case .dimension:
                break
            case .curves:
                if item.segments.count > maxExactSegments {
                    let pf = p - origin
                    for s in item.segments {
                        let seg = segments[s]
                        guard CurveMath.distance(pf, toSegment: SIMD2<Double>(seg.a), SIMD2<Double>(seg.b)) <= radius else { continue }
                        let (a, b) = segment(s)
                        out.append(.segment(SIMD3(a.x, a.y, 0), SIMD3(b.x, b.y, 0), owner: item.nodeID))
                    }
                    continue
                }
                for (curves, world) in Self.curveSources(of: item.nodeID, in: document) {
                    for curve in curves {
                        for prim in SnapPrimitive.primitives(for: curve, transform: world, owner: item.nodeID) {
                            if let flat = flatten(prim, page: page) { out.append(flat) }
                        }
                    }
                }
            }
        }
        return out
    }

    /// A world-space snap primitive seen in this list's page (z = 0).
    func flatten(_ prim: SnapPrimitive, page: (SIMD3<Double>) -> SIMD3<Double>) -> SnapPrimitive? {
        switch prim.shape {
        case let .segment(a, b): return SnapPrimitive(.segment(page(a), page(b)), owner: prim.owner)
        case let .marker(q, kind): return SnapPrimitive(.marker(page(q), kind: kind), owner: prim.owner)
        case let .curve(pts): return SnapPrimitive(.curve(pts.map(page)), owner: prim.owner)
        case .triangle: return nil
        case let .arc(arc):
            let n = arc.normal
            if abs(simd_dot(n, projection.towardViewer)) > 1 - 1e-9 {
                // Seen face-on, an arc stays an arc (its plane is parallel to the page).
                let u = page(arc.center + arc.startDirection) - page(arc.center)
                guard let u = SnapMath.normalized(u) else { return nil }
                let sign: Double = simd_dot(n, projection.towardViewer) > 0 ? 1 : -1
                return SnapPrimitive(.arc(SnapArc(center: page(arc.center), normal: SIMD3(0, 0, sign), radius: arc.radius,
                                                  startDirection: u, sweep: arc.sweep)), owner: prim.owner)
            }
            let steps = 48
            let sweep = min(arc.sweep, 2 * .pi)
            let pts = (0...steps).map { page(arc.point(atAngle: sweep * Double($0) / Double(steps))) }
            return SnapPrimitive(.curve(pts), owner: prim.owner)
        }
    }

    /// The curve sets a scene node draws, with their world transforms: its own, or a symbol
    /// instance's content (nested instances included).
    public static func curveSources(of id: NodeID, in document: StageDocument) -> [([Curve2D], StageTransform)] {
        guard let node = document.node(id), let world = document.worldTransform(of: id) else { return [] }
        var out: [([Curve2D], StageTransform)] = []
        var stack: [SymbolID] = []
        func collect(_ n: StageNode, _ w: StageTransform) {
            switch n.kind {
            case .geometry(let g):
                if let c = g.curves?.curves, !c.isEmpty { out.append((c, w)) }
            case .symbolInstance(let s):
                guard !stack.contains(s.symbolID), stack.count < 16, let symbol = document.symbol(s.symbolID) else { return }
                stack.append(s.symbolID)
                defer { stack.removeLast() }
                func walk(_ cid: NodeID, _ parent: StageTransform) {
                    guard let c = document.node(cid), c.isVisible else { return }
                    let cw = parent * c.transform
                    collect(c, cw)
                    for k in c.childIDs { walk(k, cw) }
                }
                for root in symbol.rootNodeIDs { walk(root, w) }
            default: break
            }
        }
        collect(node, world)
        return out
    }

    /// The curve handle of `owner` (a free-geometry node) at page point `p`, for attaching a
    /// dimension to what a snap found. Nil when no handle of its own curves is there (a crossing,
    /// a grid point, symbol content).
    public func anchor(at p: SIMD2<Double>, owner: NodeID, document: StageDocument, tolerance: Double = 1e-6) -> LinearDimension.Anchor? {
        guard let node = document.node(owner), let curves = node.kind.geometry?.curves?.curves,
              let world = document.worldTransform(of: owner) else { return nil }
        for (i, curve) in curves.enumerated() {
            for handle in curve.handles + [.start, .end] {
                guard let local = curve.point(at: handle) else { continue }
                if simd_distance(projection.project(world.apply(toPoint: SIMD3(local.x, local.y, 0))), p) <= tolerance {
                    return LinearDimension.Anchor(nodeID: owner, curveIndex: i, handle: handle)
                }
            }
        }
        return nil
    }

    /// The best snap for page point `p`, using F-05's engine on the geometry near it.
    /// `settings.tolerance` is in page metres; a grid in `settings` is a page grid (z = 0).
    public func snap(_ p: SIMD2<Double>, document: StageDocument, settings: SnapSettings,
                     excluding excluded: Set<NodeID> = []) -> SnapCandidate? {
        let prims = snapPrimitives(near: p, radius: settings.tolerance, document: document, excluding: excluded)
        return SnapEngine.bestCandidate(for: .point(SIMD3(p.x, p.y, 0)), in: prims, settings: settings)
    }
}

extension ConvexHull2D {
    /// True if `p` is inside the convex counter-clockwise polygon (edges included).
    public static func contains(_ polygon: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        guard polygon.count >= 3 else { return false }
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < -1e-9 { return false }
        }
        return true
    }
}

// MARK: - Editing helpers

public enum Drafting {
    /// Local transforms that move each node by `delta` in world space (whatever its parents'
    /// rotation), as one undoable step.
    public static func translateCommand(_ ids: [NodeID], by delta: SIMD3<Double>, in document: StageDocument,
                                        actionName: String = "Move") -> (any DocumentCommand)? {
        var values: [NodeID: StageTransform] = [:]
        var kinds: [NodeID: NodeKind] = [:]
        for id in ids {
            guard let node = document.node(id), let world = document.worldTransform(of: id) else { continue }
            // A dimension attached at both ends can't leave the geometry it measures: moving it
            // moves its dimension line (the part of the move across the measuring direction).
            if case .annotation(var a) = node.kind, var dim = a.dimension,
               let pts = document.resolvedDimensionPoints(id), pts.startAttached, pts.endAttached {
                let local = world.inverse.apply(toVector: delta)
                let d = LinearDimension.direction(dim.orientation, start: pts.start, end: pts.end)
                let shift = simd_dot(SIMD2(local.x, local.y), SIMD2(-d.y, d.x))
                guard abs(shift) > 1e-12 else { continue }
                dim.offset += shift
                a.dimension = dim
                kinds[id] = .annotation(a)
                continue
            }
            let parentWorld = world * node.transform.inverse
            let moved = StageTransform(translation: delta) * world
            values[id] = parentWorld.inverse * moved
        }
        var commands: [any DocumentCommand] = []
        if !values.isEmpty { commands.append(SetTransformsCommand.setTransforms(values, actionName: actionName)) }
        if !kinds.isEmpty {
            let kind = NodeProperty<NodeKind>(name: "kind", get: { $0.kind }, set: { $0.kind = $1 })
            commands.append(SetNodeValuesCommand(kind, values: kinds, actionName: actionName))
        }
        switch commands.count {
        case 0: return nil
        case 1: return commands[0]
        default: return CompositeCommand(actionName, commands)
        }
    }

    /// `to` moved onto the nearest horizontal or vertical line through `from` (ortho mode).
    public static func ortho(from: SIMD2<Double>, to: SIMD2<Double>) -> SIMD2<Double> {
        let d = to - from
        return abs(d.x) >= abs(d.y) ? SIMD2(to.x, from.y) : SIMD2(from.x, to.y)
    }

    /// The point `length` metres from `from` toward `toward` (or along +x when they coincide).
    public static func point(from: SIMD2<Double>, toward: SIMD2<Double>, length: Double) -> SIMD2<Double> {
        let d = toward - from
        let len = simd_length(d)
        return from + (len > 1e-12 ? d / len : SIMD2(1, 0)) * length
    }
}
