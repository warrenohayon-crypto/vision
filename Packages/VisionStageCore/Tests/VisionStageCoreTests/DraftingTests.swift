import Foundation
import simd
import Testing
@testable import VisionStageCore

private func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ tol: Double = 1e-9) -> Bool { simd_distance(a, b) <= tol }
private func curveNode(_ curves: [Curve2D], at t: SIMD3<Double> = .zero, rotation: Double = 0, layer: LayerID? = nil,
                       color: StageColor? = nil, weight: Double? = nil, fill: StageColor? = nil, id: NodeID = NodeID()) -> StageNode {
    StageNode(id: id, name: "Curves", kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves, strokeColor: color, fillColor: fill, lineWeight: weight))),
              transform: StageTransform(translation: t, rotationAboutZDegrees: rotation), layerID: layer)
}

@Suite("Drafting: curve geometry")
struct CurveGeometryTests {
    @Test func arcFlatteningStaysWithinTolerance() {
        let arc = Curve2D.arc(center: SIMD2(1, 2), radius: 3, startAngle: 350, endAngle: 80)
        let pts = arc.flattened(tolerance: 0.001)
        #expect(near(pts.first!, SIMD2(1, 2) + 3 * SIMD2(cos(350 * .pi / 180), sin(350 * .pi / 180))))
        #expect(near(pts.last!, SIMD2(1, 2) + 3 * SIMD2(cos(80 * .pi / 180), sin(80 * .pi / 180))))
        // Every chord's middle lies within the tolerance of the circle.
        for (a, b) in zip(pts, pts.dropFirst()) {
            #expect(abs(simd_distance((a + b) / 2, SIMD2(1, 2)) - 3) <= 0.001 + 1e-12)
            #expect(abs(simd_distance(a, SIMD2(1, 2)) - 3) < 1e-12)
        }
        // 90° sweep (350 → 80, counter-clockwise), not 270°.
        let swept = zip(pts, pts.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        #expect(abs(swept - 3 * .pi / 2) < 0.01)
    }

    @Test func closedCurvesRepeatTheirFirstPoint() {
        let square = Curve2D.polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)], isClosed: true)
        #expect(square.flattened().count == 5)
        #expect(square.isClosed)
        let circle = Curve2D.circle(center: .zero, radius: 1).flattened(tolerance: 0.01)
        #expect(near(circle.first!, circle.last!))
    }

    @Test func handlesAndBounds() {
        let arc = Curve2D.arc(center: .zero, radius: 2, startAngle: 0, endAngle: 90)
        #expect(near(arc.point(at: .start)!, SIMD2(2, 0)))
        #expect(near(arc.point(at: .end)!, SIMD2(0, 2), 1e-12))
        #expect(near(arc.point(at: .mid)!, SIMD2(repeating: 2 / 2.0.squareRoot()), 1e-12))
        #expect(near(arc.point(at: .center)!, .zero))
        #expect(arc.point(at: .vertex(0)) == nil)
        let b = arc.bounds
        #expect(near(b.min, .zero, 1e-6) && near(b.max, SIMD2(2, 2), 1e-6))
        let line = Curve2D.line(start: SIMD2(1, 1), end: SIMD2(3, 1))
        #expect(near(line.point(at: .mid)!, SIMD2(2, 1)))
        #expect(line.distance(to: SIMD2(2, 4)) == 3)
        #expect(line.translated(by: SIMD2(1, 1)) == .line(start: SIMD2(2, 2), end: SIMD2(4, 2)))
    }

    @Test func fillLoopsJoinChainsLikeTheDXFExporter() {
        // An L-shaped outline drawn as four lines and an arc, plus a circle on its own.
        let curves: [Curve2D] = [
            .line(start: SIMD2(0, 0), end: SIMD2(2, 0)),
            .arc(center: SIMD2(2, 1), radius: 1, startAngle: 270, endAngle: 90),
            .line(start: SIMD2(2, 2), end: SIMD2(0, 2)),
            .line(start: SIMD2(0, 2), end: SIMD2(0, 0)),
            .circle(center: SIMD2(10, 10), radius: 1),
            .line(start: SIMD2(5, 5), end: SIMD2(6, 6)),
        ]
        let loops = CurveMath.closedLoops(curves, tolerance: 0.0005)
        #expect(loops.count == 2)
        let area = abs(CurveMath.signedArea(loops[0]))
        #expect(abs(area - (4 + .pi / 2)) < 0.01)
    }

    @Test func triangulationCoversConcavePolygons() {
        // A U shape (concave), clockwise.
        let u: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(0, 3), SIMD2(1, 3), SIMD2(1, 1), SIMD2(2, 1), SIMD2(2, 3), SIMD2(3, 3), SIMD2(3, 0)]
        let tris = CurveMath.triangulate(u)
        #expect(tris.count == (u.count - 2) * 3)
        var area = 0.0
        for i in stride(from: 0, to: tris.count, by: 3) {
            area += abs(CurveMath.signedArea([u[tris[i]], u[tris[i + 1]], u[tris[i + 2]]]))
        }
        #expect(abs(area - abs(CurveMath.signedArea(u))) < 1e-9)
    }

    @Test func orthoAndTypedDistance() {
        #expect(Drafting.ortho(from: SIMD2(1, 1), to: SIMD2(4, 2)) == SIMD2(4, 1))
        #expect(Drafting.ortho(from: SIMD2(1, 1), to: SIMD2(1.5, -3)) == SIMD2(1, -3))
        #expect(near(Drafting.point(from: SIMD2(1, 1), toward: SIMD2(4, 5), length: 2.5), SIMD2(2.5, 3)))
    }
}

