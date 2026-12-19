import Foundation
import Testing
@testable import VisionStageCore

/// A small rig for patch tests: three GDTF types and helpers to add fixtures.
struct PatchRig {
    var doc: StageDocument
    let layer: LayerID
    /// Modes: "Std" = 20 channels on break 1; "Multi" = 10 on break 1, 300 on break 2 (GDTF numbering).
    let spot: FixtureTypeID
    /// Mode "8ch" with a single footprint and no details.
    let par: FixtureTypeID

    init() {
        var (doc, layer) = makeEmptyDoc()
        let spot = GDTFFixtureType(name: "Spot", manufacturer: "Test", fileName: "Test@Spot.gdtf",
                                   modes: [.init(name: "Std", footprint: 20), .init(name: "Multi", footprint: 300)],
                                   details: GDTFFixtureDetails(modes: [
                                       GDTFModeDetails(name: "Std", footprints: [.init(dmxBreak: 1, footprint: 20)]),
                                       GDTFModeDetails(name: "Multi", footprints: [.init(dmxBreak: 1, footprint: 10), .init(dmxBreak: 2, footprint: 300)]),
                                   ]))
        let par = GDTFFixtureType(name: "Par", manufacturer: "Test", fileName: "Test@Par.gdtf", modes: [.init(name: "8ch", footprint: 8)])
        _ = doc.fixtureTypes.upsert(spot)
        _ = doc.fixtureTypes.upsert(par)
        self.doc = doc; self.layer = layer; self.spot = spot.id; self.par = par.id
    }

    @discardableResult
    mutating func add(_ name: String = "Fixture", type: FixtureTypeID? = nil, mode: String? = nil, patch: [DMXAddress] = [],
                      number: Int? = nil, id: String? = nil, product: String? = nil, x: Double = 0, y: Double = 0,
                      multipatchParent: NodeID? = nil) throws -> NodeID {
        let f = FixtureData(gdtf: type.map(GDTFReference.init), modeName: mode, patch: patch.isEmpty ? nil : DMXPatch(addresses: patch),
                            catalogProductID: product, fixtureID: id, fixtureIDNumeric: number, multipatchParentID: multipatchParent)
        return try doc.add(StageNode(name: name, kind: .fixture(f), transform: StageTransform(translation: SIMD3(x, y, 6)), layerID: layer))
    }

    mutating func spot(_ u: Int, _ a: Int, number: Int? = nil) throws -> NodeID {
        try add(type: spot, mode: "Std", patch: [DMXAddress(universe: u, address: a)], number: number)
    }

    func fixture(_ id: NodeID) -> FixtureData { doc.node(id)!.kind.fixture! }
}

func addr(_ u: Int, _ a: Int, break b: Int = 0) -> DMXAddress { DMXAddress(dmxBreak: b, universe: u, address: a) }

@Suite("Patch: footprints")
struct PatchFootprintTests {
    @Test func gdtfBreaksAreOneBasedPatchBreaksZeroBased() throws {
        var rig = PatchRig()
        let multi = try rig.add(type: rig.spot, mode: "Multi")
        let fp = PatchFootprints()
        let f = rig.fixture(multi)
        #expect(fp.footprint(of: f, dmxBreak: 0, in: rig.doc) == .known(channels: 10, source: .gdtfBreak))
        #expect(fp.footprint(of: f, dmxBreak: 1, in: rig.doc) == .known(channels: 300, source: .gdtfBreak))
        #expect(fp.footprint(of: f, dmxBreak: 2, in: rig.doc) == .unknown(.breakNotInMode))
        #expect(fp.modeBreaks(of: f, in: rig.doc) == [0, 1])
        #expect(PatchFootprints.gdtfBreak(forPatchBreak: 0) == 1)
        #expect(PatchFootprints.patchBreak(forGDTFBreak: 1) == 0)
    }

    @Test func modeFootprintOnlyCoversBreakZero() throws {
        var rig = PatchRig()
        let par = try rig.add(type: rig.par, mode: "8ch")
        let f = rig.fixture(par)
        #expect(PatchFootprints().footprint(of: f, dmxBreak: 0, in: rig.doc) == .known(channels: 8, source: .gdtfMode))
        #expect(PatchFootprints().footprint(of: f, dmxBreak: 1, in: rig.doc) == .unknown(.breakNotInMode))
    }

