import Foundation
import simd
import Testing
@testable import VisionStageCore

// PERF-02: incremental plan display lists. The oracle is a fresh build of the same document;
// work counters hold a single edit to O(changed).

private func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, at t: SIMD3<Double> = .zero, layer: LayerID?, name: String = "Line") -> StageNode {
    StageNode(name: name, kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: a, end: b)]))),
              transform: StageTransform(translation: t), layerID: layer)
}

/// World corners of a box at each visible scene node named "Box": 1 m, plus 0.25 m per visible
/// child (so a child's edit changes its parent's outline without the parent being listed, as
/// `isPurely2D` and markers do in the app).
private func boxCorners(_ doc: StageDocument, _ id: NodeID) -> [SIMD3<Double>]? {
    guard let node = doc.node(id), node.name == "Box", let world = doc.worldTransform(of: id) else { return nil }
    let size = 1 + 0.25 * Double(node.childIDs.filter { doc.node($0)?.isVisible == true }.count)
    var out: [SIMD3<Double>] = []
    for x in [0.0, size] { for y in [0.0, 1] { for z in [0.0, 1] { out.append(world.apply(toPoint: SIMD3(x, y, z))) } } }
    return out
}

private func allCorners(_ doc: StageDocument) -> [NodeID: [SIMD3<Double>]] {
    var out: [NodeID: [SIMD3<Double>]] = [:]
    for id in doc.visibleSceneNodeIDs() { if let c = boxCorners(doc, id) { out[id] = c } }
    return out
}

/// What one item draws, in page coordinates with resolved styles.
private struct Drawn {
    var kind: PlanDisplayList.Item.Kind
    var points: [SIMD2<Double>]
    var styles: [PlanDisplayList.Style]
    var texts: [String]
    var textPoints: [SIMD2<Double>]
    var min: SIMD2<Double>, max: SIMD2<Double>
    var outline: [SIMD2<Double>]
    var depth: Double

    func matches(_ o: Drawn, tolerance: Double = 2e-4) -> Bool {
        func near(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { simd_distance($0, $1) <= tolerance }
        }
        return kind == o.kind && near(points, o.points) && styles == o.styles && texts == o.texts && near(textPoints, o.textPoints)
            && near([min, max], [o.min, o.max]) && near(outline, o.outline) && abs(depth - o.depth) <= tolerance
    }
}

private func drawn(_ list: PlanDisplayList) -> [NodeID: [Drawn]] {
    var out: [NodeID: [Drawn]] = [:]
    for (id, slots) in list.itemsByNode {
        out[id] = slots.map { i in
            let item = list.items[i]
            var points: [SIMD2<Double>] = [], styles: [PlanDisplayList.Style] = []
            for s in item.segments {
                let (a, b) = list.segment(s)
                points += [a, b]
                styles.append(list.styles[Int(list.segments[s].style)])
            }
            for f in item.fills {
                points.append(list.origin + SIMD2<Double>(list.fillVertices[f].p))
                styles.append(list.styles[Int(list.fillVertices[f].style)])
            }
            let texts = item.texts.map { list.texts[$0] }
            return Drawn(kind: item.kind, points: points, styles: styles + texts.map { list.styles[$0.style] },
                         texts: texts.map(\.string), textPoints: texts.map(\.position), min: item.min, max: item.max,
                         outline: item.outline, depth: item.depth)
        }
    }
    return out
}