@Suite("Drafting: projections")
struct PlanProjectionTests {
    @Test func basesAreRightHandedAndFaceTheViewer() {
        for p in PlanProjection.allCases {
            #expect(simd_dot(p.right, p.up) == 0)
            #expect(simd_length(p.towardViewer) == 1)
        }
        #expect(PlanProjection.top.towardViewer == SIMD3(0, 0, 1))
        #expect(PlanProjection.front.towardViewer == SIMD3(0, -1, 0))   // the audience
        #expect(PlanProjection.side.towardViewer == SIMD3(1, 0, 0))     // stage left
    }

    @Test func elevationsAreNotMirrored() {
        // Stage left (+X) is right of the page from the audience; up is up.
        #expect(PlanProjection.front.project(SIMD3(2, 5, 3)) == SIMD2(2, 3))
        // From stage left, upstage (+Y) is to the right.
        #expect(PlanProjection.side.project(SIMD3(2, 5, 3)) == SIMD2(5, 3))
        #expect(PlanProjection.top.project(SIMD3(2, 5, 3)) == SIMD2(2, 5))
        // Page orientation is preserved: a counter-clockwise triangle facing the viewer stays
        // counter-clockwise on the page.
        for p in PlanProjection.allCases {
            let a = p.unproject(SIMD2(0, 0)), b = p.unproject(SIMD2(1, 0)), c = p.unproject(SIMD2(0, 1))
            let n = simd_cross(b - a, c - a)
            #expect(simd_dot(n, p.towardViewer) > 0)
            #expect(CurveMath.signedArea([p.project(a), p.project(b), p.project(c)]) > 0)
            #expect(p.depth(p.unproject(SIMD2(3, 4), depth: 7)) == 7)
        }
    }

    @Test func boxOutlinesInEachView() {
        // A 2 × 1 × 3 m box (X × Y × Z) at x 1…3, y 4…5, z 0…3.
        var corners: [SIMD3<Double>] = []
        for x in [1.0, 3] { for y in [4.0, 5] { for z in [0.0, 3] { corners.append(SIMD3(x, y, z)) } } }
        let id = NodeID()
        var doc = StageDocument()
        try? doc.insert(StageNode(id: id, name: "Box", kind: .group))
        for (p, size) in [(PlanProjection.top, SIMD2(2.0, 1.0)), (.front, SIMD2(2, 3)), (.side, SIMD2(1, 3))] {
            let list = PlanDisplayList.build(doc, projection: p, objectCorners: [id: corners])
            let item = list.items[0]
            #expect(item.kind == .object && item.outline.count == 4)
            #expect(near(item.max - item.min, size))
            #expect(list.segments.count == 4 && list.fillVertices.count == 6)
        }
    }