    @Test func unknownReasons() throws {
        var rig = PatchRig()
        let noMode = try rig.add(type: rig.spot)
        let badMode = try rig.add(type: rig.spot, mode: "Nope")
        let missing = try rig.add(type: FixtureTypeID(), mode: "Std")
        let bare = try rig.add()
        let catalog = try rig.add(product: "robe-megapointe")
        let fp = PatchFootprints()
        #expect(fp.footprint(of: rig.fixture(noMode), dmxBreak: 0, in: rig.doc) == .unknown(.noMode))
        #expect(fp.footprint(of: rig.fixture(badMode), dmxBreak: 0, in: rig.doc) == .unknown(.modeNotFound))
        #expect(fp.footprint(of: rig.fixture(missing), dmxBreak: 0, in: rig.doc) == .unknown(.fixtureTypeMissing))
        #expect(fp.footprint(of: rig.fixture(bare), dmxBreak: 0, in: rig.doc) == .unknown(.noFixtureType))
        #expect(fp.footprint(of: rig.fixture(catalog), dmxBreak: 0, in: rig.doc) == .unknown(.noFixtureType))

        let withFallback = PatchFootprints(catalogFallback: ["robe-megapointe": 34])
        #expect(withFallback.footprint(of: rig.fixture(catalog), dmxBreak: 0, in: rig.doc) == .known(channels: 34, source: .catalogFallback))
        // GDTF wins over the catalog when both are present.
        let both = try rig.add(type: rig.par, mode: "8ch", product: "robe-megapointe")
        #expect(withFallback.footprint(of: rig.fixture(both), dmxBreak: 0, in: rig.doc).channels == 8)
    }
}

@Suite("Patch: report and conflicts")
struct PatchReportTests {
    @Test func rowsAreTheUnionOfModeAndPatchedBreaks() throws {
        var rig = PatchRig()
        let multi = try rig.add("Multi", type: rig.spot, mode: "Multi", patch: [addr(1, 1)], number: 1, id: "1")
        let unpatched = try rig.add("Loose", type: rig.par, mode: "8ch")
        let unknown = try rig.add("Bare")
        let report = rig.doc.patchReport()
        #expect(report.entries.map(\.slot) == [PatchSlot(multi), PatchSlot(multi, dmxBreak: 1), PatchSlot(unpatched), PatchSlot(unknown)])
        #expect(report.entries.map(\.address) == [addr(1, 1), nil, nil, nil])
        #expect(report.entries[0].absoluteAddress == 1)
        #expect(report.entries[0].lastChannel == 10)
        #expect(report.entries[0].fixtureID == "1")
        #expect(report.issues.isEmpty, "unpatched breaks are not issues: \(report.issues)")
    }

    @Test func absoluteAddressSpansUniverses() throws {
        var rig = PatchRig()
        try rig.spot(3, 7)
        #expect(rig.doc.patchReport().entries[0].absoluteAddress == 2 * 512 + 7)
    }

    @Test func overlapsInOneUniverseOnly() throws {
        var rig = PatchRig()
        let a = try rig.spot(1, 1)     // 1…20
        let b = try rig.spot(1, 21)    // 21…40: adjacent, fine
        let c = try rig.spot(1, 35)    // 35…54: overlaps b on 35…40
        try rig.spot(2, 1)             // same address, other universe: fine
        let report = rig.doc.patchReport()
        #expect(report.issues == [.overlap(PatchSlot(c), with: PatchSlot(b), universe: 1, channels: 35...40)])
        #expect(report.issues(for: a).isEmpty)
        #expect(report.hasErrors)
    }

    @Test func multiBreakFixturesOverlapPerBreak() throws {
        var rig = PatchRig()
        // Break 1 (300 channels) in universe 2 at 100…399.
        let multi = try rig.add(type: rig.spot, mode: "Multi", patch: [addr(1, 1), addr(2, 100, break: 1)])
        let victim = try rig.spot(2, 390)
        // A fixture whose own breaks overlap each other.
        let selfish = try rig.add(type: rig.spot, mode: "Multi", patch: [addr(3, 1), addr(3, 5, break: 1)])
        let issues = rig.doc.patchReport().issues
        #expect(issues.contains(.overlap(PatchSlot(victim), with: PatchSlot(multi, dmxBreak: 1), universe: 2, channels: 390...399)))
        #expect(issues.contains(.overlap(PatchSlot(selfish, dmxBreak: 1), with: PatchSlot(selfish, dmxBreak: 0), universe: 3, channels: 5...10)))
        #expect(issues.filter { $0.code == .overlap }.count == 2)
    }

    @Test func edgeAtChannel512() throws {
        var rig = PatchRig()
        let fits = try rig.spot(1, 493)      // 493…512
        let over = try rig.spot(2, 494)      // 494…513
        let last = try rig.add(type: rig.par, mode: "8ch", patch: [addr(3, 512)])
        let report = rig.doc.patchReport()
        #expect(report.issues(for: fits).isEmpty)
        #expect(report.issues(for: over) == [.exceedsUniverse(PatchSlot(over), universe: 2, address: 494, footprint: 20)])
        #expect(report.issues(for: last) == [.exceedsUniverse(PatchSlot(last), universe: 3, address: 512, footprint: 8)])
        // Usage is clamped to the universe.
        #expect(report.usage(ofUniverse: 2)?.used == [494...512])
        #expect(report.usage(ofUniverse: 1)?.free == [1...492])
        #expect(report.usage(ofUniverse: 1)?.freeChannelCount == 492)
    }

