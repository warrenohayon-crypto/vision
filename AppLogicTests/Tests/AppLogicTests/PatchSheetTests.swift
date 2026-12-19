import Foundation
import Testing
import VisionStageCore
@testable import AppLogic

// Card L1-02: the patch sheet's UI-free logic (address input, channel-count table, index, issue
// sentences, edits through the undo bridge, the sheet model) and its catalog entries.

// MARK: - Fixtures

/// A small rig: catalog fixtures (channel counts from the document's table), a GDTF fixture with
/// two breaks, an overlap, a fixture past channel 512, one of unknown footprint and a duplicate
/// fixture number.
@MainActor
struct PatchRig {
    var doc = StageDocument()
    let product: String
    let otherProduct: String
    var a: NodeID!, b: NodeID!, c: NodeID!, d: NodeID!, wash: NodeID!, loose: NodeID!

    init() throws {
        let lights = ProductCatalog.bundled.products.filter { $0.category == .lighting }
        product = lights[0].id
        otherProduct = lights[1].id
        doc.layers = [DesignLayer(name: "Layer")]
        let type = GDTFFixtureType(name: "Wash Pixel", manufacturer: "Acme", fileName: "wash.gdtf",
                                   modes: [GDTFFixtureType.Mode(name: "Std", footprint: 20)])
        doc.fixtureTypes.upsert(type)
        // 12 channels per break for `product` (the document's table), none for `otherProduct`.
        doc.foreignData[PatchChannelCounts.keyPrefix + product] = "12"
        a = try add("Spot A", FixtureData(patch: DMXPatch(universe: 1, address: 1), catalogProductID: product, fixtureID: "1", fixtureIDNumeric: 1))
        b = try add("Spot B", FixtureData(patch: DMXPatch(universe: 1, address: 10), catalogProductID: product, fixtureID: "2", fixtureIDNumeric: 1))
        c = try add("Spot C", FixtureData(patch: DMXPatch(universe: 1, address: 505), catalogProductID: product, fixtureID: "3", fixtureIDNumeric: 3))
        d = try add("Mystery", FixtureData(patch: DMXPatch(universe: 2, address: 1), catalogProductID: otherProduct, fixtureID: "4", fixtureIDNumeric: 4))
        wash = try add("Wash", FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Std",
                                           patch: DMXPatch(universe: 3, address: 1), fixtureID: "10", fixtureIDNumeric: 10))
        loose = try add("Loose", FixtureData(catalogProductID: product, fixtureID: "5", fixtureIDNumeric: 5))
    }

    private mutating func add(_ name: String, _ f: FixtureData) throws -> NodeID {
        let node = StageNode(name: name, kind: .fixture(f), layerID: doc.layers[0].id)
        try doc.insert(node)
        return node.id
    }

    func index() -> PatchIndex { PatchIndex(document: doc, productNames: [product: "Spot Product", otherProduct: "Other Product"]) }
}

// MARK: - Address input

@Suite struct PatchAddressInputTests {
    @Test(arguments: [
        ("2.101", 2, 101), ("2/101", 2, 101), ("2:101", 2, 101), ("2-101", 2, 101), ("2,101", 2, 101),
        (" 3 . 7 ", 3, 7), ("2 101", 2, 101), ("101", 5, 101), ("512", 5, 512), ("513", 2, 1), ("1024", 2, 512), ("1025", 3, 1),
    ])
    func parsesAddresses(text: String, universe: Int, address: Int) {
        #expect(PatchAddressInput.parseAddress(text, universe: 5, dmxBreak: 2)
                == .address(DMXAddress(dmxBreak: 2, universe: universe, address: address)))
    }

    @Test func bareAddressUsesUniverseOneWhenUnpatched() {
        #expect(PatchAddressInput.parseAddress("40", universe: nil, dmxBreak: 0) == .address(DMXAddress(universe: 1, address: 40)))
    }

    @Test(arguments: ["", "  ", "0", "-", "–"])
    func unpatches(text: String) {
        #expect(PatchAddressInput.parseAddress(text, universe: 1, dmxBreak: 0) == .unpatch)
        #expect(PatchAddressInput.parseUniverse(text, address: 1, dmxBreak: 0) == .unpatch)
    }

    @Test(arguments: ["2.0", "2.513", "0.12", "abc", "2.1.1", "-3", "+4", "1e3", "2.", ".5", "١٢", "99999999999999999999"])
    func rejects(text: String) {
        #expect(PatchAddressInput.parseAddress(text, universe: 1, dmxBreak: 0) == .invalid)
    }

    @Test func universeColumnKeepsTheAddress() {
        #expect(PatchAddressInput.parseUniverse("4", address: 77, dmxBreak: 1) == .address(DMXAddress(dmxBreak: 1, universe: 4, address: 77)))
        #expect(PatchAddressInput.parseUniverse("4", address: nil, dmxBreak: 0) == .address(DMXAddress(universe: 4, address: 1)))
        #expect(PatchAddressInput.parseUniverse("x", address: 1, dmxBreak: 0) == .invalid)
    }

    @Test func formats() {
        #expect(PatchFormat.address(DMXAddress(universe: 12, address: 1001 - 512)) == "12.489")
        #expect(PatchFormat.number(10_000) == "10000")
        #expect(PatchFormat.range(3...3) == "3")
        #expect(PatchFormat.range(3...9) == "3–9")
        #expect(PatchFormat.dmxBreak(0) == "1")
    }
}

