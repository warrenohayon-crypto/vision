import Foundation
import simd

/// Everything a 2D view draws, flattened once per document revision and projection (D2-01): the
/// stroke segments, fill triangles and texts of every visible 2D curve set, annotation and
/// dimension, plus the projected outline of each 3D object. Built off the main thread; the plan
/// renderer uploads ``segments`` and ``fillVertices`` once and only changes its view transform
/// while panning and zooming, and picking and snapping query ``index``.
///
/// Coordinates are page coordinates of ``projection`` (metres). Segment and fill positions are
/// single precision relative to ``origin`` so a GPU can use them directly.
///
/// After an edit, ``update(_:change:objectCorners:maxNodes:)`` (PERF-02) redraws only the nodes
/// the change touched: items keep their indices, content that still fits is overwritten in
/// place and the rest is appended, leaving holes (degenerate strokes and fills, empty texts)
/// that ``isHole(text:)`` and the renderer's level of detail skip. Removed items stay as empty
/// slots (``Item/isRemoved``).
public struct PlanDisplayList: Sendable {
    /// Pen colour and weight.
    public struct Style: Sendable, Hashable {
        public var color: StageColor
        /// Millimetres on paper; 0 = thinnest.
        public var weight: Double
        public init(color: StageColor, weight: Double) { self.color = color; self.weight = weight }
    }

    /// One stroke, 24 bytes (matches the plan renderer's shader).
    public struct Segment: Sendable, Equatable {
        public var a: SIMD2<Float>
        public var b: SIMD2<Float>
        public var style: UInt32
        public var item: UInt32
    }

    /// One fill-triangle corner, 16 bytes.
    public struct FillVertex: Sendable, Equatable {
        public var p: SIMD2<Float>
        public var style: UInt32
        public var item: UInt32
    }

    public struct Text: Sendable, Equatable {
        public var string: String
        /// Baseline start (left) of the text, or its bottom centre when `centered`.
        public var position: SIMD2<Double>
        /// Radians from the page's x axis.
        public var angle: Double
        /// Cap height in page metres.
        public var height: Double
        public var centered: Bool
        public var style: Int
        public var item: Int
    }

    public struct Item: Sendable {
        public enum Kind: UInt8, Sendable { case curves, object, text, dimension }
        public var nodeID: NodeID
        public var kind: Kind
        public var segments: Range<Int>
        public var fills: Range<Int>
        public var texts: Range<Int>
        public var min: SIMD2<Double>
        public var max: SIMD2<Double>
        /// Objects: their convex outline (counter-clockwise), or one point for objects without a box.
        public var outline: [SIMD2<Double>]
        /// Objects: how near the viewer their nearest part is (for drawing order and picking).
        public var depth: Double
        /// An empty slot left by an incremental update (its node was removed or draws nothing now).
        public var isRemoved: Bool { min.x.isNaN }
    }

    public struct Options: Sendable {
        /// Chord tolerance for arcs, circles and Béziers, metres.
        public var curveTolerance: Double
        /// Colour of curves with no colour of their own, class or layer colour.
        public var defaultStroke: StageColor
        /// Colour of objects whose class has no colour.
        public var defaultObject: StageColor
        public init(curveTolerance: Double = 0.002, defaultStroke: StageColor = StageColor(red: 0.85, green: 0.86, blue: 0.88),
                    defaultObject: StageColor = StageColor(red: 0.55, green: 0.65, blue: 0.8)) {
            self.curveTolerance = curveTolerance; self.defaultStroke = defaultStroke; self.defaultObject = defaultObject
        }
    }

    public var projection: PlanProjection
    public var origin: SIMD2<Double>
    public var segments: [Segment] = []
    public var fillVertices: [FillVertex] = []
    public var texts: [Text] = []
    public var styles: [Style] = []
    public var items: [Item] = []
    /// Page bounds of everything, or nil when nothing is drawn.
    public var bounds: (min: SIMD2<Double>, max: SIMD2<Double>)?
    public var index: PlanSpatialIndex
    /// Items of each node (a node with both a mesh and curves has two).
    public var itemsByNode: [NodeID: [Int]] = [:]

