import Foundation
import Testing
@testable import VisionStageCore

@Suite("Equipment list and fixture schedule (P1-01)")
struct EquipmentListTests {
    let festival: StageDocument
    let rig: StageDocument

    init() throws {
        festival = try SampleDocuments.festivalDemo()
        rig = try SampleDocuments.demoRig()
    }

    func node(_ doc: StageDocument, _ name: String) throws -> StageNode {
        try #require(doc.nodes.first { $0.name == name }, "no node named \(name)")
    }

    // MARK: Festival demo: the numbers the app's overview showed before P1-01

    /// The app's `StageTotals` on the festival demo before it delegated to ``StageItems``:
    /// 56 items, all active, flown 1,635 kg, ground 14,760 kg, 81,600 W, none without data.
    /// (AppLogicTests compares the two directly.)
    @Test func festivalTotalsMatchTheOverview() {
        let list = EquipmentList(document: festival)
        #expect(list.totals.counts.placements == 56)
        #expect(abs(list.totals.flownWeight - 1635) < 1e-6)
        #expect(abs(list.totals.groundWeight - 14760) < 1e-6)
        #expect(list.totals.totalPower == 81600)
        #expect(list.totals.itemsWithoutWeight == 0)
        #expect(!list.weightsAreEstimates)
        // Passive products (speakers, decks, backline) have no power figure.
        let passive = list.products.filter { $0.unitPower == nil }.map(\.counts.placements).reduce(0, +)
        #expect(list.totals.itemsWithoutPower == passive)
        #expect(list.uncatalogued.isEmpty)
        // Every item is in exactly one product row; the rows add up to the totals.
        #expect(list.products.map(\.counts.placements).reduce(0, +) == 56)
        #expect(list.products.map(\.counts.quantity).reduce(0, +) == list.totals.counts.quantity)
        let rowWeight = list.products.compactMap(\.totalWeight).reduce(0, +)
        #expect(abs(rowWeight - list.totals.totalWeight) < 1e-6)
        #expect(list.products.compactMap(\.totalPower).reduce(0, +) == list.totals.totalPower)
        #expect(list.totals.counts.flown + list.totals.counts.ground == list.totals.counts.quantity)
    }

    @Test func festivalProductRowsCountUnitsAndHanging() throws {
        let list = EquipmentList(document: festival)
        let k2 = try #require(list.products.first { $0.product.id == "l-acoustics-k2" })
        #expect(k2.counts.placements == 2)
        #expect(k2.counts.quantity == 24)
        #expect(k2.counts.flown == 24 && k2.counts.ground == 0)
        #expect(k2.totalWeight == k2.product.weight * 24)
        let ks28 = try #require(list.products.first { $0.product.id == "l-acoustics-ks28" })
        #expect(ks28.counts.quantity == 6 && ks28.counts.ground == 6)
        let spots = try #require(list.products.first { $0.product.id == "robe-megapointe" })
        #expect(spots.counts.quantity == 6 && spots.counts.flown == 6)
        // The X4 bars stand on the deck (turned over, the F-07 convention).
        let bars = try #require(list.products.first { $0.product.id == "glp-impression-x4-bar-20" })
        #expect(bars.counts.quantity == 4 && bars.counts.ground == 4)
        // Rows are in catalog-category order.
        let order = CatalogCategory.allCases
        let categories = list.products.map { order.firstIndex(of: $0.product.category)! }
        #expect(categories == categories.sorted())
    }

    @Test func festivalFixturesFallBackToTheCatalogType() throws {
        let list = EquipmentList(document: festival)
        let fixtureCount = festival.nodes.filter { $0.kind.fixture != nil }.count
        #expect(list.fixtureTypes.map(\.counts.placements).reduce(0, +) == fixtureCount)
        #expect(list.fixtureTypes.allSatisfy { $0.source == .catalog })
        let sharpy = try #require(list.fixtureTypes.first { $0.typeName.contains("Sharpy") })
        #expect(sharpy.manufacturer == "Clay Paky" && sharpy.counts.quantity == 6)
    }