    @Test func pageMapTracksRotationAndFacing() {
        let t = StageTransform(translation: SIMD3(5, 6, 7), rotationAboutZDegrees: 90)
        let top = PlanProjection.top.pageMap(of: t)
        #expect(near(top.linear * SIMD2(1, 0), SIMD2(0, 1), 1e-12))
        #expect(top.offset == SIMD2(5, 6) && top.facing > 0.999)
        let front = PlanProjection.front.pageMap(of: t)
        #expect(abs(front.facing) < 1e-12)                 // the XY plane is edge-on from the front
        #expect(front.offset == SIMD2(5, 7))
    }
}

@Suite("Drafting: display list")
struct PlanDisplayListTests {
    @Test func curvesTextAndStyles() throws {
        var (doc, layer) = makeEmptyDoc()
        let red = StageColor(red: 1, green: 0, blue: 0)
        var cls = StageClass(name: "Lighting", color: StageColor(red: 0, green: 0, blue: 1), lineWeight: 0.5)
        doc.classes.upsert(cls)
        let lineID = try doc.add(curveNode([.line(start: .zero, end: SIMD2(2, 0))], at: SIMD3(1, 1, 0), layer: layer, color: red, weight: 0.35))
        var classed = curveNode([.circle(center: .zero, radius: 1)], at: SIMD3(10, 0, 0), layer: layer)
        classed.classID = cls.id
        let circleID = try doc.add(classed)
        let textID = try doc.add(StageNode(name: "Label", kind: .annotation(Annotation(text: "DSR", textHeight: 0.2)),
                                           transform: StageTransform(translation: SIMD3(0, 5, 0), rotationAboutZDegrees: 30), layerID: layer))
        let list = PlanDisplayList.build(doc, projection: .top)
        #expect(list.items.count == 3)
        #expect(list.items(of: lineID).count == 1 && list.items(of: circleID).count == 1)
        let line = list.items[list.items(of: lineID)[0]]
        #expect(line.segments.count == 1)
        let (a, b) = list.segment(line.segments.lowerBound)
        #expect(near(a, SIMD2(1, 1), 1e-5) && near(b, SIMD2(3, 1), 1e-5))
        #expect(list.styles[Int(list.segments[line.segments.lowerBound].style)] == .init(color: red, weight: 0.35))
        let circle = list.items[list.items(of: circleID)[0]]
        #expect(list.styles[Int(list.segments[circle.segments.lowerBound].style)] == .init(color: cls.color!, weight: 0.5))
        let text = try #require(list.texts.first)
        #expect(text.string == "DSR" && abs(text.angle - .pi / 6) < 1e-12 && abs(text.height - 0.2) < 1e-12)
        #expect(near(text.position, SIMD2(0, 5)))
        #expect(list.items[list.items(of: textID)[0]].kind == .text)

        // Class visibility hides the circle.
        cls.isVisible = false
        doc.classes.upsert(cls)
        let hidden = PlanDisplayList.build(doc, projection: .top)
        #expect(hidden.items(of: circleID).isEmpty && hidden.items.count == 2)
    }

    @Test func hiddenLayersAndNodesAreSkipped() throws {
        var (doc, layer) = makeEmptyDoc()
        let other = DesignLayer(name: "Hidden", isVisible: false)
        doc.layers.append(other)
        try doc.add(curveNode([.line(start: .zero, end: SIMD2(1, 0))], layer: other.id))
        var invisible = curveNode([.line(start: .zero, end: SIMD2(1, 0))], layer: layer)
        invisible.isVisible = false
        try doc.add(invisible)
        #expect(PlanDisplayList.build(doc, projection: .top).isEmpty)
    }