    // Incremental updates (PERF-02).
    var options = Options()
    var styleLookup: [Style: Int] = [:]
    /// Dimension nodes drawn with an anchor on a node, and the anchors each one was drawn with.
    var dimensionsByAnchor: [NodeID: Set<NodeID>] = [:]
    var anchorsByDimension: [NodeID: [NodeID]] = [:]
    /// Removed item slots, reused first.
    var freeItems: [Int] = []
    /// Segments, fill vertices and texts no item uses any more.
    public internal(set) var holes = Holes()
    /// What the last ``update(_:change:objectCorners:maxNodes:)`` redrew (work counters).
    public internal(set) var lastUpdate = UpdateStatistics()

    public struct Holes: Sendable, Equatable {
        public var segments = 0, fills = 0, texts = 0
    }

    /// True for a text slot no item uses (an incremental update emptied it).
    public static func isHole(text: Text) -> Bool { text.string.isEmpty }

    public var isEmpty: Bool { items.isEmpty }

    public func items(of id: NodeID) -> [Int] { itemsByNode[id] ?? [] }

    public func segment(_ i: Int) -> (SIMD2<Double>, SIMD2<Double>) {
        let s = segments[i]
        return (origin + SIMD2<Double>(s.a), origin + SIMD2<Double>(s.b))
    }

    /// An empty list.
    public init(projection: PlanProjection = .top) {
        self.projection = projection
        self.origin = .zero
        self.index = PlanSpatialIndex(items: [], min: .zero, max: .zero)
    }
}

// MARK: - Building

extension PlanDisplayList {
    /// Builds the list for the visible scene of `document` seen through `projection`.
    /// `objectCorners` gives, per node, world points whose convex outline is the node's 3D object
    /// (usually the 8 corners of its box, from the renderer); nodes left out draw only their 2D
    /// curves and annotations. A single point draws as a marker.
    public static func build(_ document: StageDocument, projection: PlanProjection,
                             objectCorners: [NodeID: [SIMD3<Double>]] = [:], options: Options = Options()) -> PlanDisplayList {
        var b = Builder(document: document, projection: projection, options: options)
        b.run(objectCorners: objectCorners)
        var list = b.finish()
        list.options = options
        list.styleLookup = b.styleIndex
        for (dimension, anchors) in b.anchors { list.recordAnchors(anchors, of: dimension) }
        return list
    }

    /// True when the node draws only 2D content (curves, text, dimensions), so a plan must not add
    /// a box outline for it: curve-only free geometry, annotations, and instances of symbols made
    /// only of those. Groups are not 2D (their children decide).
    public static func isPurely2D(_ node: StageNode, in document: StageDocument) -> Bool {
        var visiting = Set<SymbolID>()
        func check(_ node: StageNode) -> Bool {
            switch node.kind {
            case .annotation: return true
            case .geometry(let g): return g.items.isEmpty && g.curves != nil && node.childIDs.allSatisfy { document.node($0).map(check) ?? true }
            case .symbolInstance(let s):
                guard visiting.insert(s.symbolID).inserted, let symbol = document.symbol(s.symbolID) else { return false }
                defer { visiting.remove(s.symbolID) }
                return !symbol.rootNodeIDs.isEmpty && symbol.rootNodeIDs.allSatisfy { id in
                    document.subtreeIDs(of: id).allSatisfy { sub in
                        guard let n = document.node(sub) else { return true }
                        if case .group = n.kind { return true }
                        return check(n)
                    }
                }
            default: return false
            }
        }
        return check(node)
    }

    struct Builder {
        let document: StageDocument
        let projection: PlanProjection
        let options: Options
        var list: PlanDisplayList
        var styleIndex: [Style: Int] = [:]
        // Page-space data before the origin is known.
        var segA: [SIMD2<Double>] = [], segB: [SIMD2<Double>] = [], segStyle: [UInt32] = [], segItem: [UInt32] = []
        var fillP: [SIMD2<Double>] = [], fillStyle: [UInt32] = [], fillItem: [UInt32] = []
        var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
        // The item being built.
        var itemLo = SIMD2<Double>(repeating: .infinity), itemHi = SIMD2<Double>(repeating: -.infinity)
        var worldCache: [NodeID: StageTransform]?
        var symbolStack: [SymbolID] = []
        /// Incremental updates read anchor transforms one by one instead of all at once.
        var readsAllWorldTransforms = true
        /// Anchor nodes of each scene dimension drawn.
        var anchors: [NodeID: [NodeID]] = [:]