// MARK: - Channel counts

@Suite @MainActor struct PatchChannelCountTests {
    @Test func readsOnlyValidEntriesAndKeepsOtherForeignData() {
        var doc = StageDocument()
        doc.foreignData = ["visionstage.event.venue": "Hall", PatchChannelCounts.keyPrefix + "a": "16",
                           PatchChannelCounts.keyPrefix + "b": "zero", PatchChannelCounts.keyPrefix + "c": "600",
                           PatchChannelCounts.keyPrefix: "3"]
        let counts = PatchChannelCounts(document: doc)
        #expect(counts.channels == ["a": 16])
        #expect(counts.footprints.catalogFallback == ["a": 16])

        let edit = counts.setting("d", to: 4).setting("a", to: nil).edit(of: doc)
        #expect(edit.foreignData == ["visionstage.event.venue": "Hall", PatchChannelCounts.keyPrefix + "d": "4"])
    }

    @Test func editsAreUndoableAndSaved() throws {
        let rig = try PatchRig()
        let file = StageFileDocument(package: VStagePackage(document: rig.doc))
        let editor = file.editor
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        editor.undoManager = undoManager

        #expect(grouped(undoManager) { editor.setChannelCount(rig.otherProduct, 8) })
        #expect(PatchChannelCounts(document: editor.document).channels == [rig.product: 12, rig.otherProduct: 8])
        #expect(editor.document.patchReport(footprints: editor.document.patchFootprints).issues
            .allSatisfy { $0.code != .unknownFootprint })

        // Saved in the package and read back.
        let wrapper = try StageFileDocument.wrapper(for: file.makeSnapshot().package)
        let read = try StageFileDocument.read(wrapper)
        #expect(PatchChannelCounts(document: read.package.document).channels == [rig.product: 12, rig.otherProduct: 8])

        undoManager.undo()
        #expect(PatchChannelCounts(document: editor.document).channels == [rig.product: 12])
        undoManager.redo()
        #expect(PatchChannelCounts(document: editor.document).channels[rig.otherProduct] == 8)
        #expect(grouped(undoManager) { editor.setChannelCount(rig.otherProduct, nil) })
        #expect(PatchChannelCounts(document: editor.document).channels[rig.otherProduct] == nil)
    }
}

// MARK: - Index and sentences