    @Test func invalidAddressesAreReportedNotTrapped() throws {
        var rig = PatchRig()
        let zero = try rig.add(type: rig.spot, mode: "Std", patch: [addr(1, 0)])
        let high = try rig.add(type: rig.spot, mode: "Std", patch: [addr(1, 513)])
        let noUniverse = try rig.add(type: rig.spot, mode: "Std", patch: [addr(0, 1)])
        let huge = try rig.add(type: rig.spot, mode: "Std", patch: [addr(Int.min, Int.max)])
        let farUniverse = try rig.add(type: rig.spot, mode: "Std", patch: [addr(Int.max, 1)])
        let report = rig.doc.patchReport()
        #expect(report.issues(for: zero) == [.invalidAddress(PatchSlot(zero), universe: 1, address: 0)])
        #expect(report.issues(for: high) == [.invalidAddress(PatchSlot(high), universe: 1, address: 513)])
        #expect(report.issues(for: noUniverse).map(\.code) == [.invalidAddress])
        #expect(report.issues(for: huge).map(\.code) == [.invalidAddress])
        // An absurd universe (past DMXAddress.maximumUniverse, FIX-B): invalid, no trap, no absolute address.
        #expect(report.issues(for: farUniverse).map(\.code) == [.invalidAddress])
        #expect(report.entries.first { $0.nodeID == farUniverse }?.absoluteAddress == nil)
        #expect(report.universes.isEmpty)
        #expect(report.entries.allSatisfy { $0.absoluteAddress == nil && $0.lastChannel == nil })
    }

    @Test func unknownFootprintCountsAsOneChannel() throws {
        var rig = PatchRig()
        let bare = try rig.add(patch: [addr(1, 10)])
        let noMode = try rig.add(type: rig.spot, patch: [addr(1, 10)])
        let report = rig.doc.patchReport()
        #expect(report.issues.contains(.unknownFootprint(PatchSlot(bare), reason: .noFixtureType)))
        #expect(report.issues.contains(.unknownFootprint(PatchSlot(noMode), reason: .noMode)))
        #expect(report.issues.contains(.overlap(PatchSlot(noMode), with: PatchSlot(bare), universe: 1, channels: 10...10)))
        #expect(PatchIssue.unknownFootprint(PatchSlot(bare), reason: .noMode).severity == .warning)
        #expect(report.usage(ofUniverse: 1)?.hasUnknownFootprints == true)
        // Errors sort before warnings.
        #expect(report.issues.first?.severity == .error)
    }

    @Test func breakNotInModeIsAnUnknownFootprint() throws {
        var rig = PatchRig()
        let f = try rig.add(type: rig.spot, mode: "Std", patch: [addr(1, 1), addr(1, 100, break: 1)])
        let report = rig.doc.patchReport()
        #expect(report.issues == [.unknownFootprint(PatchSlot(f, dmxBreak: 1), reason: .breakNotInMode)])
    }

    @Test func duplicateBreak() throws {
        var rig = PatchRig()
        let f = try rig.add(type: rig.spot, mode: "Std", patch: [addr(1, 1), addr(1, 300)])
        let report = rig.doc.patchReport()
        #expect(report.issues == [.duplicateBreak(PatchSlot(f))])
        #expect(report.entries.map(\.index) == [0, 1])
    }

    @Test func duplicateFixtureIDsIgnoreMultipatchAndEmptyValues() throws {
        var rig = PatchRig()
        let a = try rig.add(number: 101, id: "A1")
        let b = try rig.add(number: 101, id: " A1 ")
        let parent = try rig.add(number: 7, id: "P")
        try rig.add(number: 7, id: "P", multipatchParent: parent)
        try rig.add(id: "")
        try rig.add(id: "   ")
        try rig.add()
        try rig.add()
        let issues = rig.doc.patchReport().issues
        #expect(issues == [.duplicateFixtureNumber(101, nodes: [a, b].sorted()), .duplicateFixtureID("A1", nodes: [a, b].sorted())])
        #expect(issues.allSatisfy { $0.severity == .error })
    }