/// The list draws what a fresh build of `doc` draws, and its bookkeeping is consistent.
private func expectMatchesFreshBuild(_ list: PlanDisplayList, _ doc: StageDocument, _ context: String,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
    let fresh = PlanDisplayList.build(doc, projection: list.projection, objectCorners: allCorners(doc))
    let a = drawn(list), b = drawn(fresh)
    #expect(Set(a.keys) == Set(b.keys), "\(context): nodes drawn: extra \(Set(a.keys).subtracting(b.keys).map { doc.node($0)?.name ?? "gone" }), missing \(Set(b.keys).subtracting(a.keys).map { doc.node($0)?.name ?? "gone" })", sourceLocation: sourceLocation)
    for (id, items) in b {
        guard let mine = a[id] else { continue }
        let same = mine.count == items.count && zip(mine, items).allSatisfy { $0.matches($1) }
        #expect(same, "\(context): node \(doc.node(id)?.name ?? "?") draws differently: \(mine) vs \(items)", sourceLocation: sourceLocation)
    }
    // Live items: their elements carry their slot, the index finds them, removed slots it doesn't.
    let live = Set(list.itemsByNode.values.joined())
    for (i, item) in list.items.enumerated() {
        #expect(item.isRemoved != live.contains(i), "\(context): slot \(i) bookkeeping", sourceLocation: sourceLocation)
        guard !item.isRemoved else { continue }
        #expect(item.segments.allSatisfy { list.segments[$0].item == UInt32(i) }, sourceLocation: sourceLocation)
        #expect(item.texts.allSatisfy { list.texts[$0].item == i }, sourceLocation: sourceLocation)
        #expect(list.index.items(intersecting: item.min, item.max).contains(i), "\(context): index misses \(i)", sourceLocation: sourceLocation)
    }
    let removed = Set(list.items.indices.filter { list.items[$0].isRemoved })
    #expect(list.index.items(intersecting: SIMD2(-1e4, -1e4), SIMD2(1e4, 1e4)).allSatisfy { !removed.contains($0) },
            sourceLocation: sourceLocation)
    // Every element outside the live items is a hole.
    let usedSegments = list.items.filter { !$0.isRemoved }.reduce(0) { $0 + $1.segments.count }
    #expect(usedSegments + list.holes.segments == list.segments.count, "\(context): segment holes", sourceLocation: sourceLocation)
    let usedTexts = list.items.filter { !$0.isRemoved }.reduce(0) { $0 + $1.texts.count }
    #expect(usedTexts + list.holes.texts == list.texts.count, sourceLocation: sourceLocation)
    #expect(list.texts.filter { !PlanDisplayList.isHole(text: $0) }.count == fresh.texts.count, sourceLocation: sourceLocation)
}