    @Test func symbolInstancesDrawTheirContentAsOneItem() throws {
        var (doc, layer) = makeEmptyDoc()
        let symbol = SymbolDefinition(name: "Chair")
        try doc.addSymbol(symbol)
        try doc.insert(curveNode([.line(start: .zero, end: SIMD2(1, 0)), .line(start: SIMD2(1, 0), end: SIMD2(1, 1))]), into: .symbol(symbol.id))
        try doc.insert(StageNode(name: "Seat", kind: .annotation(Annotation(text: "A", textHeight: 0.1))), into: .symbol(symbol.id))
        let a = try doc.add(StageNode(name: "Chair 1", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)),
                                      transform: StageTransform(translation: SIMD3(5, 0, 0), rotationAboutZDegrees: 90), layerID: layer))
        let list = PlanDisplayList.build(doc, projection: .top)
        let items = list.items(of: a)
        #expect(items.count == 1)
        let item = list.items[items[0]]
        #expect(item.segments.count == 2 && item.texts.count == 1)
        let (p, q) = list.segment(item.segments.lowerBound)
        #expect(near(p, SIMD2(5, 0), 1e-5) && near(q, SIMD2(5, 1), 1e-5))
        #expect(PlanDisplayList.isPurely2D(doc.node(a)!, in: doc))
        #expect(!PlanDisplayList.isPurely2D(StageNode(name: "Fixture", kind: .fixture(FixtureData())), in: doc))
    }

    @Test func fillsAreTriangulatedOnlyWhenFacingTheView() throws {
        var (doc, layer) = makeEmptyDoc()
        let square = Curve2D.polyline(points: [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 2), SIMD2(0, 2)], isClosed: true)
        try doc.add(curveNode([square], layer: layer, fill: StageColor(red: 0, green: 1, blue: 0)))
        let top = PlanDisplayList.build(doc, projection: .top)
        #expect(top.fillVertices.count == 6)
        #expect(top.segments.count == 4)
        let front = PlanDisplayList.build(doc, projection: .front)
        #expect(front.fillVertices.isEmpty)
        // Seen edge-on, the square collapses onto a line at its height.
        #expect(front.segments.allSatisfy { abs($0.a.y - $0.b.y) < 1e-6 })
    }

    @Test func pickingPrefersStrokesThenSmallestObject() throws {
        var (doc, layer) = makeEmptyDoc()
        let deck = try doc.add(group("Deck", layer: layer))
        let spot = try doc.add(group("Spot", layer: layer))
        let line = try doc.add(curveNode([.line(start: SIMD2(-5, 0), end: SIMD2(5, 0))], layer: layer))
        func box(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> [SIMD3<Double>] {
            [lo, SIMD3(hi.x, lo.y, lo.z), SIMD3(lo.x, hi.y, lo.z), SIMD3(hi.x, hi.y, hi.z)]
        }
        let list = PlanDisplayList.build(doc, projection: .top, objectCorners: [
            deck: box(SIMD3(-4, -4, 0), SIMD3(4, 4, 1)), spot: box(SIMD3(1, 1, 5), SIMD3(1.5, 1.5, 5.5)),
        ])
        #expect(list.pick(at: SIMD2(2, 0.01), tolerance: 0.05) == line)
        #expect(list.pick(at: SIMD2(1.2, 1.2), tolerance: 0.05) == spot)
        #expect(list.pick(at: SIMD2(-2, 2), tolerance: 0.05) == deck)
        #expect(list.pick(at: SIMD2(20, 20), tolerance: 0.05) == nil)
        // Objects are drawn far to near: the deck's outline before the flown spot's.
        let order = list.items.filter { $0.kind == .object }.map(\.nodeID)
        #expect(order == [deck, spot])
    }
}

@Suite("Drafting: snapping on the plan")
struct PlanSnappingTests {
    func doc() throws -> (StageDocument, NodeID, NodeID) {
        var (doc, layer) = makeEmptyDoc()
        // Two crossing lines (one in a rotated node) and an arc.
        let a = try doc.add(curveNode([.line(start: SIMD2(0, 0), end: SIMD2(4, 0))], layer: layer))
        let b = try doc.add(curveNode([.line(start: SIMD2(-2, 0), end: SIMD2(2, 0))], at: SIMD3(1, 0, 0), rotation: 90, layer: layer))
        try doc.add(curveNode([.arc(center: SIMD2(10, 0), radius: 2, startAngle: 0, endAngle: 180)], layer: layer))
        return (doc, a, b)
    }

