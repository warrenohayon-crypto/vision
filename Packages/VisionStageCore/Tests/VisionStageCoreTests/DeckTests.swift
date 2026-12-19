import Foundation
import Testing
import simd
@testable import VisionStageCore

@Suite("Parametric deck (D1-01)")
struct DeckTests {
    func areaSum(_ l: DeckLayout) -> Double { l.platforms.reduce(0) { $0 + $1.area } }

    // MARK: Tiling

    @Test func exactMultiplesTileWithStandardPlatforms() {
        let l = DeckLayout(DeckParameters(width: 4, depth: 2, platform: .m2x1))
        #expect(l.platforms.count == 4)
        #expect(l.platforms.allSatisfy { $0.standardSize == .m2x1 })
        #expect(abs(areaSum(l) - 8) < 1e-9)
        #expect(l.columnEdges == [-2, 0, 2])
        #expect(l.rowEdges == [-1, 0, 1])
    }

    @Test func remaindersUseSmallerSidesThenACutPiece() {
        let l = DeckLayout(DeckParameters(width: 5.3, depth: 2.2, platform: .m2x1))
        // Columns 2, 2, 1, 0.3 (cut); rows 1, 1, 0.2 (cut).
        #expect(l.platforms.count == 12)
        #expect(abs(areaSum(l) - 5.3 * 2.2) < 1e-9)
        let s = DeckSummary(l)
        let byLabel = Dictionary(grouping: s.pieces, by: \.sizeLabel).mapValues { $0.reduce(0) { $0 + $1.count } }
        #expect(byLabel["2 × 1 m"] == 4)
        #expect(byLabel["1 × 1 m"] == 2)
        #expect(byLabel["1 × 0.3 m"] == 2)
        #expect(byLabel["2 × 0.2 m"] == 2)
        #expect(s.pieces.contains { $0.standardSize == nil })
        #expect(s.pieces.map(\.count).reduce(0, +) == s.platformCount)
    }

    @Test func halfMetreRemainderIsAStandard2x05() {
        let l = DeckLayout(DeckParameters(width: 4, depth: 2.5, platform: .m2x1))
        #expect(l.platforms.filter { $0.standardSize == .m2x05 }.count == 2)
        #expect(abs(areaSum(l) - 10) < 1e-9)
    }

    @Test func imperialAndOrientation() {
        let imperial = DeckLayout(DeckParameters(width: 4.88, depth: 2.44, platform: .ft8x4))
        #expect(imperial.platforms.count == 4)
        #expect(imperial.platforms.allSatisfy { $0.standardSize == .ft8x4 })
        let turned = DeckLayout(DeckParameters(width: 2, depth: 4, platform: .m2x1, orientation: .alongDepth))
        #expect(turned.platforms.count == 4)
        #expect(turned.platforms.allSatisfy { $0.size == SIMD2(1, 2) && $0.standardSize == .m2x1 })
    }

    // MARK: Heights and legs

    @Test func levelDeckHasFourLegsPerPlatformToTheUnderside() {
        let p = DeckParameters(width: 4, depth: 2, height: 0.6)
        let s = p.summary()
        #expect(s.legCount == 16)
        #expect(s.legs == [DeckSummary.LegRow(type: .square, centimetres: 50, count: 16)])
        #expect(s.pieces == [DeckSummary.PieceRow(longMillimetres: 2000, shortMillimetres: 1000, standardSize: .m2x1, legCentimetres: 50, count: 4)])
        #expect(s.area == 8)
        #expect(abs(s.topArea - 8) < 1e-9)
        #expect(s.maxHeight == 0.6 && s.minHeight == 0.6)
    }

    @Test func lowDeckLiesOnTheFloorWithoutLegs() {
        let s = DeckParameters(width: 2, depth: 1, height: 0.1).summary()
        #expect(s.legCount == 0)
        #expect(s.pieces.first?.legCentimetres == 0)
    }

    @Test func rakedDeckRisesTowardsTheHighEdge() {
        let p = DeckParameters(width: 4, depth: 2, heightMode: .rake, height: 0.4, rakeAngle: 5, rakeHighEdge: .back)
        let rise = tan(5 * Double.pi / 180) * 2
        #expect(abs(p.topHeight(x: 0, y: -1) - 0.4) < 1e-12)
        #expect(abs(p.topHeight(x: 0, y: 1) - (0.4 + rise)) < 1e-12)
        #expect(abs(p.maxHeight - (0.4 + rise)) < 1e-12)
        #expect(p.isRaked)
        let s = p.summary()
        #expect(s.legs.count > 1)                     // different lengths front to back
        #expect(s.rakeAngle == 5)
        #expect(s.topArea > s.area)
        let l = p.layout
        for platform in l.platforms {
            for leg in platform.legs {
                #expect(abs(leg.length - (p.topHeight(x: leg.position.x, y: leg.position.y) - DeckParameters.platformThickness)) < 1e-12)
            }
        }
        let side = DeckParameters(width: 4, depth: 2, heightMode: .rake, height: 0.4, rakeAngle: 5, rakeHighEdge: .left)
        #expect(side.topHeight(x: -2, y: 0) > side.topHeight(x: 2, y: 0))
    }

