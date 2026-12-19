import Foundation
import Testing
import VisionStageCore // deliberately NOT @testable: the surface the patch sheet UI card sees.

@MainActor
@Suite("Patch public API")
struct PatchPublicAPITests {
    @Test func patchSheetSurfaceCompilesWithoutTestable() throws {
        let empty = PatchReport()
        #expect(empty.entries.isEmpty && !empty.hasErrors)

        var doc = StageDocument()
        let type = GDTFFixtureType(name: "Spot", manufacturer: "Generic", fileName: "Generic@Spot.gdtf", modes: [.init(name: "Std", footprint: 16)])
        doc.fixtureTypes.upsert(type)
        let a = try doc.add(StageNode(name: "A", kind: .fixture(FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Std", fixtureIDNumeric: 2))))
        let b = try doc.add(StageNode(name: "B", kind: .fixture(FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Std", fixtureIDNumeric: 1))))

        let footprints = PatchFootprints(catalogFallback: [:])
        let plan = try AutoPatch.plan([a, b], in: doc, options: AutoPatchOptions(universe: 2, gap: 4, order: .fixtureID), footprints: footprints)
        #expect(plan.order == [b, a] && plan.isComplete)

        let store = DocumentStore(document: doc)
        do {
            _ = try store.apply(AutoPatchCommand([a, b], options: AutoPatchOptions(universe: 2, gap: 4), footprints: footprints))
            _ = try store.apply(SetPatchAddressCommand(a, DMXAddress(universe: 2, address: 10)))
            let report = store.document.patchReport(footprints: footprints)
            #expect(report.issues.map(\.code) == [.overlap])
            let issue = try #require(report.issues.first)
            #expect(issue.code.rawValue == "patch.overlap" && issue.severity == .error && Set(issue.nodeIDs) == [a, b])
            let row: PatchEntry = try #require(report.entries.first { $0.nodeID == a })
            #expect(row.footprint == ResolvedFootprint.known(channels: 16, source: .gdtfMode) && row.absoluteAddress == 512 + 10)
            let usage: UniverseUsage = try #require(report.usage(ofUniverse: 2))
            #expect(usage.used == [1...25] && usage.free == [26...512])
            _ = try store.apply(UnpatchCommand([a]))
            _ = try store.apply(RenumberFixturesCommand([a, b], start: 101))
            _ = try store.apply(SetPatchesCommand([b: nil]))
            #expect(store.document.patchReport(footprints: footprints).issues.isEmpty)
        }
        // Values the UI may build itself (previews).
        _ = PatchEntry(slot: PatchSlot(a), address: DMXAddress(universe: 1, address: 1), footprint: .unknown(.noMode))
        _ = UniverseUsage(universe: 1, occupants: [UniverseOccupant(slot: PatchSlot(a, dmxBreak: 1), channels: 1...8)], used: [1...8], free: [9...512])
        _ = AutoPatchPlan(skipped: [AutoPatchSkip(nodeID: a, reason: .noSpace)])
        _ = PatchEntry.ID(slot: PatchSlot(a), index: 0)
    }
}