    @Test func snapsToEndpointsMidpointsCentresAndIntersections() throws {
        let (doc, a, _) = try doc()
        let list = PlanDisplayList.build(doc, projection: .top)
        func snap(_ x: Double, _ y: Double, _ kinds: Set<SnapKind> = Set(SnapKind.allCases)) -> SnapCandidate? {
            list.snap(SIMD2(x, y), document: doc, settings: SnapSettings(enabledKinds: kinds, tolerance: 0.2, ranking: .priorityThenDistance))
        }
        let end = try #require(snap(4.1, 0.05))
        #expect(end.kind == .endpoint && end.point == SIMD3(4, 0, 0))
        let mid = try #require(snap(2.05, 0.1, [.midpoint]))
        #expect(mid.point == SIMD3(2, 0, 0))
        let x = try #require(snap(1.1, 0.1))
        #expect(x.kind == .intersection && simd_distance(x.point, SIMD3(1, 0, 0)) < 1e-9)
        let centre = try #require(snap(10.1, 0.1))
        #expect(centre.kind == .center && simd_distance(centre.point, SIMD3(10, 0, 0)) < 1e-9)
        let arcMid = try #require(snap(10.05, 1.9, [.midpoint]))
        #expect(simd_distance(arcMid.point, SIMD3(10, 2, 0)) < 1e-9)
        #expect(snap(6, 5) == nil)
        // A node being dragged doesn't snap to itself.
        let excluded = list.snap(SIMD2(4.1, 0.05), document: doc,
                                 settings: SnapSettings(enabledKinds: [.endpoint], tolerance: 0.2), excluding: [a])
        #expect(excluded == nil)
        // The snapped end maps back to the curve handle, for attaching dimensions.
        let anchor = try #require(list.anchor(at: SIMD2(end.point.x, end.point.y), owner: a, document: doc))
        #expect(anchor == LinearDimension.Anchor(nodeID: a, curveIndex: 0, handle: .end))
        #expect(list.anchor(at: SIMD2(1, 0), owner: a, document: doc) == nil)
    }

    @Test func gridSnapsInPageSpace() throws {
        let (doc, _, _) = try doc()
        let list = PlanDisplayList.build(doc, projection: .front)
        let s = SnapSettings(enabledKinds: [.grid], tolerance: 0.3, grid: SnapGrid(spacing: 0.5))
        let c = try #require(list.snap(SIMD2(7.1, 3.15), document: doc, settings: s))
        #expect(c.point == SIMD3(7, 3, 0))
    }

    @Test func elevationsSnapToProjectedGeometry() throws {
        var (doc, layer) = makeEmptyDoc()
        // A vertical line drawn in a node rotated to stand up (its XY plane is the XZ plane).
        let upright = StageTransform(matrix_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 3, 0, 1))))
        try doc.add(StageNode(name: "Upright", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(0, 0), end: SIMD2(0, 2.5))]))),
                              transform: upright, layerID: layer))
        let list = PlanDisplayList.build(doc, projection: .front)
        let c = try #require(list.snap(SIMD2(0.05, 2.45), document: doc, settings: SnapSettings(enabledKinds: [.endpoint], tolerance: 0.2)))
        #expect(simd_distance(c.point, SIMD3(0, 2.5, 0)) < 1e-9)
    }
}

@Suite("Drafting: dimensions")
struct DimensionTests {
    @Test func horizontalVerticalAndAlignedValues() {
        let s = SIMD2(0.0, 0.0), e = SIMD2(3.0, 4.0)
        let h = LinearDimension(orientation: .horizontal, start: s, end: e, offset: -1).geometry(textHeight: 0.1)
        #expect(abs(h.value - 3) < 1e-12)
        #expect(near(h.dimensionLine.0, SIMD2(0, -1)) && near(h.dimensionLine.1, SIMD2(3, -1)))
        let v = LinearDimension(orientation: .vertical, start: s, end: e, offset: 1).geometry(textHeight: 0.1)
        #expect(abs(v.value - 4) < 1e-12)
        // Vertical: normal is −X, so a positive offset is to the left.
        #expect(near(v.dimensionLine.0, SIMD2(-1, 0)) && near(v.dimensionLine.1, SIMD2(-1, 4)))
        #expect(abs(v.textAngle - .pi / 2) < 1e-12)
        let a = LinearDimension(orientation: .aligned, start: s, end: e, offset: 0.5).geometry(textHeight: 0.1)
        #expect(abs(a.value - 5) < 1e-12)
        #expect(a.extensionLines.count == 2 && a.ticks.count == 2)
        // The offset that goes through a point puts the line through it.
        let o = LinearDimension.offset(.aligned, start: s, end: e, through: SIMD2(-4, 3))
        #expect(abs(o - 5) < 1e-12)
    }