@Suite("Drafting: incremental display list (PERF-02)")
@MainActor
struct PlanDisplayListUpdateTests {
    /// A store with lines, a group, boxes, texts, a symbol and its instances, and an attached dimension.
    func makeStore() throws -> (DocumentStore, LayerID, NodeID, NodeID) {
        var (doc, layer) = makeEmptyDoc()
        var wall: NodeID?
        for i in 0..<40 {
            let id = try doc.add(line(SIMD2(0, 0), SIMD2(1.5, 0.4), at: SIMD3(Double(i % 8) * 2, Double(i / 8) * 2, 0), layer: layer))
            if i == 0 { wall = id }
        }
        let g = try doc.add(group("Group", layer: layer, at: SIMD3(20, 0, 0)))
        for i in 0..<5 { try doc.insert(line(.zero, SIMD2(0.5, 0.5), at: SIMD3(0, Double(i), 0), layer: layer), into: .node(g)) }
        try doc.insert(StageNode(name: "Box", kind: .group, transform: StageTransform(translation: SIMD3(1, 1, 0)), layerID: layer), into: .node(g))
        for i in 0..<4 { try doc.add(StageNode(name: "Box", kind: .group, transform: StageTransform(translation: SIMD3(Double(i) * 3, -4, 0)), layerID: layer)) }
        let parentBox = try doc.add(StageNode(name: "Box", kind: .group, transform: StageTransform(translation: SIMD3(0, -8, 0)), layerID: layer))
        for i in 0..<3 { try doc.insert(line(.zero, SIMD2(0.3, 0), at: SIMD3(0, Double(i) * 0.3, 0), layer: layer), into: .node(parentBox)) }
        for i in 0..<5 {
            try doc.add(StageNode(name: "Text", kind: .annotation(Annotation(text: "Label \(i)", textHeight: 0.2)),
                                  transform: StageTransform(translation: SIMD3(Double(i), 12, 0)), layerID: layer))
        }
        let symbol = SymbolDefinition(name: "Chair")
        try doc.addSymbol(symbol)
        try doc.insert(StageNode(name: "Seat", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.circle(center: .zero, radius: 0.3)],
                                                                                              fillColor: StageColor(red: 1, green: 0, blue: 0)))),
                                 layerID: nil), into: .symbol(symbol.id))
        for i in 0..<3 {
            try doc.add(StageNode(name: "Chair", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)),
                                  transform: StageTransform(translation: SIMD3(Double(i), 15, 0)), layerID: layer))
        }
        let wallID = try #require(wall)
        let dim = LinearDimension(orientation: .aligned, start: SIMD2(0, 0), end: SIMD2(1.5, 0.4), offset: 0.5,
                                  startAnchor: .init(nodeID: wallID, curveIndex: 0, handle: .start),
                                  endAnchor: .init(nodeID: wallID, curveIndex: 0, handle: .end))
        let dimID = try doc.add(StageNode(name: "Dim", kind: .annotation(Annotation(text: "", textHeight: 0.15, dimension: dim)), layerID: layer))
        return (DocumentStore(document: doc), layer, wallID, dimID)
    }

    @Test(arguments: [7, 11, 2026] as [UInt64])
    func randomEditsMatchAFreshBuild(seed: UInt64) throws {
        let (store, layer, _, _) = try makeStore()
        var list = PlanDisplayList.build(store.document, projection: .top, objectCorners: allCorners(store.document))
        var rng = SplitMix(seed: seed)
        var rebuilds = 0, updates = 0
        for step in 0..<150 {
            let doc = store.document
            let ids = doc.sceneNodeIDs()
            let pick = ids[rng.next(ids.count)]
            var change: DocumentChange?
            switch rng.next(11) {
            case 0, 1:
                change = try Drafting.translateCommand([pick], by: SIMD3(rng.unit() * 3, rng.unit() * 3, 0), in: doc).map { try store.apply($0) }
            case 2:
                change = try store.apply(InsertNodeCommand(line(.zero, SIMD2(rng.unit(), 1), at: SIMD3(rng.unit() * 20, rng.unit() * 20, 0), layer: layer)))
            case 3:
                change = try store.apply(DeleteNodesCommand([pick]))
            case 4:
                // More or fewer segments than before.
                let curves: [Curve2D] = rng.next(2) == 0 ? [.circle(center: .zero, radius: 0.2 + rng.unit())]
                    : [.line(start: .zero, end: SIMD2(1, 0))]
                if case .geometry = doc.node(pick)?.kind {
                    change = try store.apply(EditNodeCommand(pick) { $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: curves))) })
                }
            case 5:
                change = try store.apply(EditNodeCommand(pick) { $0.isVisible.toggle() })
            case 6:
                let other = ids[rng.next(ids.count)]
                if other != pick, !doc.isAncestor(pick, of: other), !doc.isAncestor(other, of: pick) {
                    change = try store.apply(GroupCommand([pick, other]))
                }
            case 7:
                change = try store.undo()
            case 8:
                if case .annotation(var a) = doc.node(pick)?.kind, a.dimension == nil {
                    a.text = "Edited \(step) " + String(repeating: "x", count: rng.next(8))
                    let edited = a
                    change = try store.apply(EditNodeCommand(pick) { $0.kind = .annotation(edited) })
                }
            case 9:
                change = try store.redo()
            default:
                // A class edit changes every node in the class: a rebuild.
                var classes = doc.classes
                if var c = classes[StageClass.noneID] { c.color = StageColor(red: rng.unit(), green: 0.5, blue: 0.5); classes[c.id] = c }
                change = try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(classes: classes), actionName: "Class"))
            }
            guard let change else { continue }
            let now = store.document
            if let delta = list.update(now, change: change, objectCorners: { boxCorners(now, $0) }) {
                updates += 1
                if delta.wantsRebuild { list = PlanDisplayList.build(now, projection: .top, objectCorners: allCorners(now)) }
            } else {
                rebuilds += 1
                list = PlanDisplayList.build(now, projection: .top, objectCorners: allCorners(now))
            }
            expectMatchesFreshBuild(list, now, "step \(step)")
        }
        print("Incremental plan oracle (seed \(seed)): \(updates) updates, \(rebuilds) rebuilds")
        #expect(updates > 100, "most edits are incremental (\(updates) updates, \(rebuilds) rebuilds)")
    }

    @Test func oneEditIsOChanged() throws {
        var (doc, layer) = makeEmptyDoc()
        for i in 0..<10_000 {
            try doc.add(line(SIMD2(Double(i % 100) * 0.1, Double(i / 100) * 0.1), SIMD2(Double(i % 100) * 0.1 + 0.05, Double(i / 100) * 0.1), layer: layer))
        }
        let store = DocumentStore(document: doc)
        let ids = store.document.sceneRootIDs
        var list = PlanDisplayList.build(store.document, projection: .top)
        let segmentsBefore = list.segments.count

        // Move one line: one node, one item, one segment rewritten in place.
        let move = try #require(Drafting.translateCommand([ids[5]], by: SIMD3(0.3, 0, 0), in: store.document))
        var delta = try unwrap(list.update(after: try store.apply(move), in: store, objectCorners: { _ in nil }))
        #expect(list.lastUpdate.nodes == 1 && list.lastUpdate.items == 1 && list.lastUpdate.segments == 1)
        #expect(delta.segments == [list.items[list.items(of: ids[5])[0]].segments] && list.segments.count == segmentsBefore)

        // Grow it into a circle: appended, its old segment becomes a hole.
        let grow = try store.apply(EditNodeCommand(ids[5]) {
            $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: [.circle(center: .zero, radius: 0.5)])))
        })
        delta = try unwrap(list.update(store.document, change: grow, objectCorners: { _ in nil }))
        let grown = list.items[list.items(of: ids[5])[0]].segments
        #expect(list.lastUpdate.nodes == 1 && grown.lowerBound == segmentsBefore && list.holes.segments == 1)
        #expect(delta.segments.count == 2)

        // Delete one: its slot is emptied and reused by the next line drawn.
        let slot = list.items(of: ids[7])[0]
        _ = try unwrap(list.update(after: try store.apply(DeleteNodesCommand([ids[7]])), in: store, objectCorners: { _ in nil }))
        #expect(list.items[slot].isRemoved && list.lastUpdate.items == 1 && list.items(of: ids[7]).isEmpty)
        let added = line(.zero, SIMD2(0.1, 0.1), layer: layer)
        _ = try unwrap(list.update(after: try store.apply(InsertNodeCommand(added)), in: store, objectCorners: { _ in nil }))
        #expect(list.items(of: added.id) == [slot] && list.lastUpdate.nodes == 1)

        expectMatchesFreshBuild(list, store.document, "after edits")

        // A class edit is not done in place.
        var classes = store.document.classes
        classes[StageClass.noneID]?.color = StageColor(red: 1, green: 0, blue: 0)
        let tableChange = try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(classes: classes), actionName: "Class"))
        #expect(list.update(store.document, change: tableChange, objectCorners: { _ in nil }) == nil)
    }

    @Test func movingAnAnchorRedrawsItsDimension() throws {
        let (store, _, wall, dim) = try makeStore()
        var list = PlanDisplayList.build(store.document, projection: .top, objectCorners: allCorners(store.document))
        let move = try #require(Drafting.translateCommand([wall], by: SIMD3(0, 1, 0), in: store.document))
        let now = { store.document }
        _ = try unwrap(list.update(after: try store.apply(move), in: store, objectCorners: { boxCorners(now(), $0) }))
        #expect(list.lastUpdate.nodes == 2, "the wall and the dimension attached to it")
        expectMatchesFreshBuild(list, store.document, "dimension follows")
        let dimItem = list.items[list.items(of: dim)[0]]
        #expect(dimItem.min.y > 0.9)
        // Deleting the wall makes the dimension fall back to its stored points; undo brings it back.
        _ = try unwrap(list.update(after: try store.apply(DeleteNodesCommand([wall])), in: store, objectCorners: { boxCorners(now(), $0) }))
        expectMatchesFreshBuild(list, store.document, "wall deleted")
        _ = try unwrap(list.update(after: try unwrap(try store.undo()), in: store, objectCorners: { boxCorners(now(), $0) }))
        expectMatchesFreshBuild(list, store.document, "wall restored")
    }

    @Test func farAwayContentAndSymbolEditsRebuild() throws {
        let (store, layer, _, _) = try makeStore()
        var list = PlanDisplayList.build(store.document, projection: .top, objectCorners: allCorners(store.document))
        let far = try store.apply(InsertNodeCommand(line(.zero, SIMD2(1, 0), at: SIMD3(5_000, 0, 0), layer: layer)))
        #expect(list.update(store.document, change: far, objectCorners: { _ in nil }) == nil)
        let symbolID = try #require(store.document.symbol(named: "Chair")?.id)
        let seat = try #require(store.document.symbol(symbolID)?.rootNodeIDs.first)
        let edit = try store.apply(EditNodeCommand(seat) { $0.isVisible = false })
        #expect(list.update(store.document, change: edit, objectCorners: { _ in nil }) == nil)
        // Adding to or deleting from symbol content redraws every instance: a rebuild.
        let insert = try store.apply(InsertNodeCommand(line(.zero, SIMD2(0.2, 0.2), layer: nil), into: .symbol(symbolID)))
        #expect(list.update(store.document, change: insert, objectCorners: { _ in nil }) == nil)
        let delete = try store.apply(DeleteNodesCommand([seat]))
        #expect(list.update(store.document, change: delete, objectCorners: { _ in nil }) == nil)
        _ = list
    }

    @Test func aChildEditRedrawsItsParentsOutline() throws {
        let (store, _, _, _) = try makeStore()
        var list = PlanDisplayList.build(store.document, projection: .top, objectCorners: allCorners(store.document))
        let box = try #require(store.document.sceneRootIDs.first { id in store.document.node(id)?.name == "Box" && !(store.document.node(id)?.childIDs.isEmpty ?? true) })
        let child = try #require(store.document.node(box)?.childIDs.first)
        let change = try store.apply(EditNodeCommand(child) { $0.isVisible = false })
        #expect(!change.changed.contains(box))
        let now = store.document
        _ = try unwrap(list.update(now, change: change, objectCorners: { boxCorners(now, $0) }))
        expectMatchesFreshBuild(list, now, "child hidden")
    }

    @Test func drawingFromOneLineAsksForARebuildWhenTheIndexIsOutgrown() throws {
        var (doc, layer) = makeEmptyDoc()
        try doc.add(line(.zero, SIMD2(1, 0), layer: layer))
        let store = DocumentStore(document: doc)
        var list = PlanDisplayList.build(store.document, projection: .top)
        var asked = false
        for k in 0..<1_200 where !asked {
            let change = try store.apply(InsertNodeCommand(line(SIMD2(Double(k % 40), Double(k / 40)), SIMD2(Double(k % 40) + 0.5, Double(k / 40)), layer: layer)))
            asked = try unwrap(list.update(store.document, change: change, objectCorners: { _ in nil })).wantsRebuild
        }
        #expect(asked, "a 1-item grid stretched over a 40 m drawing")
    }

    @Test func manyHolesAskForARebuild() throws {
        var (doc, layer) = makeEmptyDoc()
        let id = try doc.add(line(.zero, SIMD2(1, 0), layer: layer))
        let store = DocumentStore(document: doc)
        var list = PlanDisplayList.build(store.document, projection: .top)
        var asked = false
        var rounds = 0
        for k in 0..<1_000 where !asked {
            // One more line each time never fits where it was.
            // (All in the same place, so the index's extent is not what asks.)
            let curves = (0...k + 1).map { _ in Curve2D.line(start: SIMD2(0, 0), end: SIMD2(1, 0)) }
            let change = try store.apply(EditNodeCommand(id) { $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: curves))) })
            rounds += 1
            asked = try unwrap(list.update(store.document, change: change, objectCorners: { _ in nil })).wantsRebuild
        }
        #expect(asked && list.holes.segments > 65_536, "after \(rounds) edits")
    }
}

struct Missing: Error {}

extension PlanDisplayList {
    /// `update` with the document as it is after `change` (arguments run left to right, so
    /// `update(store.document, change: try store.apply(…))` would pass the document before it).
    @MainActor mutating func update(after change: DocumentChange, in store: DocumentStore,
                         objectCorners: (NodeID) -> [SIMD3<Double>]?) -> Delta? {
        update(store.document, change: change, objectCorners: objectCorners)
    }
}
/// The value, or an error (a function, so mutating calls inside work, unlike in `#require`).
func unwrap<T>(_ value: T?, sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    guard let value else { Issue.record("unexpectedly nil", sourceLocation: sourceLocation); throw Missing() }
    return value
}

/// Small deterministic generator for the random edits.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func nextUInt() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(_ n: Int) -> Int { Int(nextUInt() % UInt64(n)) }
    mutating func unit() -> Double { Double(nextUInt() >> 11) / Double(1 << 53) }
}