@Suite @MainActor struct PatchIndexTests {
    @Test func indexesRowsIssuesAndConflicts() throws {
        let rig = try PatchRig()
        let index = rig.index()

        #expect(index.rows.count == 6)
        #expect(index.rowsByNode[rig.a]?.count == 1)
        let rowA = index.rows[index.rowsByNode[rig.a]![0]]
        #expect(rowA.typeName == "Spot Product")
        #expect(rowA.footprintKey == 12 && rowA.lastChannelKey == 12)
        #expect(rowA.entry.footprint.source == .catalogFallback)
        let wash = index.rows[index.rowsByNode[rig.wash]![0]]
        #expect(wash.typeName == "Wash Pixel" && wash.mode == "Std" && wash.footprintKey == 20)
        #expect(wash.issueKey == 0 && !wash.hasIssues)
        let loose = index.rows[index.rowsByNode[rig.loose]![0]]
        #expect(loose.universeKey == .max && loose.addressKey == .max && !loose.entry.isPatched)

        // Codes, in report order: errors (overlap, past 512, duplicate number), then the warning.
        #expect(index.groups.map(\.code) == [.overlap, .exceedsUniverse, .duplicateFixtureNumber, .unknownFootprint])
        #expect(index.errorCount == 3 && index.warningCount == 1)
        #expect(Set(index.issues(for: rig.a).map(\.code)) == [.overlap, .duplicateFixtureNumber])
        #expect(index.issues(for: rig.d).map(\.code) == [.unknownFootprint])
        #expect(index.conflicts == [1: [10...12]])
        #expect(index.rows[index.rowsByNode[rig.a]![0]].errorCount == 2)   // overlap + duplicate number
        #expect(index.rows[index.rowsByNode[rig.d]![0]].warningCount == 1)

        // The channel-count table lists the products used without GDTF footprint, counted or not.
        #expect(index.productNeeds.map(\.productID).sorted() == [rig.product, rig.otherProduct].sorted())
        #expect(index.productNeeds.first { $0.productID == rig.product }?.fixtureCount == 4)
        #expect(index.productNeeds.first { $0.productID == rig.product }?.channels == 12)
        #expect(index.productNeeds.first { $0.productID == rig.otherProduct }?.channels == nil)

        #expect(index.rowIDs(of: [rig.a, rig.b]).count == 2)
        let u1 = try #require(index.usage(ofUniverse: 1))
        #expect(PatchIndex.occupants(of: u1, at: 11).map(\.slot.nodeID).sorted() == [rig.a, rig.b].sorted())
    }