        init(document: StageDocument, projection: PlanProjection, options: Options) {
            self.document = document; self.projection = projection; self.options = options
            self.list = PlanDisplayList(projection: projection)
        }

        mutating func style(_ color: StageColor, weight: Double) -> UInt32 {
            let s = Style(color: color, weight: weight)
            if let i = styleIndex[s] { return UInt32(i) }
            list.styles.append(s)
            styleIndex[s] = list.styles.count - 1
            return UInt32(list.styles.count - 1)
        }

        mutating func include(_ p: SIMD2<Double>) {
            itemLo = simd_min(itemLo, p); itemHi = simd_max(itemHi, p)
        }

        mutating func addSegment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, style: UInt32) {
            segA.append(a); segB.append(b); segStyle.append(style); segItem.append(UInt32(list.items.count))
            include(a); include(b)
        }

        mutating func addTriangle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, style: UInt32) {
            for p in [a, b, c] { fillP.append(p); fillStyle.append(style); fillItem.append(UInt32(list.items.count)) }
            include(a); include(b); include(c)
        }

        /// Closes the item being built (if it drew anything).
        mutating func endItem(_ id: NodeID, kind: Item.Kind, segmentsFrom s0: Int, fillsFrom f0: Int, textsFrom t0: Int,
                              outline: [SIMD2<Double>] = [], depth: Double = 0) {
            defer { itemLo = SIMD2(repeating: .infinity); itemHi = SIMD2(repeating: -.infinity) }
            guard itemLo.x <= itemHi.x else { return }
            list.items.append(Item(nodeID: id, kind: kind, segments: s0..<segA.count, fills: f0..<fillP.count,
                                   texts: t0..<list.texts.count, min: itemLo, max: itemHi, outline: outline, depth: depth))
            lo = simd_min(lo, itemLo); hi = simd_max(hi, itemHi)
        }

        func strokeColor(of node: StageNode, explicit: StageColor?) -> StageColor {
            explicit ?? document.classes[node.classID]?.color ?? node.layerID.flatMap { document.layer($0)?.color } ?? options.defaultStroke
        }

        func weight(of node: StageNode, explicit: Double?) -> Double {
            explicit ?? document.classes[node.classID]?.lineWeight ?? 0
        }

        func classVisible(_ node: StageNode) -> Bool { document.classes[node.classID]?.isVisible ?? true }

        mutating func run(objectCorners: [NodeID: [SIMD3<Double>]]) {
            // Pass 1: visible scene nodes with world transforms (layer elevation on roots), pre-order.
            var visible: [(StageNode, StageTransform)] = []
            visible.reserveCapacity(document.nodeCount)
            var visited = Set<NodeID>()
            // Pre-order with an explicit stack: plans are built on background threads with small
            // stacks, and a file may nest very deep (review-01).
            var stack: [(NodeID, StageTransform)] = []
            for root in document.sceneRootIDs {
                let elevation = document.node(root)?.layerID.flatMap { document.layer($0)?.elevation } ?? 0
                stack.append((root, StageTransform(translation: SIMD3(0, 0, elevation))))
                while let (id, parent) = stack.popLast() {
                    guard visited.insert(id).inserted, let n = document.node(id), n.isVisible, classVisible(n) else { continue }
                    if let l = n.layerID, let layer = document.layer(l), !layer.isVisible { continue }
                    let world = parent * n.transform
                    visible.append((n, world))
                    for c in n.childIDs.reversed() { stack.append((c, world)) }
                }
            }

            // Pass 2: 3D objects first, low (far) ones first, so flown truss is drawn over the deck.
            var objects: [(node: StageNode, hull: [SIMD2<Double>], depth: Double, area: Double)] = []
            for (n, _) in visible {
                guard let corners = objectCorners[n.id], !corners.isEmpty else { continue }
                let hull = ConvexHull2D.hull(corners.map(projection.project))
                let depth = corners.map(projection.depth).max() ?? 0
                objects.append((n, hull.isEmpty ? [projection.project(corners[0])] : hull, depth, abs(CurveMath.signedArea(hull))))
            }
            objects.sort { ($0.depth, -$0.area) < ($1.depth, -$1.area) }
            for o in objects { drawObject(o.node, hull: o.hull, depth: o.depth) }

            // Pass 3: 2D content in document order.
            for (n, world) in visible {
                let s0 = segA.count, f0 = fillP.count, t0 = list.texts.count
                let kind = drawContent(of: n, world: world, styleNode: n)
                if let kind { endItem(n.id, kind: kind, segmentsFrom: s0, fillsFrom: f0, textsFrom: t0) }
            }
        }

        /// The outline of a node's 3D object, from its world corners.
        static func objectHull(_ corners: [SIMD3<Double>], projection: PlanProjection) -> (hull: [SIMD2<Double>], depth: Double) {
            let hull = ConvexHull2D.hull(corners.map(projection.project))
            let depth = corners.map(projection.depth).max() ?? 0
            return (hull.isEmpty ? [projection.project(corners[0])] : hull, depth)
        }

        mutating func drawObject(_ node: StageNode, hull: [SIMD2<Double>], depth: Double) {
            let s0 = segA.count, f0 = fillP.count, t0 = list.texts.count
            let color = document.classes[node.classID]?.color ?? options.defaultObject
            if hull.count >= 3 {
                var fill = color; fill.alpha = 0.22
                var line = color; line.alpha = 0.9
                let fs = style(fill, weight: 0), ls = style(line, weight: 0)
                for i in 1..<(hull.count - 1) { addTriangle(hull[0], hull[i], hull[i + 1], style: fs) }
                for i in hull.indices { addSegment(hull[i], hull[(i + 1) % hull.count], style: ls) }
            } else {
                for p in hull { include(p) }
            }
            // Parametric LED walls and line arrays (D1-02) add their detail: the cabinets' faces
            // along a curve, the boxes and the aiming line.
            if case .parametric(let p) = node.kind, ParametricModel.isD1_02Object(p),
               let model = ParametricModel.model(for: p), let world = document.worldTransform(of: node.id) {
                var line = color; line.alpha = 0.9
                let ls = style(line, weight: 0)
                for segment in model.planSegments {
                    addSegment(projection.project(world.apply(toPoint: segment.a)), projection.project(world.apply(toPoint: segment.b)), style: ls)
                }
            }
            endItem(node.id, kind: .object, segmentsFrom: s0, fillsFrom: f0, textsFrom: t0, outline: hull, depth: depth)
        }

        /// Draws a node's own 2D content (and a symbol instance's content); returns the item kind,
        /// or nil when the node has no 2D content.
        mutating func drawContent(of n: StageNode, world: StageTransform, styleNode: StageNode) -> Item.Kind? {
            switch n.kind {
            case .geometry(let g):
                guard let set = g.curves, !set.curves.isEmpty else { return nil }
                drawCurves(set, node: n, world: world)
                return .curves
            case .annotation(let a):
                if a.dimension != nil { drawDimension(a, node: n, world: world); return .dimension }
                drawAnnotation(a, node: n, world: world)
                return .text
            case .symbolInstance(let s):
                guard !symbolStack.contains(s.symbolID), symbolStack.count < 16, let symbol = document.symbol(s.symbolID) else { return nil }
                symbolStack.append(s.symbolID)
                defer { symbolStack.removeLast() }
                var drew = false
                var visited = Set<NodeID>()
                func visit(_ id: NodeID, parent: StageTransform, builder: inout Builder) {
                    guard visited.insert(id).inserted, let c = builder.document.node(id), c.isVisible, builder.classVisible(c) else { return }
                    let w = parent * c.transform
                    if builder.drawContent(of: c, world: w, styleNode: c) != nil { drew = true }
                    for child in c.childIDs { visit(child, parent: w, builder: &builder) }
                }
                for root in symbol.rootNodeIDs { visit(root, parent: world, builder: &self) }
                return drew ? .curves : nil
            default:
                return nil
            }
        }

        mutating func drawCurves(_ set: CurveSet, node: StageNode, world: StageTransform) {
            let map = projection.pageMap(of: world)
            func page(_ p: SIMD2<Double>) -> SIMD2<Double> { map.linear * p + map.offset }
            // Flatten finer when the node is scaled up (DXF blocks are often scaled).
            let scale = max(simd_length(map.linear.columns.0), simd_length(map.linear.columns.1), 1e-9)
            let tolerance = options.curveTolerance / scale
            if let fill = set.fillColor, abs(map.facing) > 0.2 {
                let fs = style(fill, weight: 0)
                for loop in CurveMath.closedLoops(set.curves, tolerance: tolerance) {
                    let pts = loop.map(page)
                    let tris = CurveMath.triangulate(pts)
                    var i = 0
                    while i + 2 < tris.count { addTriangle(pts[tris[i]], pts[tris[i + 1]], pts[tris[i + 2]], style: fs); i += 3 }
                }
            }
            let ls = style(strokeColor(of: node, explicit: set.strokeColor), weight: weight(of: node, explicit: set.lineWeight))
            for curve in set.curves {
                if case let .line(a, b) = curve { addSegment(page(a), page(b), style: ls); continue }
                let pts = curve.flattened(tolerance: tolerance)
                guard pts.count > 1 else { continue }
                var prev = page(pts[0])
                for p in pts.dropFirst() {
                    let q = page(p)
                    addSegment(prev, q, style: ls)
                    prev = q
                }
            }
        }

        mutating func drawAnnotation(_ a: Annotation, node: StageNode, world: StageTransform) {
            let map = projection.pageMap(of: world)
            let color = strokeColor(of: node, explicit: nil)
            let st = style(color, weight: 0)
            // Leaders: polylines in the node's frame.
            if a.leader.count > 1 {
                let pts = a.leader.map { projection.project(world.apply(toPoint: $0)) }
                for i in 1..<pts.count { addSegment(pts[i - 1], pts[i], style: st) }
            }
            guard !a.text.isEmpty else { return }
            let position = map.offset
            let height: Double, angle: Double
            if a.isBillboard {
                height = a.textHeight * simd_length(world.apply(toVector: SIMD3(0, 1, 0)))
                angle = 0
            } else {
                // Edge-on text is not drawn in this view.
                guard abs(map.facing) > 0.3 else { return }
                let x = map.linear * SIMD2(1, 0), y = map.linear * SIMD2(0, 1)
                height = a.textHeight * simd_length(y)
                angle = atan2(x.y, x.x)
            }
            guard height > 0, height.isFinite else { return }
            list.texts.append(Text(string: a.text, position: position, angle: angle, height: height, centered: false,
                                   style: Int(st), item: list.items.count))
            // Approximate box, for bounds and picking.
            let width = Double(a.text.split(separator: "\n").map(\.count).max() ?? 0) * height * 0.62
            let lines = Double(a.text.split(separator: "\n").count)
            let dx = SIMD2(cos(angle), sin(angle)), dy = SIMD2(-sin(angle), cos(angle))
            // Further lines go down the page from the first baseline.
            let bottom = position - (lines - 1) * height * 1.4 * dy, top = position + height * dy
            for p in [bottom, bottom + width * dx, top, top + width * dx] { include(p) }
        }

        mutating func drawDimension(_ a: Annotation, node: StageNode, world: StageTransform) {
            let map = projection.pageMap(of: world)
            guard abs(map.facing) > 0.3 else { return }
            let anchorIDs = [a.dimension?.startAnchor?.nodeID, a.dimension?.endAnchor?.nodeID].compactMap { $0 }
            if symbolStack.isEmpty, !anchorIDs.isEmpty { anchors[node.id] = anchorIDs }
            if worldCache == nil, readsAllWorldTransforms, !anchorIDs.isEmpty {
                worldCache = document.worldTransforms()
            }
            guard let resolved = document.resolvedDimension(node.id, worldTransforms: worldCache) else { return }
            func page(_ p: SIMD2<Double>) -> SIMD2<Double> { map.linear * p + map.offset }
            let g = resolved.geometry
            let st = style(strokeColor(of: node, explicit: nil), weight: 0)
            for (p, q) in g.segments { addSegment(page(p), page(q), style: st) }
            var dir = map.linear * SIMD2(cos(g.textAngle), sin(g.textAngle))
            if dir.x < -1e-9 || (abs(dir.x) <= 1e-9 && dir.y < 0) { dir = -dir }
            let height = a.textHeight * simd_length(map.linear * SIMD2(0, 1))
            list.texts.append(Text(string: resolved.label, position: page(g.textPosition), angle: atan2(dir.y, dir.x),
                                   height: height, centered: true, style: Int(st), item: list.items.count))
            include(page(g.textPosition))
        }

        mutating func finish() -> PlanDisplayList {
            guard lo.x <= hi.x else { return list }
            let origin = ((lo + hi) / 2).rounded(.toNearestOrEven)
            list.origin = origin
            list.bounds = (lo, hi)
            list.segments = (0..<segA.count).map {
                Segment(a: SIMD2<Float>(segA[$0] - origin), b: SIMD2<Float>(segB[$0] - origin), style: segStyle[$0], item: segItem[$0])
            }
            list.fillVertices = (0..<fillP.count).map {
                FillVertex(p: SIMD2<Float>(fillP[$0] - origin), style: fillStyle[$0], item: fillItem[$0])
            }
            var byNode: [NodeID: [Int]] = [:]
            byNode.reserveCapacity(list.items.count)
            for (i, item) in list.items.enumerated() { byNode[item.nodeID, default: []].append(i) }
            list.itemsByNode = byNode
            list.index = PlanSpatialIndex(items: list.items.map { ($0.min, $0.max) }, min: lo, max: hi)
            return list
        }
    }
}