    @Test func textIsNeverUpsideDown() {
        let g = LinearDimension(orientation: .aligned, start: SIMD2(3, 0), end: SIMD2(0, 0), offset: 1).geometry(textHeight: 0.1)
        #expect(abs(g.textAngle) < 1e-12)
    }

    @Test func labelsUseDocumentUnitsAndOverrides() {
        var dim = LinearDimension(orientation: .horizontal, start: .zero, end: SIMD2(2.5, 0), offset: 1)
        #expect(dim.label(for: 2.5, units: DocumentUnits(displayUnit: .millimeter)) == "2500 mm")
        dim.textOverride = "<> clear"
        #expect(dim.label(for: 2.5, units: DocumentUnits(displayUnit: .meter, displayPrecision: 2)).hasSuffix("clear"))
    }

    @Test func attachedDimensionFollowsGeometryAndFallsBackWhenDeleted() throws {
        var (doc, layer) = makeEmptyDoc()
        let wall = try doc.add(curveNode([.line(start: SIMD2(0, 0), end: SIMD2(4, 0))], layer: layer))
        let dim = LinearDimension(orientation: .aligned, start: SIMD2(0, 0), end: SIMD2(4, 0), offset: 1,
                                  startAnchor: .init(nodeID: wall, curveIndex: 0, handle: .start),
                                  endAnchor: .init(nodeID: wall, curveIndex: 0, handle: .end))
        let dimID = try doc.add(StageNode(name: "Dim", kind: .annotation(Annotation(text: "4000", textHeight: 0.15, dimension: dim)), layerID: layer))
        #expect(abs(try #require(doc.resolvedDimension(dimID)).geometry.value - 4) < 1e-12)

        // Stretch the wall: the dimension reads the new length without being edited.
        try doc.updateNode(wall) { $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(0, 0), end: SIMD2(6, 0))]))) }
        let stretched = try #require(doc.resolvedDimension(dimID))
        #expect(abs(stretched.geometry.value - 6) < 1e-12 && stretched.label == "6000 mm")
        // Move it: still 6 m, drawn at the new place.
        let move = try #require(Drafting.translateCommand([wall], by: SIMD3(0, 2, 0), in: doc))
        _ = try move.apply(to: &doc)
        let moved = try #require(doc.resolvedDimension(dimID))
        #expect(near(moved.geometry.measured.0, SIMD2(0, 2), 1e-12))
        let list = PlanDisplayList.build(doc, projection: .top)
        let item = list.items[list.items(of: dimID)[0]]
        #expect(item.kind == .dimension && list.texts[item.texts.lowerBound].string == "6000 mm")

        // Delete the wall: the stored points take over (4 m).
        _ = try doc.removeNode(wall)
        let fallback = try #require(doc.resolvedDimensionPoints(dimID))
        #expect(!fallback.startAttached && !fallback.endAttached)
        #expect(abs(try #require(doc.resolvedDimension(dimID)).geometry.value - 4) < 1e-12)
    }

    @Test func movingAnAttachedDimensionMovesItsLineAndUndoes() throws {
        var (doc, layer) = makeEmptyDoc()
        let wall = try doc.add(curveNode([.line(start: SIMD2(0, 0), end: SIMD2(4, 0))], layer: layer))
        let dim = LinearDimension(orientation: .horizontal, start: SIMD2(0, 0), end: SIMD2(4, 0), offset: 1,
                                  startAnchor: .init(nodeID: wall, curveIndex: 0, handle: .start),
                                  endAnchor: .init(nodeID: wall, curveIndex: 0, handle: .end))
        let dimID = try doc.add(StageNode(name: "Dim", kind: .annotation(Annotation(text: "", textHeight: 0.15, dimension: dim)),
                                          transform: StageTransform(translation: SIMD3(0, 0, 0)), layerID: layer))
        let before = doc
        // Drag up 0.5 and right 3: the line moves up, the ends stay on the wall, the node stays put.
        let move = try #require(Drafting.translateCommand([dimID], by: SIMD3(3, 0.5, 0), in: doc))
        let applied = try move.apply(to: &doc)
        let moved = try #require(doc.resolvedDimension(dimID))
        #expect(abs(moved.geometry.value - 4) < 1e-12)
        #expect(near(moved.geometry.measured.0, SIMD2(0, 0), 1e-12))
        #expect(doc.node(dimID)?.transform == before.node(dimID)?.transform)
        guard case .annotation(let a) = doc.node(dimID)?.kind else { Issue.record("not an annotation"); return }
        #expect(abs((a.dimension?.offset ?? 0) - 1.5) < 1e-12)
        _ = try applied.inverse.apply(to: &doc)
        #expect(doc.node(dimID) == before.node(dimID))
        // A free dimension still moves as a whole.
        let free = try doc.add(StageNode(name: "Free", kind: .annotation(Annotation(text: "", textHeight: 0.15,
            dimension: LinearDimension(orientation: .horizontal, start: .zero, end: SIMD2(2, 0), offset: 1))), layerID: layer))
        _ = try #require(Drafting.translateCommand([free], by: SIMD3(1, 1, 0), in: doc)).apply(to: &doc)
        #expect(doc.node(free)?.transform.translation == SIMD3(1, 1, 0))
    }
}