    @Test func cornerHeightsInterpolate() {
        let p = DeckParameters(width: 2, depth: 2, heightMode: .corners,
                               cornerHeights: .init(frontLeft: 0.4, frontRight: 0.6, backLeft: 0.8, backRight: 1.0))
        #expect(abs(p.topHeight(x: 0, y: 0) - 0.7) < 1e-12)
        #expect(abs(p.topHeight(x: 1, y: -1) - 0.6) < 1e-12)
        #expect(p.effectiveCornerHeights == p.cornerHeights)
        #expect(p.maxHeight == 1.0 && p.minHeight == 0.4)
    }

    // MARK: Parameters

    @Test func parametersRoundTripThroughTheParametricObject() throws {
        let p = DeckParameters(width: 6, depth: 3.5, platform: .m1x1, orientation: .alongDepth, heightMode: .rake, height: 0.5,
                               rakeAngle: 3, rakeHighEdge: .right, legType: .telescopic, skirtEdges: [.front, .left],
                               skirtColor: StageColor(red: 0.2, green: 0, blue: 0), railEdges: [.back, .right], railHeight: 1.0,
                               stairs: [.init(edge: .front, offset: 1, width: 1.2)], topMaterial: .birchPlywood, system: "Prolyte")
        let object = ParametricObject(typeID: .deck, parameters: p.parameterValues)
        #expect(DeckParameters.isParametricDeck(object))
        let back = try #require(DeckParameters(object))
        #expect(back == p)
        #expect(object.parameters["height"]?.doubleValue == p.maxHeight)
    }

    @Test func outOfRangeValuesAreClamped() throws {
        let object = ParametricObject(typeID: .deck, parameters: [
            DeckParameters.Key.platform: .string("nonsense"), "width": .length(-3), "depth": .length(500),
            DeckParameters.Key.baseHeight: .length(.nan), DeckParameters.Key.rakeAngle: .angle(80), DeckParameters.Key.heightMode: .string("rake"),
        ])
        let p = try #require(DeckParameters(object))
        #expect(p.platform == .m2x1)
        #expect(p.width == DeckParameters.sizeRange.lowerBound)
        #expect(p.depth == DeckParameters.sizeRange.upperBound)
        #expect(p.height == 0.6)
        #expect(p.rakeAngle == DeckParameters.rakeRange.upperBound)
    }

    @Test func olderDecksAreNotParametricAndConvert() throws {
        let rig = try SampleDocuments.demoRig()
        let deck = try #require(rig.nodes.values.first { $0.name == "Main deck" }?.kind.parametric)
        #expect(!DeckParameters.isParametricDeck(deck))
        #expect(DeckParameters(deck) == nil)
        let converted = DeckParameters(converting: deck)
        #expect(converted.width == 12 && converted.depth == 8 && converted.height == 1.2)
        let product = ParametricObject(typeID: .deck, catalogProductID: "steeldeck-8-4-h40-cm")
        let fromProduct = DeckParameters(converting: product)
        #expect(fromProduct.platform == .ft8x4 && fromProduct.system == "Steeldeck" && fromProduct.height == 0.4)
    }

    // MARK: Commands

    @MainActor @Test func setDeckIsOneUndoStepAndCoalesces() throws {
        var (doc, layer) = makeEmptyDoc()
        let node = DeckParameters().makeNode(name: "Deck", layerID: layer)
        try doc.add(node)
        let legacy = StageNode(name: "Old", kind: .parametric(ParametricObject(typeID: .deck, parameters: ["legs": .bool(true)],
                                                                              catalogProductID: "litedeck-2-1-m-h40-cm")), layerID: layer)
        try doc.add(legacy)
        let store = DocumentStore(document: doc)
        var wider = DeckParameters(); wider.width = 6
        try store.apply(SetNodeValuesCommand.setDeck(wider, of: [node.id], in: store.document), coalescingKey: "deck")
        var deeper = wider; deeper.depth = 3
        try store.apply(SetNodeValuesCommand.setDeck(deeper, of: [node.id], in: store.document), coalescingKey: "deck")
        store.endCoalescing()
        #expect(DeckParameters(store.document.node(node.id)!.kind.parametric!) == deeper)
        try store.undo()
        #expect(store.document.node(node.id) == node)

        // An older deck becomes parametric and loses its catalog product; undo restores it exactly.
        try store.apply(SetNodeValuesCommand.setDeck(DeckParameters(converting: legacy.kind.parametric!), of: [legacy.id], in: store.document))
        let p = store.document.node(legacy.id)!.kind.parametric!
        #expect(DeckParameters.isParametricDeck(p) && p.catalogProductID == nil && p.parameters["legs"] == nil)
        try store.undo()
        #expect(store.document.node(legacy.id) == legacy)
    }

    // MARK: Derived data