    @Test func issueCodesAreStableKeys() {
        #expect(PatchIssue.Code.allCases.map(\.rawValue) == [
            "patch.overlap", "patch.exceedsUniverse", "patch.invalidAddress", "patch.unknownFootprint",
            "patch.duplicateBreak", "patch.duplicateFixtureNumber", "patch.duplicateFixtureID",
        ])
    }

    @Test func universeUsage() throws {
        var rig = PatchRig()
        try rig.spot(1, 1)
        try rig.spot(1, 21)
        try rig.spot(1, 100)
        try rig.add(type: rig.par, mode: "8ch", patch: [addr(4, 505)])
        let report = rig.doc.patchReport()
        #expect(report.universes.map(\.universe) == [1, 4])
        let u1 = try #require(report.usage(ofUniverse: 1))
        #expect(u1.used == [1...40, 100...119])
        #expect(u1.free == [41...99, 120...512])
        #expect(u1.usedChannelCount == 60)
        #expect(u1.largestFreeBlock == 393)
        #expect(u1.occupants.map(\.channels) == [1...20, 21...40, 100...119])
        #expect(report.usage(ofUniverse: 4)?.free == [1...504])
    }

    @Test func fixturesInsideSymbolsAreLeftOut() throws {
        var rig = PatchRig()
        try rig.spot(1, 1)
        // A symbol whose content holds a fixture on the same address.
        let symbol = SymbolDefinition(name: "Pipe")
        try rig.doc.addSymbol(symbol)
        let inner = StageNode(name: "Inner", kind: .fixture(FixtureData(gdtf: GDTFReference(fixtureTypeID: rig.spot), modeName: "Std",
                                                                     patch: DMXPatch(universe: 1, address: 1))))
        try rig.doc.insert(inner, into: .symbol(symbol.id))
        #expect(rig.doc.patchReport().entries.count == 1)
        #expect(rig.doc.patchReport().issues.isEmpty)
    }
}

@Suite("Patch: commands")
struct PatchCommandTests {
    @Test func setOneBreakKeepsTheOthers() throws {
        var rig = PatchRig()
        let f = try rig.add(type: rig.spot, mode: "Multi", patch: [addr(1, 1), addr(2, 1, break: 1)])
        let (after, change) = try checkApplyUndoRedo(SetPatchAddressCommand(f, addr(5, 50, break: 1)), on: rig.doc)
        #expect(after.node(f)?.kind.fixture?.patch == DMXPatch(addresses: [addr(1, 1), addr(5, 50, break: 1)]))
        #expect(change.changed == [f])
        // Patching an unpatched fixture creates its patch.
        let loose = try rig.add(type: rig.par, mode: "8ch")
        let (after2, _) = try checkApplyUndoRedo(SetPatchAddressCommand(loose, addr(1, 400)), on: rig.doc)
        #expect(after2.node(loose)?.kind.fixture?.patch == DMXPatch(universe: 1, address: 400))
    }

    @Test func invalidOrWrongTargetsThrowAndChangeNothing() throws {
        var rig = PatchRig()
        let f = try rig.spot(1, 1)
        let g = try rig.doc.add(group("G", layer: rig.layer))
        var doc = rig.doc
        #expect(throws: PatchError.invalidAddress(addr(1, 0))) { try SetPatchAddressCommand(f, addr(1, 0)).apply(to: &doc) }
        #expect(throws: PatchError.invalidAddress(addr(1, 513))) { try SetPatchesCommand([f: DMXPatch(universe: 1, address: 513)]).apply(to: &doc) }
        #expect(throws: PatchError.notAFixture(g)) { try SetPatchAddressCommand(g, addr(1, 1)).apply(to: &doc) }
        #expect(throws: PatchError.notAFixture(g)) { try UnpatchCommand([f, g]).apply(to: &doc) }
        #expect(throws: PatchError.notAFixture(g)) { try SetPatchesCommand([f: nil, g: nil]).apply(to: &doc) }
        #expect(doc == rig.doc)
    }

    @Test func unpatchAllOrSomeBreaks() throws {
        var rig = PatchRig()
        let multi = try rig.add(type: rig.spot, mode: "Multi", patch: [addr(1, 1), addr(2, 1, break: 1)])
        let single = try rig.spot(1, 100)
        let (oneBreak, _) = try checkApplyUndoRedo(UnpatchCommand([multi, single], breaks: [1]), on: rig.doc)
        #expect(oneBreak.node(multi)?.kind.fixture?.patch == DMXPatch(addresses: [addr(1, 1)]))
        #expect(oneBreak.node(single)?.kind.fixture?.patch == DMXPatch(universe: 1, address: 100))
        let (all, _) = try checkApplyUndoRedo(UnpatchCommand([multi, single]), on: rig.doc)
        #expect(all.node(multi)?.kind.fixture?.patch == nil)
        #expect(all.node(single)?.kind.fixture?.patch == nil)
        // Removing the last break leaves no patch (never address 0).
        let (last, _) = try checkApplyUndoRedo(UnpatchCommand([single], breaks: [0]), on: rig.doc)
        #expect(last.node(single)?.kind.fixture?.patch == nil)
    }

    @Test func setPatchesSortsBreaksAndTreatsEmptyAsUnpatched() throws {
        var rig = PatchRig()
        let f = try rig.spot(1, 1)
        let (after, _) = try checkApplyUndoRedo(SetPatchesCommand([f: DMXPatch(addresses: [addr(2, 1, break: 1), addr(1, 9)])]), on: rig.doc)
        #expect(after.node(f)?.kind.fixture?.patch?.addresses == [addr(1, 9), addr(2, 1, break: 1)])
        let (empty, _) = try checkApplyUndoRedo(SetPatchesCommand([f: DMXPatch(addresses: [])]), on: rig.doc)
        #expect(empty.node(f)?.kind.fixture?.patch == nil)
    }