@Suite("Drafting: model")
struct DraftingModelTests {
    @Test func optionalFieldsAreLeftOutWhenNil() throws {
        let json = try jsonString(CurveSet(curves: [.line(start: .zero, end: SIMD2(1, 0))]))
        #expect(!json.contains("lineWeight"))
        #expect(!(try jsonString(Annotation(text: "A"))).contains("dimension"))
        #expect(!(try jsonString(StageClass(name: "A"))).contains("lineWeight"))
    }

    @Test func dimensionsAndWeightsRoundTrip() throws {
        let dim = LinearDimension(orientation: .vertical, start: SIMD2(1, 2), end: SIMD2(3, 4), offset: -0.5,
                                  startAnchor: .init(nodeID: NodeID(), curveIndex: 2, handle: .vertex(3)), textOverride: "<> max")
        let a = Annotation(text: "2000", textHeight: 0.2, dimension: dim)
        #expect(try jsonRoundTrip(a) == a)
        let set = CurveSet(curves: [.circle(center: .zero, radius: 1)], lineWeight: 0.35)
        #expect(try jsonRoundTrip(set) == set)
        let cls = StageClass(name: "Scenic", lineWeight: 0.7)
        #expect(try jsonRoundTrip(cls) == cls)
    }

    @Test func translateCommandMovesInWorldWhateverTheParent() throws {
        var (doc, layer) = makeEmptyDoc()
        let parent = try doc.add(StageNode(name: "Rotated", kind: .group, transform: StageTransform(translation: SIMD3(1, 1, 0), rotationAboutZDegrees: 90), layerID: layer))
        let child = try doc.add(curveNode([.line(start: .zero, end: SIMD2(1, 0))]), under: parent)
        let before = try #require(doc.worldTransform(of: child)).translation
        let cmd = try #require(Drafting.translateCommand([child], by: SIMD3(2, 0, 0), in: doc))
        let applied = try cmd.apply(to: &doc)
        #expect(approx(try #require(doc.worldTransform(of: child)).translation, before + SIMD3(2, 0, 0), 1e-12))
        _ = try applied.inverse.apply(to: &doc)
        #expect(approx(try #require(doc.worldTransform(of: child)).translation, before, 1e-12))
    }
}

/// Timing for the report: `DRAFTING_PERF=1 swift test -c release --filter DraftingPerformance`.
/// Keeps a value alive where the optimizer can't see it is unused.
@inline(never) func keepAlive<T>(_ value: T) { withExtendedLifetime(value) {} }

