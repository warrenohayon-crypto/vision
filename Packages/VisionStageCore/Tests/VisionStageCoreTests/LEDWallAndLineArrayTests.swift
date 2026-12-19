import Foundation
import Testing
import simd
@testable import VisionStageCore

@Suite("Parametric LED wall (D1-02)")
struct LEDWallTests {
    let bp2 = LEDCabinets.cabinet(ProductCatalog.bundled.product(id: "roe-visual-black-pearl-bp2v2-0-5-0-5")!)

    // MARK: Geometry

    @Test func flatWallIsCentredAndStraight() {
        let l = LEDWallLayout(LEDWallParameters(columns: 8, rows: 5))
        #expect(l.columns.count == 8)
        #expect(abs(l.columns.first!.left.x + 2) < 1e-9 && abs(l.columns.last!.right.x - 2) < 1e-9)
        #expect(l.columns.allSatisfy { abs($0.left.y) < 1e-9 && abs($0.right.y) < 1e-9 })
        #expect(l.radius == nil)
        #expect(abs(l.overallWidth - 4) < 1e-9 && abs(l.overallDepth - 0.08) < 1e-9)
        #expect(abs(l.faceHeight - 2.5) < 1e-9 && abs(l.cabinetTop - 3.5) < 1e-9)
        #expect(abs(l.topHeight - 3.6) < 1e-9)        // header bar on top of a flown wall
    }