    @MainActor
    @Test func undoAndRedoThroughTheStore() throws {
        var rig = PatchRig()
        let a = try rig.spot(1, 1, number: 2)
        let b = try rig.spot(1, 1, number: 1)
        let store = DocumentStore(document: rig.doc)
        #expect(store.document.patchReport().issues.map(\.code) == [.overlap])

        try store.apply(AutoPatchCommand([a, b], options: AutoPatchOptions(universe: 1)))
        #expect(store.undoActionName == "Auto-Patch")
        #expect(store.document.patchReport().issues.isEmpty)
        #expect(store.document.node(b)?.kind.fixture?.patch == DMXPatch(universe: 1, address: 1))
        #expect(store.document.node(a)?.kind.fixture?.patch == DMXPatch(universe: 1, address: 21))

        try store.apply(UnpatchCommand([a]))
        try store.apply(RenumberFixturesCommand([a, b], start: 10, order: .document))
        #expect(store.document.node(a)?.kind.fixture?.fixtureIDNumeric == 10)
        _ = try store.undo(); _ = try store.undo(); _ = try store.undo()
        #expect(store.document == rig.doc)
        _ = try store.redo(); _ = try store.redo(); _ = try store.redo()
        #expect(store.document.node(a)?.kind.fixture?.patch == nil)
        #expect(store.document.node(b)?.kind.fixture?.fixtureIDNumeric == 11)
        #expect(store.document.node(b)?.kind.fixture?.fixtureID == "11")
    }
}

@Suite("Patch: auto-patch")
struct AutoPatchTests {
    @Test func ordersByFixtureIDNaturallyAndLeavesGaps() throws {
        var rig = PatchRig()
        let a12 = try rig.add(type: rig.spot, mode: "Std", id: "A12")
        let a2 = try rig.add(type: rig.spot, mode: "Std", id: "A2")
        let n5 = try rig.add(type: rig.spot, mode: "Std", number: 5)
        let none = try rig.add(type: rig.spot, mode: "Std")
        let plan = try AutoPatch.plan([a12, a2, n5, none], in: rig.doc, options: AutoPatchOptions(universe: 3, startAddress: 10, gap: 2))
        #expect(plan.order == [n5, a2, a12, none])
        #expect(plan.patches[n5] == DMXPatch(universe: 3, address: 10))
        #expect(plan.patches[a2] == DMXPatch(universe: 3, address: 32))
        #expect(plan.patches[a12] == DMXPatch(universe: 3, address: 54))
        #expect(plan.patches[none] == DMXPatch(universe: 3, address: 76))
        #expect(plan.isComplete)
    }

    @Test func skipsChannelsOfOtherFixturesAndReusesItsOwn() throws {
        var rig = PatchRig()
        try rig.spot(1, 15)                                // 15…34, not selected
        try rig.add(type: rig.par, mode: "8ch", patch: [addr(1, 50)])  // 50…57, not selected
        let a = try rig.spot(1, 200, number: 1)            // selected: its 200…219 is released
        let b = try rig.spot(1, 1, number: 2)
        let c = try rig.spot(1, 1, number: 3)
        let plan = try AutoPatch.plan([c, b, a], in: rig.doc, options: AutoPatchOptions())
        #expect(plan.patches[a] == DMXPatch(universe: 1, address: 58))   // 1…14 too small; 35…49 too small
        #expect(plan.patches[b] == DMXPatch(universe: 1, address: 78))
        #expect(plan.patches[c] == DMXPatch(universe: 1, address: 98))
    }

    @Test func continuesInTheNextUniverseWithoutSplitting() throws {
        var rig = PatchRig()
        let ids = try (0..<3).map { try rig.add(type: rig.spot, mode: "Std", number: $0) }
        let plan = try AutoPatch.plan(ids, in: rig.doc, options: AutoPatchOptions(universe: 1, startAddress: 480))
        #expect(plan.patches[ids[0]] == DMXPatch(universe: 1, address: 480))   // 480…499
        #expect(plan.patches[ids[1]] == DMXPatch(universe: 2, address: 1))     // 500…519 would cross 512
        #expect(plan.patches[ids[2]] == DMXPatch(universe: 2, address: 21))
        var doc = rig.doc
        _ = try AutoPatchCommand(ids, options: AutoPatchOptions(universe: 1, startAddress: 480)).apply(to: &doc)
        #expect(doc.patchReport().issues.isEmpty)
    }

