import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

@MainActor
@Suite("Parametric deck rendering (D1-01)")
struct DeckRenderTests {
    let store: DocumentStore
    let renderer: DocumentRenderer
    let deckID: NodeID

    init() throws {
        var doc = try SampleDocuments.demoRig()
        let layer = doc.layers.first!.id
        let deck = DeckParameters(width: 8, depth: 4, height: 1, skirtEdges: [.front], railEdges: [.back],
                                  stairs: [.init(edge: .front, offset: 2, width: 1)])
            .makeNode(name: "Parametric deck", position: [0, -8, 0], layerID: layer)
        deckID = deck.id
        try doc.add(deck)
        store = DocumentStore(document: doc, undoLimit: 1000)
        renderer = DocumentRenderer()
        renderer.attach(to: store)
    }

    var doc: StageDocument { store.document }
    func deck() -> DeckParameters { DeckParameters(doc.node(deckID)!.kind.parametric!)! }

    @Test func modelIsTheLayoutsSizeWithSeamsLegsSkirtAndRails() throws {
        let model = ProductModels.make(ModelSpec(shape: .stageDeck, width: 8, height: 1, depth: 4, accent: .white, deck: deck()))
        let all = model.parts.reduce(BoundingBox()) { $0.union($1.mesh.bounds) }
        #expect(abs(all.min.x + 4) < 0.03 && abs(all.max.x - 4) < 0.03)
        #expect(all.min.y < -2 && all.max.y > 1.9)
        #expect(abs(all.min.z) < 1e-4)
        #expect(abs(all.max.z - Float(1 + 1.1 + 0.024)) < 0.01)       // rail on top of the 1 m deck
        // Top, frame, legs, skirt, rails and stair mark have their own materials.
        #expect(model.parts.count == 6)
        // Seams: the top sheets stop short of the platform edges, so 2 m × 1 m sheets show the frame between them.
        let layout = deck().layout
        let tops = layout.primitives.filter { $0.surface == .top }
        #expect(tops.count == layout.platforms.count)
        if case let .box(_, size, _) = tops[0].shape { #expect(size.x < 2 && size.x > 1.99) } else { Issue.record("top is not a box") }
    }

    @Test func hitBoxesCoverTheTopAndLeaveTheAirAboveEmpty() throws {
        let hit = try #require(renderer.hitShape(for: deckID))
        #expect(hit.kind == .boxes)
        #expect(hit.boxes.count <= 4)                 // top, legs and skirt, rail: not one per leg
        let padded = hit.paddedBoxes(minSize: hit.minSize)
        #expect(padded.contains { $0.contains(SIMD3(0, 0, 0.95)) })      // on the top
        #expect(!padded.contains { $0.contains(SIMD3(0, 0, 1.6)) })      // above the deck (a performer, a fixture)
        let content = try #require(renderer.contentEntity(for: deckID))
        #expect(renderer.nodeID(for: content) == deckID)
        #expect(content.components[CollisionComponent.self]?.shapes.count == hit.boxes.count)
    }

    @Test func parameterEditRebuildsOnlyTheDeck() throws {
        var before: [NodeID: ObjectIdentifier] = [:]
        for id in doc.sceneNodeIDs() { if let c = renderer.contentEntity(for: id) { before[id] = ObjectIdentifier(c) } }
        var wider = deck()
        wider.width = 10
        wider.railEdges = [.back, .left]
        try store.apply(SetNodeValuesCommand.setDeck(wider, of: [deckID], in: doc))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        for (id, c) in before where id != deckID { #expect(ObjectIdentifier(renderer.contentEntity(for: id)!) == c) }
        #expect(ObjectIdentifier(renderer.contentEntity(for: deckID)!) != before[deckID])
        #expect(abs(renderer.contentEntity(for: deckID)!.visualBounds(relativeTo: nil).extents.x - 10) < 0.1)
        expectMatchesFreshBuild(renderer, doc, "after deck edit")
        // Undo goes back with one rebuild; a move rebuilds nothing.
        try store.undo()
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [1, -8, 0]), of: deckID))
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        expectMatchesFreshBuild(renderer, doc, "after undo and move")
    }

    @Test func classColourEditDoesNotRebuildTheDeck() throws {
        let cls = try #require(doc.classes.sortedByID.first { $0.id != StageClass.noneID })
        try store.apply(SetNodeValuesCommand.setClass(cls.id, of: [deckID]))
        let meshBuilds = renderer.resources.productBuildCount
        try store.apply(SetDocumentTablesCommand.editClass(cls.id, in: doc) { $0.color = StageColor(red: 0, green: 1, blue: 0) })
        // The deck's mesh does not depend on the class colour: it is reused, not built again.
        #expect(renderer.resources.productBuildCount == meshBuilds)
        expectMatchesFreshBuild(renderer, doc, "after class colour")
    }

    @Test func exportGeometryMatchesTheView() throws {
        let geometry = ProductGeometry()
        let node = doc.node(deckID)!
        let parts = try #require(geometry.parts(for: node, in: doc))
        #expect(parts.count == 6)
        #expect(geometry.modelKey(for: node, in: doc) != nil)
        var other = node
        var p = deck(); p.height = 0.4
        other.kind = .parametric(ParametricObject(typeID: .deck, parameters: p.parameterValues))
        #expect(geometry.modelKey(for: other, in: doc) != geometry.modelKey(for: node, in: doc))
    }

    @Test func olderDecksKeepTheirSimpleModel() {
        let legacy = ProductModels.spec(for: ParametricObject(typeID: .deck, parameters: ["width": .length(12)]),
                                        accent: .white, catalog: .bundled)
        #expect(legacy.deck == nil && legacy.width == 12)
    }
}
