import Foundation
import Testing
@testable import VisionStageCore

@Suite("Sample document (deck, truss, roof, 20 fixtures, imported mesh)")
struct SampleDocumentTests {
    let doc: StageDocument

    init() throws { doc = try SampleDocuments.demoRig() }

    func id(named name: String) throws -> NodeID {
        try #require(doc.nodes.first { $0.name == name }?.id, "no node named \(name)")
    }

    @Test func buildsValidAndDeterministic() throws {
        #expect(doc.validate() == [])
        #expect(try SampleDocuments.demoRig() == doc)
    }

    @Test func containsTheCardContent() throws {
        let parametric = doc.nodes.compactMap { $0.kind.parametric?.typeID }
        #expect(parametric.filter { $0 == .deck }.count == 1)
        #expect(parametric.filter { $0 == .truss }.count == 2)
        #expect(parametric.filter { $0 == .roof }.count == 1)
        #expect(doc.fixtures().count == 20)
        #expect(doc.meshes.count == 1)
        let hall = try #require(doc.node(try id(named: "Hall")))
        guard case .geometry(let g) = hall.kind, case .mesh(let ref) = g.items.first?.source else {
            Issue.record("Hall is not a mesh node"); return
        }
        #expect(doc.meshes[ref.meshID]?.triangleCount == 12)
        #expect(doc.meshes[ref.meshID]?.dataIssues == [])
    }

    @Test func treeShape() throws {
        let roof = try id(named: "Ground-support roof")
        #expect(doc.children(of: roof).map(\.name) == ["Front truss", "Rear truss"])
        let front = try id(named: "Front fixtures")
        #expect(doc.children(of: front).count == 10)
        #expect(doc.children(of: front).allSatisfy { $0.kind.tag == .fixture && $0.parent == .node(front) })
        #expect(doc.sceneNodeIDs().count == doc.nodeCount - 1) // the wedge outline lives in the symbol
        let wedge = try #require(doc.symbol(named: "Monitor wedge"))
        #expect(doc.instanceIDs(of: wedge.id).count == 2)
    }

    @Test func lookupsByID() throws {
        for node in doc.nodes {
            #expect(doc.node(node.id) == node)
        }
        let deck = try id(named: "Main deck")
        #expect(doc.node(deck)?.kind.parametric?[parameter: "height"] == .length(1.2))
        #expect(doc.node(NodeID()) == nil)
    }

    @Test func layerAndClassFiltering() throws {
        let lighting = try #require(doc.layer(named: "Lighting")).id
        let rigging = try #require(doc.layer(named: "Rigging")).id
        // 20 fixtures + 2 groups + focus point
        #expect(doc.nodeIDs(onLayer: lighting).count == 23)
        #expect(doc.nodeIDs(onLayer: rigging).count == 4) // roof, 2 truss, work light
        let spot = try #require(doc.stageClass(named: "Lighting-Spot")).id
        // 10 spots + their group
        #expect(doc.nodeIDs(inClass: spot).count == 11)
        #expect(doc.nodeIDs(ofKind: .fixture).count == 20)
        #expect(doc.nodeIDs(inClass: StageClass.noneID).count == 6) // focus, 2 wedges, camera, annotation, light
    }

    @Test func visibilityFollowsLayerClassNodeAndAncestors() throws {
        var doc = doc
        let all = doc.visibleSceneNodeIDs().count
        #expect(all == doc.sceneNodeIDs().count)

        let lighting = try #require(doc.layers.firstIndex { $0.name == "Lighting" })
        doc.layers[lighting].isVisible = false
        #expect(doc.visibleSceneNodeIDs().count == all - 23)
        doc.layers[lighting].isVisible = true

        let wash = try #require(doc.stageClass(named: "Lighting-Wash")).id
        doc.classes[wash]?.isVisible = false
        #expect(doc.visibleSceneNodeIDs().count == all - 11)
        doc.classes[wash]?.isVisible = true

        // Hiding a group hides its children even though they are visible themselves.
        let front = try #require(doc.nodes.first { $0.name == "Front fixtures" }).id
        try doc.updateNode(front) { $0.isVisible = false }
        let child = try #require(doc.node(front)?.childIDs.first)
        #expect(doc.node(child)?.isVisible == true)
        #expect(!doc.isEffectivelyVisible(child))
        #expect(doc.visibleSceneNodeIDs().count == all - 11)
        #expect(doc.isEffectivelyVisible(try id(named: "Main deck")))
    }