    @Test func exactFitAt512() throws {
        var rig = PatchRig()
        let ids = try (0..<2).map { try rig.add(type: rig.spot, mode: "Std", number: $0) }
        let plan = try AutoPatch.plan(ids, in: rig.doc, options: AutoPatchOptions(startAddress: 473))
        #expect(plan.patches[ids[0]] == DMXPatch(universe: 1, address: 473))
        #expect(plan.patches[ids[1]] == DMXPatch(universe: 1, address: 493))   // ends exactly on 512
    }

    @Test func multiBreakSequential() throws {
        var rig = PatchRig()
        let m = try rig.add(type: rig.spot, mode: "Multi", number: 1)
        let s = try rig.add(type: rig.spot, mode: "Std", number: 2)
        let plan = try AutoPatch.plan([m, s], in: rig.doc, options: AutoPatchOptions(startAddress: 300))
        // Break 0: 10 channels at 300; break 1: 300 channels don't fit in 310…512, so universe 2.
        #expect(plan.patches[m] == DMXPatch(addresses: [addr(1, 300), addr(2, 1, break: 1)]))
        #expect(plan.patches[s] == DMXPatch(universe: 2, address: 301))
    }

    @Test func multiBreakSameAddressInNextUniverses() throws {
        var rig = PatchRig()
        try rig.add(type: rig.par, mode: "8ch", patch: [addr(2, 5)])       // blocks 5…12 in universe 2
        let m1 = try rig.add(type: rig.spot, mode: "Multi", number: 1)
        let m2 = try rig.add(type: rig.spot, mode: "Multi", number: 2)
        let plan = try AutoPatch.plan([m1, m2], in: rig.doc, options: AutoPatchOptions(breakLayout: .sameAddressNextUniverses))
        // Break 1 (300 ch) at 1 in universe 2 collides with 5…12, so both breaks move to 13.
        #expect(plan.patches[m1] == DMXPatch(addresses: [addr(1, 13), addr(2, 13, break: 1)]))
        // m2: universe 2 is used up to 312, so no address in universe 1 leaves room for break 1 in
        // universe 2; universe 2 has no room for break 0 next to a free 300 in universe 3 either until
        // the search reaches universes 3 and 4.
        #expect(plan.patches[m2] == DMXPatch(addresses: [addr(3, 1), addr(4, 1, break: 1)]))
        var doc = rig.doc
        _ = try AutoPatchCommand([m1, m2], options: AutoPatchOptions(breakLayout: .sameAddressNextUniverses)).apply(to: &doc)
        #expect(doc.patchReport().issues.isEmpty, "\(doc.patchReport().issues)")
    }