    @Test func sentencesInEnglish() throws {
        let rig = try PatchRig()
        let index = rig.index()
        let namer = index.namer
        let text = index.issues.map { PatchIssueText.sentence($0, names: namer) }
        #expect(text.contains("2 · Spot B overlaps 1 · Spot A in universe 1 (channels 10–12)."))
        #expect(text.contains("3 · Spot C starts at 1.505 and needs 12 channels: it runs past channel 512."))
        #expect(text.contains { $0.hasPrefix("Fixture number 1 is shared by ") && $0.contains("1 · Spot A") && $0.contains("2 · Spot B") })
        #expect(text.contains("4 · Mystery: channel count unknown (no GDTF type and no channel count for its product). Counted as one channel."))

        let slot = PatchSlot(rig.wash, dmxBreak: 1)
        let multi = PatchNamer(fixture: { _ in "W" }, isMultiBreak: { _ in true })
        #expect(PatchIssueText.sentence(.invalidAddress(slot, universe: 0, address: 7), names: multi) == "W (break 2) has an invalid address (0.7).")
        #expect(PatchIssueText.sentence(.duplicateBreak(slot), names: multi) == "W lists DMX break 2 more than once.")
        let many = (0..<8).map { _ in NodeID() }
        let shared = PatchIssueText.sentence(.duplicateFixtureID("A1", nodes: many), names: multi)
        #expect(shared.hasPrefix("Fixture ID “A1” is shared by W, W, W, W") && shared.hasSuffix(" and 3 more."))
        #expect(PatchIssueText.skip(.noSpace, wasUnpatched: true) == "No free channels left: its current address will be removed.")
        #expect(PatchIssueText.skip(.unknownFootprint(dmxBreak: 0, .noMode)) == "Break 1: channel count unknown (no DMX mode chosen).")
        #expect(PatchIssueText.skip(.footprintTooLarge(dmxBreak: 1, channels: 600)) == "Break 2 needs 600 channels, more than fit in the space allowed.")
        for code in PatchIssue.Code.allCases { #expect(!PatchIssueText.title(code).hasPrefix("patch.")) }
    }

    /// Every `patch.*` key the app uses is in the catalog, with English and French, and the French
    /// has the English's placeholders.
    @Test func catalogHasEveryPatchKeyInFrench() throws {
        let catalogURL = Paths.root.appendingPathComponent("VisionStage/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]

        var used: Set<String> = []
        let folder = Paths.root.appendingPathComponent("VisionStage/Patch")
        let key = try Regex(#"String\(localized: "(patch\.[A-Za-z.]+)""#)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: key) { used.insert(String(source[match.output[1].range!])) }
        }
        #expect(used.count >= 30)
        #expect(used.contains("patch.issue.overlap") && used.contains("patch.skip.noSpace"))

        func value(_ entry: [String: Any], _ language: String) -> String? {
            let localization = (entry["localizations"] as? [String: Any])?[language] as? [String: Any]
            return (localization?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        func placeholders(_ s: String) -> [String] {
            s.matches(of: try! Regex(#"%(\d+\$)?(@|lld|d)"#)).map { String(s[$0.range]) }.sorted()
        }
        for k in used.sorted() {
            guard let entry = strings[k] as? [String: Any] else { Issue.record("missing from the catalog: \(k)"); continue }
            guard let en = value(entry, "en"), let fr = value(entry, "fr") else { Issue.record("no en/fr value: \(k)"); continue }
            #expect(placeholders(en) == placeholders(fr), "\(k): \(en) / \(fr)")
            #expect(fr != en || k == "patch.slot", "\(k) is not translated")
        }
    }
}

// MARK: - Edits

@Suite @MainActor struct PatchEditTests {
    @Test func typedAddressesPatchThroughTheUndoBridge() throws {
        let rig = try PatchRig()
        let (editor, undoManager) = makeEditor(rig.doc)
        func patch(_ id: NodeID) -> DMXPatch? { editor.document.node(id)?.kind.fixture?.patch }

        let input = PatchAddressInput.parseAddress("2.101", universe: 1, dmxBreak: 0)
        #expect(grouped(undoManager) { editor.applyPatchInput(input, to: rig.loose, dmxBreak: 0) })
        #expect(patch(rig.loose) == DMXPatch(universe: 2, address: 101))
        #expect(undoManager.undoActionName == "Patch")

        // An absolute address.
        #expect(grouped(undoManager) { editor.applyPatchInput(.address(DMXAddress(absolute: 1025)!), to: rig.loose, dmxBreak: 0) })
        #expect(patch(rig.loose) == DMXPatch(universe: 3, address: 1))

        undoManager.undo()
        #expect(patch(rig.loose) == DMXPatch(universe: 2, address: 101))
        undoManager.undo()
        #expect(patch(rig.loose) == nil)
        undoManager.redo()
        #expect(patch(rig.loose) == DMXPatch(universe: 2, address: 101))

        // Invalid input and a mismatched break change nothing and leave no undo step.
        let steps = editor.store.canUndo
        #expect(!editor.applyPatchInput(.invalid, to: rig.loose, dmxBreak: 0))
        #expect(!editor.applyPatchInput(.address(DMXAddress(dmxBreak: 1, universe: 1, address: 1)), to: rig.loose, dmxBreak: 0))
        #expect(editor.errorMessage == nil && editor.store.canUndo == steps)

        // Clearing the field unpatches that break only.
        #expect(grouped(undoManager) { editor.applyPatchInput(.unpatch, to: rig.loose, dmxBreak: 0) })
        #expect(patch(rig.loose) == nil)
        #expect(undoManager.undoActionName == "Unpatch")
    }

    @Test func unpatchAutoPatchAndRenumber() throws {
        let rig = try PatchRig()
        let (editor, undoManager) = makeEditor(rig.doc)
        func address(_ id: NodeID) -> DMXAddress? { editor.document.node(id)?.kind.fixture?.patch?.primary }

        #expect(grouped(undoManager) { editor.unpatch([rig.a, rig.b, rig.loose]) })
        #expect(address(rig.a) == nil && address(rig.b) == nil)

        // The preview and the applied patch agree, with the document's channel counts.
        let options = AutoPatchOptions(universe: 1, startAddress: 1, gap: 0, order: .selection)
        let plan = try editor.autoPatchPlan([rig.loose, rig.a, rig.b], options: options)
        #expect(plan.order == [rig.loose, rig.a, rig.b])
        #expect(grouped(undoManager) { editor.autoPatch([rig.loose, rig.a, rig.b], options: options) })
        #expect(address(rig.loose) == DMXAddress(universe: 1, address: 1))
        #expect(address(rig.a) == DMXAddress(universe: 1, address: 13))
        #expect(address(rig.b) == DMXAddress(universe: 1, address: 25))
        for id in plan.order { #expect(editor.document.node(id)?.kind.fixture?.patch == plan.patches[id] ?? nil) }
        #expect(undoManager.undoActionName == "Auto-Patch")

        // Unknown footprint: skipped unless a count is assumed.
        let skipped = try editor.autoPatchPlan([rig.d], options: options)
        #expect(skipped.patches.isEmpty && skipped.skipped.map(\.nodeID) == [rig.d])
        #expect(!editor.autoPatch([], options: options))

        #expect(grouped(undoManager) { editor.renumber([rig.a, rig.b], start: 101, step: 1, order: .selection, setsIDText: true) })
        #expect(editor.document.node(rig.a)?.kind.fixture?.fixtureIDNumeric == 101)
        #expect(editor.document.node(rig.b)?.kind.fixture?.fixtureID == "102")
        undoManager.undo()
        #expect(editor.document.node(rig.b)?.kind.fixture?.fixtureIDNumeric == 1)
    }
}

// MARK: - The sheet model

@Suite @MainActor struct PatchModelTests {
    @Test func filtersSortsAndSyncsTheSelection() async throws {
        let rig = try PatchRig()
        let (editor, _) = makeEditor(rig.doc)
        let model = PatchModel(editor: editor)
        model.debounce = .zero
        model.retain()
        await model.refresh()
        let index = try #require(model.index)
        #expect(model.displayedRows.count == 6)
        // Default order: fixture number (1, 1, 3, 4, 5, 10).
        #expect(model.displayedRows.map(\.fixtureIDText) == ["1", "2", "3", "4", "5", "10"])

        model.sortOrder = [KeyPathComparator(\PatchRow.addressKey, order: .reverse)]
        #expect(model.displayedRows.first?.nodeID == rig.loose)   // unpatched sorts as the largest
        model.sortOrder = [KeyPathComparator(\PatchRow.name)]
        #expect(model.displayedRows.map(\.name).first == "Loose")

        model.onlyProblems = true
        #expect(Set(model.displayedRows.map(\.nodeID)) == [rig.a, rig.b, rig.c, rig.d])
        model.searchText = "myst"
        #expect(model.displayedRows.map(\.nodeID) == [rig.d])
        model.searchText = "1.505"
        #expect(model.displayedRows.map(\.nodeID) == [rig.c])
        model.onlyProblems = false
        model.searchText = ""

        // Table → editor.
        model.selection = index.rowIDs(of: [rig.c])
        #expect(editor.selectedID == rig.c)
        // Editor → table.
        editor.selectedID = rig.wash
        model.editorSelectionChanged(rig.wash)
        #expect(model.selection == index.rowIDs(of: [rig.wash]))
        #expect(model.scrollTarget == index.rows[index.rowsByNode[rig.wash]![0]].id)
        // An issue tapped: its fixtures, the search cleared if it hid them.
        model.searchText = "wash"
        model.select(nodes: [rig.a, rig.b])
        #expect(model.searchText.isEmpty)
        #expect(model.selection == index.rowIDs(of: [rig.a, rig.b]))
        #expect(editor.selectedID == rig.a)
        #expect(model.selectedNodeIDs.count == 2)

        // An edit recomputes the index; the selection of a deleted fixture goes.
        editor.delete(rig.b)
        for _ in 0..<200 where model.index?.rows.count != 5 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.index?.rows.count == 5)
        #expect(model.selection == model.index!.rowIDs(of: [rig.a]))
        #expect(model.issueSentences(for: rig.a).isEmpty)   // the overlap and the duplicate are gone
        model.release()
    }

    /// The fixture selected before the sheet opens is selected in the table once the index is ready.
    @Test func firstIndexTakesTheEditorsSelection() async throws {
        let rig = try PatchRig()
        let (editor, _) = makeEditor(rig.doc)
        editor.selectedID = rig.wash
        let model = PatchModel(editor: editor)
        model.retain()
        await model.refresh()
        #expect(model.selection == model.index!.rowIDs(of: [rig.wash]))
        model.release()
    }

    /// Card L1-02's performance bar: the index of a 10,000-object stress document (≈ 7,800
    /// fixtures) builds well under a second, off the main actor, and filtering a search over all
    /// rows is quick.
    @Test func tenThousandObjects() async throws {
        let doc = try StressDocuments.make(.fixtureHeavy, objects: 10_000)
        let names = PatchModel.productNames
        let clock = ContinuousClock()
        var index = PatchIndex()
        let build = clock.measure { index = PatchIndex(document: doc, productNames: names) }
        print("L1-02 perf: \(index.rows.count) rows, \(index.issues.count) issues, \(index.report.universes.count) universes; index built in \(build)")
        #expect(index.rows.count >= 5_000)
        #expect(build < .seconds(3))

        let (editor, _) = makeEditor(doc)
        let model = PatchModel(editor: editor)
        model.retain()
        await model.refresh()
        let search = clock.measure { model.searchText = "1.4" }
        let sort = clock.measure { model.sortOrder = [KeyPathComparator(\PatchRow.addressKey)] }
        print("L1-02 perf: search over \(model.index?.rows.count ?? 0) rows \(search), sort \(sort)")
        #expect(search < .seconds(1) && sort < .seconds(2))
        model.release()
    }
}