    @Test func worldTransforms() throws {
        // Fixture 1 of the front group: group at (0,1,7.8) + local (-5.4,0,0).
        let front = try id(named: "Front fixtures")
        let first = try #require(doc.node(front)?.childIDs.first)
        #expect(approx(try #require(doc.worldTransform(of: first)).translation, SIMD3(-5.4, 1, 7.8)))
        // Rear truss under the roof: roof (0,4,0) + (0,3,8).
        #expect(approx(try #require(doc.worldTransform(of: try id(named: "Rear truss"))).translation, SIMD3(0, 7, 8)))
        // Bulk computation matches per-node computation.
        let all = doc.worldTransforms()
        #expect(all.count == doc.sceneNodeIDs().count)
        for (nodeID, world) in all {
            #expect(world.isApproximatelyEqual(to: try #require(doc.worldTransform(of: nodeID))))
        }
    }

    @Test func layerElevationAndRotatedParents() throws {
        var doc = doc
        let lighting = try #require(doc.layers.firstIndex { $0.name == "Lighting" })
        doc.layers[lighting].elevation = 2
        let front = try id(named: "Front fixtures")
        try doc.updateNode(front) { $0.transform = StageTransform(translation: SIMD3(0, 1, 7.8), rotationAboutZDegrees: 90) }
        let first = try #require(doc.node(front)?.childIDs.first)
        // Local (-5.4,0,0) rotated 90° about Z → (0,-5.4,0); + group (0,1,7.8) + elevation 2.
        let expected = SIMD3<Double>(0, -4.4, 9.8)
        #expect(approx(try #require(doc.worldTransform(of: first)).translation, expected))
        #expect(approx(try #require(doc.worldTransforms()[first]).translation, expected))
        // Symbol content is relative to the symbol origin: no elevation, no scene parent.
        let outline = try #require(doc.nodes.first { $0.name == "Wedge outline" })
        #expect(doc.worldTransform(of: outline.id) == outline.transform)
    }

    @Test func patchAndFixtureData() throws {
        let fixtures = doc.fixtures()
        var used = Set<Int>()
        for (node, fixture) in fixtures {
            let typeID = try #require(fixture.gdtf?.fixtureTypeID)
            let type = try #require(doc.fixtureTypes[typeID])
            let footprint = try #require(type.modes.first { $0.name == fixture.modeName }?.footprint)
            let primary = try #require(fixture.patch?.primary)
            let start = primary.absolute
            for slot in start..<(start + footprint) { #expect(used.insert(slot).inserted, "overlap at \(slot) for \(node.name)") }
            #expect(fixture.focusPointID.flatMap { doc.node($0)?.kind.tag } == .focusPoint)
            #expect(fixture.hangingPositionID.flatMap { doc.hangingPositions[$0] } != nil)
        }
        #expect(fixtures.first?.fixture.patch == DMXPatch(universe: 1, address: 1))
        #expect(fixtures.map(\.fixture.fixtureIDNumeric) == Array(101...110) + Array(201...210))
        let gdtf = try #require(UUID(uuidString: "6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E02"))
        #expect(doc.fixtureType(gdtfFixtureTypeID: gdtf, revision: "1.0")?.name == "Generic Wash")
        #expect(doc.fixtureType(gdtfFixtureTypeID: gdtf, revision: "9.9") == nil)
    }

    @Test func recordFieldsWithDefaults() throws {
        let deck = try id(named: "Main deck")
        let inventory = try #require(doc.recordFormats.first { $0.name == "Inventory" }).id
        #expect(doc.recordValue(of: deck, format: inventory, field: "Asset tag") == .string("ACME-DECK-001"))
        #expect(doc.recordValue(of: deck, format: inventory, field: "Owner") == .string("House")) // default
        #expect(doc.recordValue(of: try id(named: "Hall"), format: inventory, field: "Owner") == .string("House"))
        #expect(doc.recordValue(of: deck, format: inventory, field: "Weight")?.doubleValue == 1450)

        var doc = doc
        try doc.updateNode(deck) { $0.setRecordValue(.string("Rental Co"), format: inventory, field: "Owner") }
        #expect(doc.recordValue(of: deck, format: inventory, field: "Owner") == .string("Rental Co"))
        try doc.updateNode(deck) { $0.setRecordValue(nil, format: inventory, field: "Owner") }
        #expect(doc.recordValue(of: deck, format: inventory, field: "Owner") == .string("House"))
    }

    @Test func jsonRoundTripPreservesEveryField() throws {
        let decoded = try jsonRoundTrip(doc)
        #expect(decoded == doc)
        #expect(decoded.validate().isEmpty)
        // Deterministic output: encoding twice gives the same bytes.
        #expect(try jsonString(doc) == jsonString(decoded))
        // Discriminated, readable enums (no synthesized `_0` keys).
        let json = try jsonString(doc)
        #expect(json.contains("\"type\":\"fixture\""))
        #expect(json.contains("\"type\":\"parametric\""))
        #expect(!json.contains("\"_0\""))
    }
}