    @Test func unknownFootprintsAreSkippedUnlessAssumed() throws {
        var rig = PatchRig()
        let bare = try rig.add(number: 1)
        let old = try rig.add(type: rig.spot, number: 2)
        let ok = try rig.spot(9, 9, number: 3)
        let plan = try AutoPatch.plan([bare, old, ok], in: rig.doc, options: AutoPatchOptions())
        #expect(plan.skipped == [AutoPatchSkip(nodeID: bare, reason: .unknownFootprint(dmxBreak: 0, .noFixtureType)),
                                 AutoPatchSkip(nodeID: old, reason: .unknownFootprint(dmxBreak: 0, .noMode))])
        #expect(plan.order == [ok])
        let assumed = try AutoPatch.plan([bare, old, ok], in: rig.doc, options: AutoPatchOptions(assumedFootprint: 4))
        #expect(assumed.order == [bare, old, ok])
        #expect(assumed.patches[ok] == DMXPatch(universe: 1, address: 9))
    }

    @Test func skippedFixturesKeepTheirChannels() throws {
        var rig = PatchRig()
        let unknown = try rig.add(patch: [addr(1, 1)], number: 1)    // unknown footprint: keeps 1…1
        let s = try rig.spot(1, 300, number: 2)
        let plan = try AutoPatch.plan([unknown, s], in: rig.doc, options: AutoPatchOptions())
        #expect(plan.patches[s] == DMXPatch(universe: 1, address: 2))
        #expect(plan.patches[unknown] == nil)
    }

    @Test func noSpaceWithoutNextUniverses() throws {
        var rig = PatchRig()
        let ids = try (0..<3).map { try rig.spot(7, 1 + $0 * 20, number: $0) }
        let options = AutoPatchOptions(universe: 1, startAddress: 480, continueInNextUniverses: false)
        let plan = try AutoPatch.plan(ids, in: rig.doc, options: options)
        #expect(plan.order == [ids[0]])
        #expect(plan.skipped.map(\.reason) == [.noSpace, .noSpace])
        // Their old channels may have been handed out, so they are unpatched rather than left in place.
        #expect(plan.patches[ids[1]] == .some(nil))
        var doc = rig.doc
        _ = try AutoPatchCommand(ids, options: options).apply(to: &doc)
        #expect(doc.node(ids[1])?.kind.fixture?.patch == nil)
        // Too large to ever fit after 480.
        #expect(try AutoPatch.plan([ids[0]], in: rig.doc, options: AutoPatchOptions(startAddress: 500, continueInNextUniverses: false)).skipped
                == [AutoPatchSkip(nodeID: ids[0], reason: .footprintTooLarge(dmxBreak: 0, channels: 20))])
    }

    @Test func lastUniverseBound() throws {
        var rig = PatchRig()
        let ids = try (0..<2).map { try rig.add(type: rig.spot, mode: "Std", number: $0) }
        let plan = try AutoPatch.plan(ids, in: rig.doc, options: AutoPatchOptions(universe: 5, startAddress: 500, lastUniverse: 5))
        #expect(plan.order.isEmpty)
        #expect(plan.skipped.count == 2)
        var doc = rig.doc
        #expect(throws: PatchError.self) {
            try AutoPatchCommand(ids, options: AutoPatchOptions(universe: 5, startAddress: 500, lastUniverse: 5)).apply(to: &doc)
        }
        #expect(doc == rig.doc)
    }

    @Test func invalidOptionsAndNonFixtures() throws {
        var rig = PatchRig()
        let g = try rig.doc.add(group("G", layer: rig.layer))
        #expect(throws: PatchError.invalidOptions) { try AutoPatch.plan([g], in: rig.doc, options: AutoPatchOptions(startAddress: 0)) }
        #expect(throws: PatchError.invalidOptions) { try AutoPatch.plan([g], in: rig.doc, options: AutoPatchOptions(universe: 0)) }
        #expect(throws: PatchError.invalidOptions) { try AutoPatch.plan([g], in: rig.doc, options: AutoPatchOptions(gap: -1)) }
        let plan = try AutoPatch.plan([g], in: rig.doc, options: AutoPatchOptions())
        #expect(plan.skipped == [AutoPatchSkip(nodeID: g, reason: .notAFixture)])
        var doc = rig.doc
        #expect(throws: PatchError.nothingToPatch(plan.skipped)) { try AutoPatchCommand([g], options: AutoPatchOptions()).apply(to: &doc) }
    }

    @Test func positionOrder() throws {
        var rig = PatchRig()
        let right = try rig.add(type: rig.par, mode: "8ch", x: 4, y: 0)
        let leftBack = try rig.add(type: rig.par, mode: "8ch", x: -4, y: 2)
        let leftFront = try rig.add(type: rig.par, mode: "8ch", x: -4.0000001, y: 0)   // same X within 1 mm
        let plan = try AutoPatch.plan([right, leftBack, leftFront], in: rig.doc, options: AutoPatchOptions(order: .leftToRight))
        #expect(plan.order == [leftFront, leftBack, right])
        let reversed = try AutoPatch.plan([right, leftBack, leftFront], in: rig.doc,
                                          options: AutoPatchOptions(order: .position([.init(.x, descending: true), .init(.y, descending: true)])))
        #expect(reversed.order == [right, leftBack, leftFront])
        let asGiven = try AutoPatch.plan([right, leftBack, leftFront], in: rig.doc, options: AutoPatchOptions(order: .selection))
        #expect(asGiven.order == [right, leftBack, leftFront])
        let byDocument = try AutoPatch.plan([leftFront, right, leftBack], in: rig.doc, options: AutoPatchOptions(order: .document))
        #expect(byDocument.order == [right, leftBack, leftFront])
    }

    @Test func autoPatchCommandUndoRedo() throws {
        var rig = PatchRig()
        let ids = try (0..<5).map { try rig.spot(1, 1, number: 5 - $0) }
        let (after, change) = try checkApplyUndoRedo(AutoPatchCommand(ids, options: AutoPatchOptions(gap: 1)), on: rig.doc)
        #expect(change.changed == Set(ids))
        #expect(after.patchReport().issues.isEmpty)
        #expect(after.node(ids[4])?.kind.fixture?.patch == DMXPatch(universe: 1, address: 1))
        #expect(after.node(ids[0])?.kind.fixture?.patch == DMXPatch(universe: 1, address: 85))
    }
}

@Suite("Patch: renumbering")
struct RenumberTests {
    @Test func renumbersInOrderWithStep() throws {
        var rig = PatchRig()
        let c = try rig.add(id: "C", x: 3)
        let a = try rig.add(id: "A", x: 1)
        let b = try rig.add(id: "B", x: 2)
        let (after, _) = try checkApplyUndoRedo(RenumberFixturesCommand([c, a, b], start: 101, step: 10, order: .leftToRight), on: rig.doc)
        #expect(after.node(a)?.kind.fixture?.fixtureIDNumeric == 101)
        #expect(after.node(b)?.kind.fixture?.fixtureIDNumeric == 111)
        #expect(after.node(c)?.kind.fixture?.fixtureIDNumeric == 121)
        #expect(after.node(c)?.kind.fixture?.fixtureID == "121")
        let (keepText, _) = try checkApplyUndoRedo(RenumberFixturesCommand([c, a, b], setsIDText: false), on: rig.doc)
        #expect(keepText.node(a)?.kind.fixture?.fixtureIDNumeric == 1)
        #expect(keepText.node(a)?.kind.fixture?.fixtureID == "A")
        #expect(keepText.patchReport().issues.isEmpty)
    }