/// Convex hull in 2D (Andrew's monotone chain), counter-clockwise, without collinear points.
public enum ConvexHull2D {
    public static func hull(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var pts = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        pts = pts.reduce(into: []) { result, p in
            if let last = result.last, simd_distance(last, p) < 1e-9 { return }
            result.append(p)
        }
        guard pts.count >= 3 else { return pts }
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Double>] = []
        for p in pts {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 1e-12 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [SIMD2<Double>] = []
        for p in pts.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 1e-12 { upper.removeLast() }
            upper.append(p)
        }
        let hull = Array(lower.dropLast() + upper.dropLast())
        return hull.count >= 3 ? hull : Array(pts.prefix(2))
    }
}

/// A uniform grid over item bounds, for picking and snapping near a point. Items spanning many
/// cells are kept in a separate list that every query checks.
public struct PlanSpatialIndex: Sendable {
    let lo: SIMD2<Double>
    let cellSize: Double
    let columns: Int, rows: Int
    /// Items when the grid was laid out (its cell size suits about that many).
    let builtCount: Int
    var cells: [[Int32]]
    var large: [Int32]
    var bounds: [(SIMD2<Double>, SIMD2<Double>)]

    public init(items: [(SIMD2<Double>, SIMD2<Double>)], min lo: SIMD2<Double>, max hi: SIMD2<Double>) {
        bounds = items
        builtCount = items.count
        var extent = simd_max(hi - lo, SIMD2(1e-3, 1e-3))
        // Bounds from damaged geometry can be infinite or NaN: one cell then (cell(_:) clamps).
        if extent.x.isFinite && extent.y.isFinite && lo.x.isFinite && lo.y.isFinite {
            self.lo = lo
        } else {
            extent = SIMD2(1e-3, 1e-3)
            self.lo = .zero
        }
        // About four items per cell, at most 512 × 512 cells.
        let target = Double(Swift.max(items.count, 1)) / 4
        let side = Swift.max((extent.x * extent.y / target).squareRoot(), Swift.max(extent.x, extent.y) / 512)
        cellSize = side.isFinite ? Swift.max(side, 1e-3) : 1
        columns = Swift.min(Swift.max(1, Int(Swift.min((extent.x / cellSize).rounded(.up), 1_024)) + 1), 1_025)
        rows = Swift.min(Swift.max(1, Int(Swift.min((extent.y / cellSize).rounded(.up), 1_024)) + 1), 1_025)
        cells = Array(repeating: [], count: columns * rows)
        large = []
        for (i, b) in items.enumerated() {
            let (c0, r0) = cell(b.0), (c1, r1) = cell(b.1)
            if (c1 - c0 + 1) * (r1 - r0 + 1) > 64 { large.append(Int32(i)); continue }
            for r in r0...r1 { for c in c0...c1 { cells[r * columns + c].append(Int32(i)) } }
        }
    }