    // MARK: Demo rig: GDTF types, truss, uncatalogued items

    @Test func rigFixturesGroupByGDTFTypeAndMode() throws {
        let list = EquipmentList(document: rig)
        #expect(list.fixtureTypes.count == 2)
        let spot = try #require(list.fixtureTypes.first { $0.typeName == "Generic Spot" })
        #expect(spot.source == .gdtf && spot.manufacturer == "Generic" && spot.modeName == "Standard")
        #expect(spot.counts.quantity == 10)
        // A second mode of the same type is its own row.
        var doc = rig
        try doc.updateNode(try node(doc, "Generic Spot 1").id) { n in
            guard case .fixture(var data) = n.kind else { return }
            data.modeName = "Basic"
            n.kind = .fixture(data)
        }
        let modes = EquipmentList(document: doc).fixtureTypes.filter { $0.typeName == "Generic Spot" }
        #expect(modes.map(\.modeName) == ["Basic", "Standard"])
        #expect(modes.map(\.counts.quantity) == [1, 9])
    }

    @Test func rigTrussGroupsByTypeAndLength() throws {
        let list = EquipmentList(document: rig)
        #expect(list.truss.count == 1)
        let row = try #require(list.truss.first)
        #expect(row.typeName == "F34" && row.length == 12 && row.product == nil)
        #expect(row.counts.quantity == 2)
        #expect(row.totalLength == 24)

        // A piece without a length (a corner block) gets its own row.
        var doc = rig
        try doc.add(StageNode(name: "Corner", kind: .parametric(ParametricObject(typeID: .truss, parameters: [
            "profile": .string("F34"),
        ]))))
        let truss = EquipmentList(document: doc).truss
        #expect(truss.count == 2)
        #expect(truss.first?.length == nil && truss.first?.totalLength == nil)
    }

    @Test func rigUncataloguedItemsAreGroupedAndCountedAsMissingData() throws {
        let list = EquipmentList(document: rig)
        // 27 items, none with a catalog product the bundled catalog knows.
        #expect(list.products.isEmpty)
        #expect(list.totals.counts.placements == 27)
        #expect(list.totals.itemsWithoutWeight == 27)
        #expect(list.weightsAreEstimates)
        #expect(list.totals.totalWeight == 0)
        #expect(list.totals.itemsWithoutPower == 27 && list.totals.totalPower == 0)
        // Wedges are listed under their symbol, fixtures under their GDTF type.
        let wedges = try #require(list.uncatalogued.first { $0.kind == .symbolInstance })
        #expect(wedges.name == "Monitor wedge" && wedges.counts.quantity == 2)
        let spots = try #require(list.uncatalogued.first { $0.name == "Generic Generic Spot" })
        #expect(spots.kind == .fixture && spots.counts.quantity == 10)
        let deck = try #require(list.uncatalogued.first { $0.kind == .parametric && $0.name == "Main deck" })
        #expect(deck.unknownProductID == "deck-2x1")
        #expect(list.uncatalogued.map(\.counts.placements).reduce(0, +) == 27)
    }

    // MARK: Scope and visibility

    @Test func hiddenItemsAreLeftOutUnlessAsked() throws {
        var doc = festival
        let foh = try #require(doc.layers.firstIndex { $0.name == "Façade" })
        doc.layers[foh].isVisible = false
        let fohCount = doc.nodes.filter { $0.layerID == doc.layers[foh].id }.count
        #expect(fohCount == 6)

        let visible = EquipmentList(document: doc)
        #expect(visible.totals.counts.placements == 56 - fohCount)
        #expect(!visible.products.contains { $0.product.id == "digico-sd7-quantum" })

        let all = EquipmentList(document: doc, options: .init(includeHidden: true))
        #expect(all.totals.counts.placements == 56)
        #expect(all.products.contains { $0.product.id == "digico-sd7-quantum" })
        #expect(all.totals == EquipmentList(document: festival).totals)

        // A hidden node hides its descendants too.
        var rigDoc = rig
        try rigDoc.updateNode(try node(rigDoc, "Front fixtures").id) { $0.isVisible = false }
        #expect(EquipmentList(document: rigDoc).totals.counts.placements == 27 - 10)
        #expect(FixtureSchedule(document: rigDoc).entries.count == 10)
        #expect(FixtureSchedule(document: rigDoc, options: .init(includeHidden: true)).entries.count == 20)
    }