    @Test func multipatchFixturesFollowTheirParent() throws {
        var rig = PatchRig()
        let parent = try rig.add(number: 50, id: "50")
        let child = try rig.add(number: 50, id: "50", multipatchParent: parent)
        let other = try rig.add(number: 60, id: "60")
        // The child is not selected: it still follows.
        let (after, change) = try checkApplyUndoRedo(RenumberFixturesCommand([other, parent], start: 1, order: .selection), on: rig.doc)
        #expect(after.node(other)?.kind.fixture?.fixtureIDNumeric == 1)
        #expect(after.node(parent)?.kind.fixture?.fixtureIDNumeric == 2)
        #expect(after.node(child)?.kind.fixture?.fixtureIDNumeric == 2)
        #expect(after.node(child)?.kind.fixture?.fixtureID == "2")
        #expect(change.changed == [parent, child, other])
        // Selected together, the child does not take a number of its own.
        let (both, _) = try checkApplyUndoRedo(RenumberFixturesCommand([parent, child, other], start: 1, order: .selection), on: rig.doc)
        #expect(both.node(child)?.kind.fixture?.fixtureIDNumeric == 1)
        #expect(both.node(other)?.kind.fixture?.fixtureIDNumeric == 2)
        #expect(both.patchReport().issues.isEmpty)
    }

    @Test func rejectsZeroStepAndNonFixtures() throws {
        var rig = PatchRig()
        let f = try rig.add()
        let g = try rig.doc.add(group("G", layer: rig.layer))
        var doc = rig.doc
        #expect(throws: PatchError.invalidOptions) { try RenumberFixturesCommand([f], step: 0).apply(to: &doc) }
        #expect(throws: PatchError.notAFixture(g)) { try RenumberFixturesCommand([f, g]).apply(to: &doc) }
        #expect(doc == rig.doc)
    }
}

@Suite("Patch: scale")
struct PatchScaleTests {
    /// The F-10 fixture-heavy stress rig at 10,000 objects. Catalog fixtures have no GDTF, so a
    /// 40-channel catalog fallback (the stride the generator patches with) gives them footprints.
    @Test func fixtureHeavyStressRig() throws {
        let doc = try StressDocuments.make(.fixtureHeavy, objects: 10_000)
        let products = Set(doc.fixtures().compactMap(\.fixture.catalogProductID))
        let footprints = PatchFootprints(catalogFallback: Dictionary(uniqueKeysWithValues: products.map { ($0, 40) }))
        let fixtureIDs = doc.fixtures().map(\.node.id)
        #expect(fixtureIDs.count > 5_000)

        let clock = ContinuousClock()
        var report = PatchReport(entries: [], issues: [], universes: [])
        let check = clock.measure { report = doc.patchReport(footprints: footprints) }
        #expect(report.entries.count == fixtureIDs.count)
        #expect(report.issues.isEmpty, "\(report.issues.prefix(5))")

        var patched = doc
        let auto = try clock.measure {
            _ = try AutoPatchCommand(fixtureIDs, options: AutoPatchOptions(gap: 2, order: .leftToRight), footprints: footprints)
                .apply(to: &patched)
        }
        var after = PatchReport(entries: [], issues: [], universes: [])
        let recheck = clock.measure { after = patched.patchReport(footprints: footprints) }
        #expect(after.issues.isEmpty, "\(after.issues.prefix(5))")
        // 12 fixtures of 40 + 2 per universe.
        #expect(after.universes.count == (fixtureIDs.count + 11) / 12)
        print("Patch, \(fixtureIDs.count) fixtures: report \(check), auto-patch \(auto), report after \(recheck)")
        #expect(check < .seconds(20) && auto < .seconds(30))
    }

    /// Everything on 1.1: one issue per fixture, not one per pair.
    @Test func tenThousandFixturesOnOneAddress() throws {
        var rig = PatchRig()
        for _ in 0..<10_000 {
            try rig.doc.add(StageNode(name: "F", kind: .fixture(FixtureData(gdtf: GDTFReference(fixtureTypeID: rig.spot), modeName: "Std",
                                                                             patch: DMXPatch(universe: 1, address: 1))), layerID: rig.layer))
        }
        let clock = ContinuousClock()
        var report = PatchReport(entries: [], issues: [], universes: [])
        let time = clock.measure { report = rig.doc.patchReport() }
        #expect(report.issues.count == 9_999)
        #expect(report.issues.allSatisfy { $0.code == .overlap })
        print("Patch, 10,000 fixtures on one address: report \(time)")
        #expect(time < .seconds(20))
    }
}