@Suite("Drafting: performance", .enabled(if: ProcessInfo.processInfo.environment["DRAFTING_PERF"] != nil))
@MainActor
struct DraftingPerformanceTests {
    /// 150,000 line nodes as a DXF import makes them (one node per LINE, 20 layers), plus 1,000 texts.
    @Test func displayListFor150kLines() throws {
        var doc = StageDocument()
        let layers = (0..<20).map { DesignLayer(name: "L\($0)") }
        doc.layers = layers
        for i in 0..<150_000 {
            let x = Double(i % 500) * 0.1, y = Double(i / 500) * 0.1
            try doc.insert(StageNode(name: "Line", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(x, y), end: SIMD2(x + 0.5, y + 0.3))]))),
                                     layerID: layers[i % 20].id))
        }
        for i in 0..<1_000 {
            try doc.insert(StageNode(name: "T", kind: .annotation(Annotation(text: "Text \(i)", textHeight: 0.1)),
                                     transform: StageTransform(translation: SIMD3(Double(i % 50), Double(i / 50), 0)), layerID: layers[0].id))
        }
        let clock = ContinuousClock()
        var list = PlanDisplayList()
        let build = clock.measure { list = PlanDisplayList.build(doc, projection: .top) }
        #expect(list.segments.count == 150_000 && list.texts.count == 1_000)
        let front = clock.measure { _ = PlanDisplayList.build(doc, projection: .front) }
        var picked: NodeID?
        let pick = clock.measure { for k in 0..<100 { picked = list.pick(at: SIMD2(Double(k) * 0.3, 10), tolerance: 0.02) } }
        var snapped: SnapCandidate?
        let settings = SnapSettings(tolerance: 0.05, grid: SnapGrid(spacing: 0.5), ranking: .priorityThenDistance)
        let snap = clock.measure { for k in 0..<100 { snapped = list.snap(SIMD2(Double(k) * 0.3 + 0.01, 10.02), document: doc, settings: settings) } }
        print("Drafting perf (150k lines + 1k texts): display list top \(build), front \(front); 100 picks \(pick); 100 snaps \(snap); \(list.styles.count) styles")

        // PERF-02: one edit updates the list in place instead of rebuilding it.
        let store = DocumentStore(document: doc)
        let ids = Array(store.document.sceneRootIDs.prefix(20))
        var updates: [Duration] = []
        for (k, id) in ids.enumerated() {
            let move = try #require(Drafting.translateCommand([id], by: SIMD3(0.05 * Double(k + 1), 0, 0), in: store.document))
            let change = try store.apply(move)
            let document = store.document
            updates.append(clock.measure { _ = list.update(document, change: change, objectCorners: { _ in nil }) })
            #expect(list.lastUpdate.nodes == 1 && list.lastUpdate.segments == 1)
        }
        // The same with a copy of the list alive (as a view would hold it): copy-on-write copies the arrays.
        var shared: [Duration] = []
        for (k, id) in ids.enumerated() {
            let held = list
            let move = try #require(Drafting.translateCommand([id], by: SIMD3(0, 0.05 * Double(k + 1), 0), in: store.document))
            let change = try store.apply(move)
            let document = store.document
            shared.append(clock.measure { _ = list.update(document, change: change, objectCorners: { _ in nil }) })
            keepAlive(held)
        }
        // Moving 2,000 lines at once (`maxNodes`, the most done in place on the main thread).
        let many = Array(store.document.sceneRootIDs.prefix(2_000))
        let bulk = try #require(Drafting.translateCommand(many, by: SIMD3(0, 0.01, 0), in: store.document))
        let bulkChange = try store.apply(bulk)
        let bulkDocument = store.document
        var bulkDelta: PlanDisplayList.Delta?
        let bulkTime = clock.measure { bulkDelta = list.update(bulkDocument, change: bulkChange, objectCorners: { _ in nil }) }
        #expect(bulkDelta != nil && list.lastUpdate.nodes == 2_000)
        let median = { (d: [Duration]) in d.sorted()[d.count / 2] }
        print("Drafting perf (150k lines): single-edit update median \(median(updates)) (rebuild \(build)); with a copy held \(median(shared)); 2,000-line move \(bulkTime)")
        _ = (picked, snapped)
    }
}