    @Test func selectionListsTheSelectedNodesAndTheirDescendants() throws {
        let k2 = try node(festival, "K2 gauche ×12")
        let one = EquipmentList(document: festival, selection: [k2.id])
        #expect(one.products.count == 1)
        #expect(one.totals.counts.quantity == 12 && one.totals.counts.flown == 12)
        #expect(abs(one.totals.flownWeight - 12 * one.products[0].product.weight) < 1e-9)

        // A group selects its fixtures; a non-item (the group itself) is not counted.
        let group = try node(rig, "Rear fixtures")
        let rear = EquipmentList(document: rig, selection: [group.id])
        #expect(rear.totals.counts.placements == 10)
        #expect(rear.fixtureTypes.map(\.typeName) == ["Generic Wash"])
        // The roof selects its two truss spans.
        let roof = try node(rig, "Ground-support roof")
        #expect(EquipmentList(document: rig, selection: [roof.id]).truss.first?.counts.quantity == 2)
        // Unknown IDs select nothing.
        #expect(EquipmentList(document: rig, selection: [NodeID()]).totals.counts.placements == 0)
        let rearIDs: [String?] = (201...210).map { String($0) }
        #expect(FixtureSchedule(document: rig, selection: [group.id]).entries.map(\.fixtureID) == rearIDs)
    }

    // MARK: Fixture schedule

    @Test func scheduleCarriesTypePatchPositionAndFocus() throws {
        let schedule = FixtureSchedule(document: rig)
        #expect(schedule.entries.count == 20)
        let expectedIDs: [String?] = (Array(101...110) + Array(201...210)).map { String($0) }
        #expect(schedule.entries.map(\.fixtureID) == expectedIDs)
        let first = schedule.entries[0]
        #expect(first.name == "Generic Spot 1")
        #expect(first.manufacturer == "Generic" && first.typeName == "Generic Spot" && first.modeName == "Standard")
        #expect(first.universe == 1 && first.address == 1)
        #expect(first.position == "Front truss" && first.layer == "Lighting" && first.className == "Lighting-Spot")
        #expect(first.focus == "Centre stage")
        #expect(first.unitNumber == 1)
        #expect(schedule.entries[1].address == 17)
    }

    @Test func scheduleSortsNumericallyAndPutsFixturesWithoutIDLast() throws {
        var doc = rig
        for (name, id) in [("Generic Spot 1", "9"), ("Generic Spot 2", nil)] as [(String, String?)] {
            try doc.updateNode(try node(doc, name).id) { n in
                guard case .fixture(var f) = n.kind else { return }
                f.fixtureID = id
                f.fixtureIDNumeric = id.flatMap(Int.init)
                n.kind = .fixture(f)
            }
        }
        let ids = FixtureSchedule(document: doc).entries.map(\.fixtureID)
        #expect(ids.first == "9")
        #expect(ids.last == .some(nil))
        #expect(ids[1] == "103")
    }

    @Test func festivalScheduleUsesCatalogTypesAndIsUnpatched() {
        let schedule = FixtureSchedule(document: festival)
        #expect(schedule.entries.count == festival.nodes.filter { $0.kind.fixture != nil }.count)
        #expect(schedule.entries.allSatisfy { $0.typeName != nil && $0.universe == nil && $0.fixtureID == nil })
    }
}