    @Test func weightComesFromTheSystemsCatalogPlatforms() throws {
        let catalog = ProductCatalog.bundled
        let litedeck = try #require(catalog.product(id: "litedeck-2-1-m-h60-cm"))
        let s = DeckParameters(width: 4, depth: 2, height: 0.6, system: "Litedeck").summary()
        #expect(s.weightSource == .catalog)
        #expect(abs(s.weight! - 4 * litedeck.weight) < 1e-9)
        #expect(s.loadRating == 750)

        // No 2 × 0.5 platform in the catalog: scaled by area.
        let half = DeckParameters(width: 2, depth: 0.5, platform: .m2x05, height: 0.6, system: "Litedeck").summary()
        #expect(half.weightSource == .catalogScaled)
        #expect(abs(half.weight! - litedeck.weight / 2) < 1e-9)

        // No platforms at all: unknown.
        let none = DeckSummary(DeckLayout(DeckParameters()), catalog: ProductCatalog(products: []))
        #expect(none.weight == nil && none.weightSource == .unknown && none.loadRating == nil)
        #expect(DeckCatalog.systems().contains("Litedeck"))
    }

    @Test func stairsLeaveAGapInTheRailAndReportTheirHeight() {
        var p = DeckParameters(width: 4, depth: 2, height: 0.8, railEdges: [.front])
        let closed = p.layout
        p.stairs = [.init(edge: .front, offset: 0, width: 1)]
        let open = p.layout
        #expect(open.stairPoints.count == 1)
        #expect(open.stairPoints[0].height == 0.8)
        #expect(open.stairPoints[0].position.y == -1 && open.stairPoints[0].outward == SIMD2(0, -1))
        #expect(abs(closed.railLength - 4) < 1e-9)
        #expect(abs(open.railLength - 3) < 1e-9)
        #expect(open.primitives.contains { $0.surface == .stairMark })
        #expect(p.summary().stairHeights == [0.8])
    }

    @Test func meshHasOnePartPerSurfaceAndTheDecksBounds() {
        let p = DeckParameters(width: 4, depth: 2, height: 1, skirtEdges: [.front, .back], railEdges: [.left])
        let l = p.layout
        let mesh = l.mesh()
        #expect(mesh.parts.count == l.surfaces.count)
        #expect(l.surfaces == [.top, .frame, .leg, .skirt, .rail])
        #expect(mesh.normals.count == mesh.positions.count)
        let lo = mesh.positions.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
        let hi = mesh.positions.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
        #expect(abs(lo.z) < 1e-4 && abs(hi.z - Float(1 + p.railHeight + 0.024)) < 1e-3)
        #expect(lo.x < -1.99 && hi.x > 1.99 && lo.y < -1.0 && hi.y > 1.0)
        #expect(mesh.parts.allSatisfy { !$0.indices.isEmpty && $0.indices.count % 3 == 0 })
    }

    // MARK: Reports and files

    @Test func equipmentListCountsDeckPiecesAndLegs() throws {
        var (doc, layer) = makeEmptyDoc()
        try doc.add(DeckParameters(width: 4, depth: 2, height: 0.6, system: "Litedeck").makeNode(name: "A", layerID: layer))
        try doc.add(DeckParameters(width: 2, depth: 1, height: 0.6, system: "Litedeck").makeNode(name: "B", layerID: layer))
        let list = EquipmentList(document: doc)
        #expect(list.deckPieces.count == 1)
        #expect(list.deckPieces[0].count == 5 && list.deckPieces[0].legCentimetres == 50 && list.deckPieces[0].sizeLabel == "2 × 1 m")
        #expect(list.deckLegs == [EquipmentList.DeckLegRow(system: "Litedeck", type: .square, centimetres: 50, count: 20)])
        #expect(list.uncatalogued.isEmpty && list.products.isEmpty)
        let platform = try #require(ProductCatalog.bundled.product(id: "litedeck-2-1-m-h60-cm"))
        #expect(abs(list.totals.groundWeight - 5 * platform.weight) < 1e-9)
        #expect(list.totals.itemsWithoutWeight == 0)
        #expect(list.totals.counts.placements == 2)
        let items = StageItems.items(in: doc)
        #expect(items.allSatisfy { $0.category == .staging && !$0.lacksWeightData })
    }

    @Test func deckSurvivesSaveAndReopen() throws {
        var (doc, layer) = makeEmptyDoc()
        let p = DeckParameters(width: 6, depth: 4, heightMode: .corners, cornerHeights: .init(frontLeft: 0.4, frontRight: 0.5, backLeft: 0.9, backRight: 1),
                               railEdges: [.back], stairs: [.init(edge: .left, offset: -0.5, width: 1)], system: "Prolyte")
        let node = p.makeNode(name: "Deck", position: [1, 2, 0], layerID: layer)
        try doc.add(node)
        let dir = try TempDirectory()
        let url = dir.url.appendingPathComponent("deck.vstage")
        try VStageWriter(appVersion: "test").write(VStagePackage(document: doc), to: url)
        let result = try VStageReader().read(contentsOf: url)
        #expect(result.problems.isEmpty)
        let reopened = try #require(result.package.document.node(node.id))
        #expect(reopened == node)
        #expect(DeckParameters(reopened.kind.parametric!) == p)
    }
}
