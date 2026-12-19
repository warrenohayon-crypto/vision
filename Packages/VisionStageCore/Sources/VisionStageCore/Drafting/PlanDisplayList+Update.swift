import Foundation
import simd

// Incremental display-list updates (PERF-02): one edit redraws the nodes it touched, not the
// whole drawing. Rebuilding the 150,000-line plan took about 0.28 s per edit; an update costs in
// proportion to what changed (see `lastUpdate`).
//
// What stays O(changed): the nodes redrawn (added and changed scene nodes with their subtrees,
// removed nodes, and dimensions anchored on any of them), the segments, fills and texts written,
// the spatial-index cells touched, and the GPU ranges a renderer must copy (`Delta`).
// What asks for a rebuild instead (`update` returns nil, the list is untouched): layer, class,
// symbol, unit, mesh and fixture-type edits (they can change any node), edits to symbol content,
// more than `maxNodes` nodes (about 5 µs each on the main thread, so 2,000 stay under a frame;
// bigger edits rebuild in the background), an empty list, and content farther than `maxOriginDistance` from
// the list's origin (single precision would show). `Delta.wantsRebuild` says when holes have
// piled up enough that a rebuild in the background is worth it; drawing stays right meanwhile.
//
// Known difference from a fresh build: items an update adds come after the others, so a new 3D
// outline is not sorted by depth among the old ones until the next rebuild. Bounds only grow.

extension PlanDisplayList {
    /// Work done by the last update (F-10 rule: counted, so tests can hold it to O(changed)).
    public struct UpdateStatistics: Sendable, Equatable {
        /// Nodes redrawn or dropped.
        public var nodes = 0
        /// Item slots written or emptied.
        public var items = 0
        /// Segments, fill vertices and texts written (content and holes).
        public var segments = 0, fills = 0, texts = 0
        public init() {}
    }

    /// What an update changed, for a copy of the list on the GPU: the ranges of ``segments`` and
    /// ``fillVertices`` written (sorted, merged). Counts and styles are read from the list.
    public struct Delta: Sendable, Equatable {
        public var segments: [Range<Int>] = []
        public var fills: [Range<Int>] = []
        public var stylesChanged = false
        /// Many holes: rebuild when convenient (the list is still correct).
        public var wantsRebuild = false
        public init() {}

        /// `self` followed by `next`.
        public mutating func formUnion(_ next: Delta) {
            segments = Self.merged(segments + next.segments)
            fills = Self.merged(fills + next.fills)
            stylesChanged = stylesChanged || next.stylesChanged
            wantsRebuild = wantsRebuild || next.wantsRebuild
        }