    /// True when `itemCount` items within `bounds` no longer suit the grid: many more items than
    /// it was laid out for, or bounds well past its extent (items there pile up in edge cells).
    func isOutgrown(itemCount: Int, bounds: (min: SIMD2<Double>, max: SIMD2<Double>)?) -> Bool {
        if itemCount > 2 * builtCount + 1_024 { return true }
        guard let bounds else { return false }
        let hi = lo + SIMD2(Double(columns), Double(rows)) * cellSize
        let extent = hi - lo, slack = extent * 0.5 + SIMD2(repeating: cellSize)
        return any(bounds.min .< lo - slack) || any(bounds.max .> hi + slack)
    }

    /// Puts item `i` at new bounds (NaN bounds take it out), in place: the grid keeps its cells,
    /// so items outside the original extent land in the edge cells (PERF-02).
    mutating func set(_ i: Int, min lo: SIMD2<Double>, max hi: SIMD2<Double>) {
        let id = Int32(i)
        if i < bounds.count {
            let old = bounds[i]
            if !old.0.x.isNaN {
                let (c0, r0) = cell(old.0), (c1, r1) = cell(old.1)
                if (c1 - c0 + 1) * (r1 - r0 + 1) > 64 {
                    if let k = large.firstIndex(of: id) { large.remove(at: k) }
                } else {
                    for r in r0...r1 { for c in c0...c1 { if let k = cells[r * columns + c].firstIndex(of: id) { cells[r * columns + c].remove(at: k) } } }
                }
            }
            bounds[i] = (lo, hi)
        } else {
            precondition(i == bounds.count, "items are added one after another")
            bounds.append((lo, hi))
        }
        guard !lo.x.isNaN else { return }
        let (c0, r0) = cell(lo), (c1, r1) = cell(hi)
        if (c1 - c0 + 1) * (r1 - r0 + 1) > 64 { large.append(id); return }
        for r in r0...r1 { for c in c0...c1 { cells[r * columns + c].append(id) } }
    }

    func cell(_ p: SIMD2<Double>) -> (Int, Int) {
        let q = (p - lo) / cellSize
        let c = q.x.isFinite ? Swift.min(Swift.max(Int(q.x.rounded(.down)), 0), columns - 1) : 0
        let r = q.y.isFinite ? Swift.min(Swift.max(Int(q.y.rounded(.down)), 0), rows - 1) : 0
        return (c, r)
    }

    /// Items whose bounds meet the box `min`…`max`, each once, in item order.
    public func items(intersecting min: SIMD2<Double>, _ max: SIMD2<Double>) -> [Int] {
        guard !bounds.isEmpty else { return [] }
        let (c0, r0) = cell(min), (c1, r1) = cell(max)
        var seen = Set<Int32>()
        var out: [Int] = []
        func consider(_ i: Int32) {
            let b = bounds[Int(i)]
            guard b.0.x <= max.x, b.1.x >= min.x, b.0.y <= max.y, b.1.y >= min.y, seen.insert(i).inserted else { return }
            out.append(Int(i))
        }
        for r in r0...r1 { for c in c0...c1 { cells[r * columns + c].forEach(consider) } }
        large.forEach(consider)
        return out.sorted()
    }
}