    @Test func curvedWallJointsLieOnTheArc() throws {
        for (angle, columns) in [(5.0, 12), (-7.5, 9), (15.0, 24)] {
            let l = LEDWallLayout(LEDWallParameters(columns: columns, rows: 2, curveAngle: angle))
            let r = try #require(l.radius)
            #expect(abs(r - 0.5 / (2 * sin(abs(angle) * .pi / 360))) < 1e-9)
            // The circle's centre is on the Y axis: in front of a concave wall, behind a convex one.
            let joints = [l.columns[0].left] + l.columns.map(\.right)
            let mid = joints[joints.count / 2]
            // The origin is the middle joint (even count) or the middle of the middle chord (odd).
            let toCentre = columns % 2 == 0 ? r : r * cos(abs(angle) * .pi / 360)
            let centre = SIMD2<Double>(0, angle > 0 ? -toCentre : toCentre)
            for j in joints { #expect(abs(simd_distance(j, centre) - r) < 1e-6) }
            // Every column keeps the cabinet width; neighbours turn by the angle.
            for c in l.columns { #expect(abs(simd_distance(c.left, c.right) - 0.5) < 1e-9) }
            for (a, b) in zip(l.columns, l.columns.dropFirst()) { #expect(abs((b.heading - a.heading) - angle) < 1e-9) }
            // Symmetric about x = 0; a concave wall's ends come towards the audience (−Y).
            #expect(abs(joints.first!.x + joints.last!.x) < 1e-9)
            if angle > 0 { #expect(joints.first!.y < mid.y - 0.01) } else { #expect(joints.first!.y > mid.y + 0.01) }
        }
    }

    // MARK: Derived figures

    @Test func derivedFiguresOfACatalogWall() throws {
        let p = LEDWallParameters(cabinet: bp2, columns: 12, rows: 7, mounting: .flown)
        let s = p.summary
        #expect(bp2.pitch == 2.84)
        #expect(bp2.pixelsWide == 176 && bp2.pixelsHigh == 176)
        #expect(s.cabinetCount == 84)
        #expect(s.pixelWidth == 12 * 176 && s.pixelHeight == 7 * 176)
        #expect(abs(s.faceWidth - 6) < 1e-9 && abs(s.faceHeight - 3.5) < 1e-9)
        #expect(abs(s.cabinetWeight - 84 * 9.4) < 1e-9)
        #expect(abs(s.riggingWeight - 12 * 0.5 * LEDWallLayout.headerKilogramsPerMetre) < 1e-9)
        #expect(abs(s.totalWeight! - (84 * 9.4 + 48)) < 1e-9)
        #expect(abs(s.maxPower - 84 * 190) < 1e-9)
        #expect(abs(s.typicalPower - 84 * (190.0 / 3).rounded()) < 1e-9)
        #expect(s.aspectLabel == "12:7")
        let hd = LEDWallParameters(columns: 16, rows: 9).summary     // generic 500 × 500 at 3.9 mm
        #expect(hd.aspectLabel == "16:9")
        #expect(hd.pixelWidth == 16 * 128 && hd.pixelHeight == 9 * 128)
    }

    @Test func groundStackedWallStandsOnItsBase() {
        let l = LEDWallLayout(LEDWallParameters(columns: 5, rows: 3, mounting: .groundStacked, bottomHeight: 0))
        #expect(abs(l.cabinetBottom - LEDWallParameters.baseHeight) < 1e-9)
        let kinds = l.rigging.map(\.kind)
        #expect(kinds == [.groundBar, .groundBrace])
        #expect(l.rigging[1].count == 3)
        let bounds = try! #require(l.model.solidBounds)
        #expect(abs(bounds.min.z) < 1e-6)   // the base sits on the floor; the braces stay above it
    }

    @Test func catalogPanelsArePitchedCabinetsNotAssembledScreens() {
        let panels = LEDCabinets.catalogPanels()
        #expect(!panels.isEmpty)
        #expect(!panels.contains { $0.brand == "Generic" })
        #expect(LEDCabinets.pitch(of: ProductCatalog.bundled.product(id: "absen-polaris-pl3-9-0-5-1")!) == 3.9)
        // No pitch in the specs: the default pitch.
        let vanish = LEDCabinets.cabinet(ProductCatalog.bundled.product(id: "roe-visual-vanish-v8t-1-1")!)
        #expect(vanish.pitch == LEDCabinets.defaultPitch)
    }

    // MARK: Storage and commands

    @Test func parametersRoundTripAndOlderScreensStaySimple() throws {
        let p = LEDWallParameters(cabinet: bp2, columns: 10, rows: 6, curveAngle: 4, mounting: .groundStacked, bottomHeight: 0.6,
                                  content: "show.mp4")
        let object = p.parametricObject
        #expect(object.catalogProductID == bp2.id)
        #expect(object.parameters["quantity"] == .int(60))
        #expect(object.parameters["hung"] == .bool(false))
        #expect(LEDWallParameters(object) == p)
        #expect(p.contentKind == .video && LEDWallParameters(content: "a.png").contentKind == .image)
        let generic = LEDWallParameters().parametricObject
        #expect(generic.catalogProductID == nil)
        let legacy = ParametricObject(typeID: .videoScreen, parameters: ["width": .length(6)], catalogProductID: "generique-mur-led-6-3-5-m")
        #expect(LEDWallParameters(legacy) == nil)
        #expect(LEDWallParameters.canConvert(legacy))
        let converted = LEDWallParameters(converting: legacy)
        #expect(converted.columns == 12 && converted.rows == 7)
        let screen = ParametricObject(typeID: .videoScreen, catalogProductID: "fast-fold-ecran-16-9-4-2-25-m")
        #expect(!LEDWallParameters.canConvert(screen))
    }

    @MainActor @Test func setLEDWallIsOneUndoStep() throws {
        var (doc, layer) = makeEmptyDoc()
        let node = LEDWallParameters().makeNode(name: "Wall", layerID: layer)
        try doc.add(node)
        let store = DocumentStore(document: doc)
        var wider = LEDWallParameters(); wider.columns = 12
        try store.apply(SetNodeValuesCommand.setLEDWall(wider, of: [node.id], in: store.document), coalescingKey: "wall")
        var catalogWall = wider; catalogWall.cabinet = bp2
        try store.apply(SetNodeValuesCommand.setLEDWall(catalogWall, of: [node.id], in: store.document), coalescingKey: "wall")
        store.endCoalescing()
        let p = store.document.node(node.id)!.kind.parametric!
        #expect(LEDWallParameters(p) == catalogWall && p.catalogProductID == bp2.id)
        try store.undo()
        #expect(store.document.node(node.id) == node)
    }

    @Test func modelHasFacesForContentAndPlanDetail() {
        let l = LEDWallLayout(LEDWallParameters(columns: 4, rows: 2, curveAngle: 6))
        let m = l.model
        #expect(m.contentFaces.count == 4)
        #expect(m.contentFaces.first!.u == 0...0.25 && m.contentFaces.last!.u == 0.75...1)
        #expect(m.planSegments.count == 4 * 2 + 2)
        let mesh = m.mesh(name: "Wall")
        #expect(mesh.parts.count == m.solidMaterials.count && mesh.parts.count == 3)
        #expect(mesh.dataIssues.isEmpty)
    }
}

@Suite("Parametric line array (D1-02)")
struct LineArrayTests {
    let k2 = LineArrayCatalog.box(id: "l-acoustics-k2")!

    @Test func splaysAccumulateDownTheArray() {
        let p = LineArrayParameters(box: k2, count: 4, frame: nil, splays: [0, 2, 3, 5], trimHeight: 10, siteAngle: -1)
        let l = LineArrayLayout(p)
        #expect(l.boxes.map(\.tilt) == [-1, 1, 4, 9])
        // Each box hangs from the front bottom edge of the one above.
        for (a, b) in zip(l.boxes, l.boxes.dropFirst()) {
            let t = a.tilt * .pi / 180
            let expected = a.hinge + SIMD3(0, sin(t), -cos(t)) * k2.height
            #expect(simd_distance(b.hinge, expected) < 1e-9)
        }
        #expect(abs(l.boxes[0].hinge.z - 10) < 1e-9)           // no frame: the top box hangs at the trim
        #expect(abs(l.totalLength - 4 * 0.35) < 1e-9)
        // Axis of a box tilted θ: (0, −cos θ, −sin θ).
        let axis = l.boxes[3].axis
        #expect(abs(axis.y + cos(9 * .pi / 180)) < 1e-9 && abs(axis.z + sin(9 * .pi / 180)) < 1e-9)
    }

    @Test func derivedFiguresWithAFrame() throws {
        let frame = LineArrayCatalog.defaultFrame(for: k2)
        #expect(frame.id == "l-acoustics-k2-bump")
        let p = LineArrayParameters(box: k2, count: 12, frame: frame, splays: Array(repeating: 0, count: 12), trimHeight: 12)
        let s = p.summary
        // Straight hang: the bottom is the trim minus the frame and twelve boxes.
        #expect(abs(s.bottomHeight - (12 - 0.15 - 12 * 0.35)) < 1e-9)
        #expect(abs(s.totalLength - 4.2) < 1e-9)
        #expect(abs(s.boxWeight - 12 * 56) < 1e-9 && s.frameWeight == 45)
        #expect(abs(s.totalWeight! - (12 * 56 + 45)) < 1e-9)
        #expect(s.power == 0)                              // passive boxes
        // A level hang aims at the horizon: the top box's axis never lands, so the aim stops at the limit.
        #expect(abs(s.aimDistance - p.coverageDistance) < 1e-6)
    }

    @Test func coverageLandsOnTheListeningPlane() {
        let p = LineArrayParameters(box: k2, count: 3, frame: nil, splays: [0, 5, 5], trimHeight: 8, siteAngle: 5,
                                    listenerHeight: 1.2, coverageDistance: 100)
        let l = LineArrayLayout(p)
        for box in l.boxes {
            // Lower edge of the fan: tilt + half the dispersion.
            let t = (box.tilt + 5) * .pi / 180
            let s = (box.acousticCentre.z - 1.2) / sin(t)
            #expect(abs(box.coverageNear.z - 1.2) < 1e-9)
            #expect(abs(box.coverageNear.y - (box.acousticCentre.y - s * cos(t))) < 1e-9)
        }
        // The top box is aimed furthest; coverage starts under the bottom box.
        #expect(l.coverageEnd > l.coverageStart)
        #expect(abs(l.aimPoint.z - 1.2) < 1e-9)
        #expect(l.aimDistance > l.coverageStart && l.aimDistance < l.coverageEnd)
    }

    @Test func storageRoundTripAndOlderHangs() throws {
        let p = LineArrayParameters(box: k2, count: 6, frame: LineArrayCatalog.defaultFrame(for: k2), splays: [0, 1, 2, 3, 4, 5],
                                    trimHeight: 11, siteAngle: -2, showsCoverage: false)
        let object = p.parametricObject
        #expect(object.catalogProductID == k2.id && object.parameters["quantity"] == .int(6) && object.parameters["hung"] == .bool(true))
        #expect(LineArrayParameters(object) == p)
        // Splays are padded or cut to the box count.
        var short = p; short.count = 8
        #expect(short.clamped.splays == [0, 1, 2, 3, 4, 5, 5, 5])
        let legacy = ParametricObject(typeID: .product, parameters: ["quantity": .int(10), "hung": .bool(true)], catalogProductID: k2.id)
        #expect(LineArrayParameters(legacy) == nil && LineArrayParameters.canConvert(legacy))
        let converted = LineArrayParameters(converting: legacy)
        #expect(converted.count == 10 && converted.box == k2 && converted.frame?.id == "l-acoustics-k2-bump")
        #expect(!LineArrayParameters.canConvert(ParametricObject(typeID: .product, catalogProductID: "l-acoustics-k2-bump")))
    }

    @Test func coverageIsAnOverlayLeftOutOfTheMesh() {
        let on = LineArrayLayout(LineArrayParameters(box: k2, count: 4))
        let off = LineArrayLayout(LineArrayParameters(box: k2, count: 4, showsCoverage: false))
        #expect(on.model.primitives.contains { $0.role == .overlay })
        #expect(!off.model.primitives.contains { $0.role == .overlay })
        #expect(on.model.mesh(name: "A").positions == off.model.mesh(name: "A").positions)
    }
}

@Suite("LED walls and line arrays in reports (D1-02)")
struct ParametricD1_02ReportTests {
    @Test func equipmentListAndTotalsCountCabinetsBoxesAndRigging() throws {
        var (doc, layer) = makeEmptyDoc()
        let bp2 = LEDCabinets.cabinet(ProductCatalog.bundled.product(id: "roe-visual-black-pearl-bp2v2-0-5-0-5")!)
        try doc.add(LEDWallParameters(cabinet: bp2, columns: 4, rows: 3).makeNode(name: "Wall", layerID: layer))
        try doc.add(LEDWallParameters(columns: 2, rows: 2, mounting: .groundStacked).makeNode(name: "Side", layerID: layer))
        let k2 = LineArrayCatalog.box(id: "l-acoustics-k2")!
        try doc.add(LineArrayParameters(box: k2, count: 10, frame: LineArrayCatalog.defaultFrame(for: k2)).makeNode(name: "PA L", layerID: layer))
        let list = EquipmentList(document: doc)

        #expect(list.ledCabinets.count == 2)
        #expect(list.ledCabinets.first { $0.product == nil }?.count == 4)
        #expect(list.ledCabinets.first { $0.product?.id == bp2.id }?.count == 12)
        #expect(list.lineArrayBoxes.map(\.count) == [10])
        #expect(list.parametricRigging.map(\.kind) == [.ledHeaderBar, .ledGroundBar, .ledGroundBrace, .lineArrayFrame])
        #expect(list.products.first { $0.product.id == bp2.id }?.counts.quantity == 12)
        #expect(list.products.first { $0.product.id == k2.id }?.counts.quantity == 10)
        #expect(list.products.first { $0.product.id == "l-acoustics-k2-bump" }?.counts.quantity == 1)
        #expect(list.uncatalogued.isEmpty)

        let items = StageItems.items(in: doc)
        let weights = items.compactMap(\.totalWeight)
        #expect(weights.count == 3)
        #expect(abs(list.totals.totalWeight - weights.reduce(0, +)) < 1e-9)
        let wall = try #require(items.first { $0.node.name == "Wall" })
        #expect(wall.isFlown && wall.category == .video)
        #expect(abs(wall.totalWeight! - (12 * 9.4 + 4 * 0.5 * LEDWallLayout.headerKilogramsPerMetre)) < 1e-9)
        let wallPower = try #require(wall.totalPower)
        #expect(abs(wallPower - 12 * 190) < 1e-9)
        let side = try #require(items.first { $0.node.name == "Side" })
        #expect(!side.isFlown && side.totalPower == 4 * 200 && side.typicalPower == 4 * 67)
        let pa = try #require(items.first { $0.node.name == "PA L" })
        #expect(pa.isFlown && pa.category == .audio && pa.totalPower == nil && pa.units == 10)
        #expect(list.totals.totalPower == 12 * 190 + 4 * 200)
        #expect(list.totals.itemsWithoutPower == 1)
    }

    @Test func objectsSurviveSaveAndReopen() throws {
        var (doc, layer) = makeEmptyDoc()
        let wall = LEDWallParameters(columns: 6, rows: 4, curveAngle: -3, content: "loop.mov").makeNode(name: "Wall", layerID: layer)
        let array = LineArrayParameters(count: 9, trimHeight: 10, siteAngle: -1.5).makeNode(name: "PA", position: [-8, 2, 0], layerID: layer)
        try doc.add(wall); try doc.add(array)
        let dir = try TempDirectory()
        let url = dir.url.appendingPathComponent("d102.vstage")
        try VStageWriter(appVersion: "test").write(VStagePackage(document: doc, textures: ["loop.mov": Data([1, 2, 3])]), to: url)
        let result = try VStageReader().read(contentsOf: url)
        #expect(result.problems.isEmpty)
        #expect(result.package.document.node(wall.id) == wall && result.package.document.node(array.id) == array)
        #expect(result.package.textures["loop.mov"] == Data([1, 2, 3]))
    }

    @Test func planShowsTheCurvedFaceAndTheAimingLine() throws {
        var (doc, layer) = makeEmptyDoc()
        let wall = LEDWallParameters(columns: 10, rows: 2, curveAngle: 8).makeNode(name: "Wall", position: [0, 5, 0], layerID: layer)
        let array = LineArrayParameters(count: 6).makeNode(name: "PA", position: [-6, 0, 0], layerID: layer)
        try doc.add(wall); try doc.add(array)
        let box: [SIMD3<Double>] = [[-1, -1, 0], [1, -1, 0], [1, 1, 0], [-1, 1, 0]]
        let corners = [wall.id: box.map { $0 + [0, 5, 0] }, array.id: box.map { $0 + [-6, 0, 0] }]
        let list = PlanDisplayList.build(doc, projection: .top, objectCorners: corners)
        let wallItem = try #require(list.items(of: wall.id).first.map { list.items[$0] })
        // The hull (4 sides) plus every column's front and back and the two ends.
        #expect(wallItem.segments.count == 4 + 10 * 2 + 2)
        // Every column's front lies on the wall's arc (world: 5 m upstage).
        let radius = try #require(LEDWallLayout(LEDWallParameters(columns: 10, rows: 2, curveAngle: 8)).radius)
        let points = wallItem.segments.dropFirst(4).flatMap { i -> [SIMD2<Double>] in let s = list.segment(i); return [s.0, s.1] }
        #expect(points.contains { abs(simd_distance($0, SIMD2(0, 5 - radius)) - radius) < 1e-6 })
        let arrayItem = try #require(list.items(of: array.id).first.map { list.items[$0] })
        #expect(arrayItem.segments.count == 4 + 6 * 4 + 1)
    }
}