        static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
            var out: [Range<Int>] = []
            for r in ranges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = out.last, r.lowerBound <= last.upperBound {
                    out[out.count - 1] = last.lowerBound..<Swift.max(last.upperBound, r.upperBound)
                } else {
                    out.append(r)
                }
            }
            return out
        }
    }

    /// Tables whose edits cannot change what a plan draws.
    public static let tablesUpdatedInPlace: DocumentTables = [.info, .materials, .recordFormats, .hangingPositions, .foreignData, .sceneRoots]

    /// Farthest page point from ``origin`` an update draws (beyond, single precision loses
    /// about a tenth of a millimetre, so the list is rebuilt around a new origin).
    public static let maxOriginDistance = 2_000.0

    /// Redraws what `change` touched in `document` (the document after the change; the list was
    /// built or updated for the document before it). `objectCorners` gives a node's world box
    /// corners as in ``build(_:projection:objectCorners:options:)``. Returns the ranges written,
    /// or nil, without changing the list, when the change needs a full rebuild (see above).
    public mutating func update(_ document: StageDocument, change: DocumentChange,
                                objectCorners: (NodeID) -> [SIMD3<Double>]?, maxNodes: Int = 2_000) -> Delta? {
        guard change.tables.subtracting(Self.tablesUpdatedInPlace).isEmpty, let listBounds = bounds else { return nil }
        if change.isEmpty { lastUpdate = UpdateStatistics(); return Delta() }

        // Nodes to redraw.
        var dirty = change.removed
        for id in change.added.union(change.changed) {
            guard document.node(id) != nil else { dirty.insert(id); continue }
            guard document.isInScene(id) else { return nil }
            // Ancestors too: whether a node is purely 2D, or a marker, depends on its children.
            for a in document.ancestorIDs(of: id) { dirty.insert(a) }
            for sub in document.subtreeIDs(of: id) {
                dirty.insert(sub)
                if dirty.count > maxNodes { return nil }
            }
        }
        var dimensions = Set<NodeID>()
        for id in dirty { if let d = dimensionsByAnchor[id] { dimensions.formUnion(d) } }
        for d in dimensions where !dirty.contains(d) && document.isInScene(d) { dirty.insert(d) }
        guard dirty.count <= maxNodes else { return nil }
        let order = dirty.sorted()

        // Draw them into a scratch builder (page coordinates, local item numbers).
        var b = Builder(document: document, projection: projection, options: options)
        b.readsAllWorldTransforms = false
        b.list.styles = styles
        b.styleIndex = styleLookup
        var produced: [(id: NodeID, items: Range<Int>)] = []
        produced.reserveCapacity(order.count)
        for id in order {
            let start = b.list.items.count
            if let node = document.node(id), document.isEffectivelyVisible(id), let world = document.worldTransform(of: id) {
                if let corners = objectCorners(id), !corners.isEmpty {
                    let o = Builder.objectHull(corners, projection: projection)
                    b.drawObject(node, hull: o.hull, depth: o.depth)
                }
                let s0 = b.segA.count, f0 = b.fillP.count, t0 = b.list.texts.count
                if let kind = b.drawContent(of: node, world: world, styleNode: node) {
                    b.endItem(id, kind: kind, segmentsFrom: s0, fillsFrom: f0, textsFrom: t0)
                }
            }
            produced.append((id, start..<b.list.items.count))
        }
        if b.lo.x <= b.hi.x {
            let reach = simd_max(simd_abs(b.lo - origin), simd_abs(b.hi - origin)).max()
            guard reach <= Self.maxOriginDistance else { return nil }
        }

        // Splice into the list. Nothing below can fail.
        var delta = Delta()
        var stats = UpdateStatistics()
        stats.nodes = order.count
        delta.stylesChanged = b.list.styles.count != styles.count
        styles = b.list.styles
        styleLookup = b.styleIndex
        for (id, range) in produced {
            var old = itemsByNode[id] ?? []
            var slots: [Int] = []
            for k in range {
                let slot = old.isEmpty ? (freeItems.popLast() ?? items.count) : old.removeFirst()
                write(b, item: k, to: slot, delta: &delta, stats: &stats)
                slots.append(slot)
            }
            for slot in old { removeItem(slot, delta: &delta, stats: &stats) }
            itemsByNode[id] = slots.isEmpty ? nil : slots
            recordAnchors(b.anchors[id] ?? [], of: id)
        }
        if b.lo.x <= b.hi.x { bounds = (simd_min(listBounds.min, b.lo), simd_max(listBounds.max, b.hi)) }

        delta.segments = Delta.merged(delta.segments)
        delta.fills = Delta.merged(delta.fills)
        delta.wantsRebuild = holes.segments > Swift.max(65_536, segments.count / 2)
            || holes.fills > Swift.max(65_536, fillVertices.count / 2)
            || holes.texts > Swift.max(4_096, texts.count / 2)
            || freeItems.count > Swift.max(4_096, items.count / 2)
            || index.isOutgrown(itemCount: items.count - freeItems.count, bounds: bounds)
        lastUpdate = stats
        return delta
    }

    mutating func recordAnchors(_ anchors: [NodeID], of dimension: NodeID) {
        for a in anchorsByDimension[dimension] ?? [] {
            dimensionsByAnchor[a]?.remove(dimension)
            if dimensionsByAnchor[a]?.isEmpty == true { dimensionsByAnchor[a] = nil }
        }
        anchorsByDimension[dimension] = anchors.isEmpty ? nil : anchors
        for a in anchors { dimensionsByAnchor[a, default: []].insert(dimension) }
    }

    /// Copies item `k` of the scratch builder into slot `slot` (a new slot when it is `items.count`).
    private mutating func write(_ b: Builder, item k: Int, to slot: Int, delta: inout Delta, stats: inout UpdateStatistics) {
        let item = b.list.items[k]
        let old: Item? = slot < items.count ? items[slot] : nil
        let tag = UInt32(slot)
        let origin = self.origin
        let newSegments = item.segments.map { i in
            Segment(a: SIMD2<Float>(b.segA[i] - origin), b: SIMD2<Float>(b.segB[i] - origin), style: b.segStyle[i], item: tag)
        }
        let newFills = item.fills.map { i in FillVertex(p: SIMD2<Float>(b.fillP[i] - origin), style: b.fillStyle[i], item: tag) }
        let newTexts = item.texts.map { i -> Text in var t = b.list.texts[i]; t.item = slot; return t }
        let s = Self.store(newSegments, replacing: old?.segments ?? 0..<0, in: &segments, holes: &holes.segments,
                           written: &delta.segments, count: &stats.segments, punch: Self.punchSegments)
        let f = Self.store(newFills, replacing: old?.fills ?? 0..<0, in: &fillVertices, holes: &holes.fills,
                           written: &delta.fills, count: &stats.fills, punch: Self.punchFills)
        var unused: [Range<Int>] = []
        let t = Self.store(newTexts, replacing: old?.texts ?? 0..<0, in: &texts, holes: &holes.texts,
                           written: &unused, count: &stats.texts, punch: Self.punchTexts)
        let placed = Item(nodeID: item.nodeID, kind: item.kind, segments: s, fills: f, texts: t,
                          min: item.min, max: item.max, outline: item.outline, depth: item.depth)
        if old == nil { items.append(placed) } else { items[slot] = placed }
        index.set(slot, min: item.min, max: item.max)
        stats.items += 1
    }

    /// Empties a slot (its node was removed or draws less now) and makes it reusable.
    private mutating func removeItem(_ slot: Int, delta: inout Delta, stats: inout UpdateStatistics) {
        let old = items[slot]
        guard !old.isRemoved else { return }
        _ = Self.store([], replacing: old.segments, in: &segments, holes: &holes.segments, written: &delta.segments,
                       count: &stats.segments, punch: Self.punchSegments)
        _ = Self.store([], replacing: old.fills, in: &fillVertices, holes: &holes.fills, written: &delta.fills,
                       count: &stats.fills, punch: Self.punchFills)
        var unused: [Range<Int>] = []
        _ = Self.store([], replacing: old.texts, in: &texts, holes: &holes.texts, written: &unused,
                       count: &stats.texts, punch: Self.punchTexts)
        let nan = SIMD2<Double>(repeating: .nan)
        items[slot] = Item(nodeID: old.nodeID, kind: .curves, segments: old.segments.lowerBound..<old.segments.lowerBound,
                           fills: old.fills.lowerBound..<old.fills.lowerBound, texts: old.texts.lowerBound..<old.texts.lowerBound,
                           min: nan, max: nan, outline: [], depth: 0)
        index.set(slot, min: nan, max: nan)
        freeItems.append(slot)
        stats.items += 1
    }

    /// Puts `new` where `old` was when it fits (the rest of `old` becomes holes), else appends it
    /// and turns all of `old` into holes. Returns where `new` went.
    private static func store<T>(_ new: [T], replacing old: Range<Int>, in array: inout [T], holes: inout Int,
                                 written: inout [Range<Int>], count: inout Int, punch: (inout [T], Range<Int>) -> Void) -> Range<Int> {
        if new.count <= old.count {
            let r = old.lowerBound..<(old.lowerBound + new.count)
            array.replaceSubrange(r, with: new)
            let rest = r.upperBound..<old.upperBound
            if !rest.isEmpty { punch(&array, rest); holes += rest.count }
            if !old.isEmpty { written.append(old) }
            count += old.count
            return r
        }
        if !old.isEmpty { punch(&array, old); holes += old.count; written.append(old) }
        let start = array.count
        array.append(contentsOf: new)
        written.append(start..<array.count)
        count += old.count + new.count
        return start..<array.count
    }

    /// Degenerate strokes (the renderer's level of detail drops them).
    private static func punchSegments(_ a: inout [Segment], _ r: Range<Int>) { for i in r { a[i].b = a[i].a } }
    /// Zero-area triangles.
    private static func punchFills(_ a: inout [FillVertex], _ r: Range<Int>) {
        guard let p = r.first.map({ a[$0].p }) else { return }
        for i in r { a[i].p = p }
    }
    private static func punchTexts(_ a: inout [Text], _ r: Range<Int>) {
        for i in r { a[i].string = ""; a[i].height = 0 }
    }
}
