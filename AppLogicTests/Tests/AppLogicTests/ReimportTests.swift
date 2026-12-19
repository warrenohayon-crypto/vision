import Foundation
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

// Card I-08b: GDTF bytes kept with the document, re-import warnings, the stored centring offset
// and the French report text. `Synth` is the Interchange tests' synthetic MVR (I-02),
// symlinked here (SyntheticFiles.swift).

/// Imports `url` into `controller`'s document with `adjust` applied to the default settings, and
/// returns the review. Does not apply it.
@MainActor
func review(_ controller: ImportExportController, _ url: URL,
            _ adjust: (inout ImportSettings) -> Void = { _ in }) async throws -> (PreparedImport, ImportReportSummary) {
    controller.open(url)
    guard case var .options(_, settings) = controller.importStage else {
        throw TestFailure("expected options, got \(controller.importStage)")
    }
    adjust(&settings)
    controller.runImport(settings)
    await controller.waitForTask()
    guard case let .review(prepared, summary) = controller.importStage else {
        throw TestFailure("expected review, got \(controller.importStage)")
    }
    return (prepared, summary)
}

/// Exports the controller's document as MVR and returns the archive's entries.
@MainActor
func exportMVR(_ controller: ImportExportController) async throws -> (entries: [String: Data], report: ExportReport, data: Data) {
    controller.beginExport()
    let mvr = try #require(controller.exportableFormats.first { $0.id == "mvr" })
    controller.runExport(mvr)
    await controller.waitForTask()
    guard case let .done(file, _) = controller.exportStage else {
        throw TestFailure("expected an export, got \(controller.exportStage)")
    }
    defer { controller.cancelExport() }
    let data = try Data(contentsOf: file.url)
    let zip = try ZipArchive(data: data)
    var entries: [String: Data] = [:]
    for entry in zip.entries where !entry.isDirectory { entries[entry.name] = try zip.read(entry) }
    return (entries, file.report, data)
}

nonisolated struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

@Suite("GDTF files round trip (I-08b)")
@MainActor
struct GDTFRoundTripTests {
    static let gdtfName = "Robin MegaPointe.gdtf"

    /// Import the I-02 synthetic MVR → save the .vstage → reopen → export MVR: the GDTF entry of the
    /// export is the original file, byte for byte.
    @Test func importSaveReopenExportKeepsTheOriginalBytes() async throws {
        let original = Synth.gdtf()
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig(gdtf: original))
        let file = StageFileDocument.empty()
        let editor = file.editor
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        editor.undoManager = undoManager
        let controller = ImportExportController(editor: editor)
        let (prepared, _) = try await review(controller, url)
        #expect(prepared.result.gdtfFiles[Self.gdtfName] == original)
        #expect(grouped(undoManager) { controller.applyImport() })
        controller.cancelImport()

        // Save: the package holds the file, and its bytes are the original's.
        let snapshot = file.makeSnapshot()
        #expect(snapshot.package.gdtfFiles == [Self.gdtfName: original])
        let wrapper = try StageFileDocument.wrapper(for: snapshot.package)
        let saved = try VStageFileWrapper.contents(of: wrapper)
        #expect(saved.files.contains { $0.key.hasPrefix("gdtf/") && $0.value == original })

        // Reopen and export.
        let read = try StageFileDocument.read(wrapper)
        #expect(read.problems.isEmpty, "\(read.problems)")
        let reopened = StageFileDocument(package: read.package, readProblems: read.problems)
        let exportController = ImportExportController(editor: reopened.editor)
        let (entries, report, _) = try await exportMVR(exportController)
        #expect(entries[Self.gdtfName] == original)
        #expect(report.tally("gdtf").lost == 0)

        // A second save of the reopened document keeps the file too.
        #expect(reopened.makeSnapshot().package.gdtfFiles == [Self.gdtfName: original])
    }

    /// Undoing the import leaves its GDTF out of the next save (no file without a fixture type);
    /// redo brings it back.
    @Test func undoDropsTheImportsFilesFromTheSave() async throws {
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let file = StageFileDocument.empty()
        let editor = file.editor
        let controller = ImportExportController(editor: editor)
        _ = try await review(controller, url)
        #expect(controller.applyImport())
        #expect(file.makeSnapshot().package.gdtfFiles.keys.sorted() == [Self.gdtfName])
        editor.undo()
        #expect(editor.store.document.fixtureTypes.isEmpty)
        #expect(file.makeSnapshot().package.gdtfFiles.isEmpty)
        editor.redo()
        #expect(file.makeSnapshot().package.gdtfFiles.keys.sorted() == [Self.gdtfName])
    }

    /// Files of the opened package are written back even if no fixture type names them, as before.
    @Test func openedFilesAreKept() {
        let extra = Data("not referenced".utf8)
        let file = StageFileDocument(package: VStagePackage(document: StageDocument(), gdtfFiles: ["Other.gdtf": extra]))
        #expect(file.makeSnapshot().package.gdtfFiles == ["Other.gdtf": extra])
    }

    /// A document imported before the files were kept gets them from a no-op re-import.
    @Test func aNoOpReimportHandsOverTheFiles() async throws {
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let (editor, _) = makeEditor()
        let controller = ImportExportController(editor: editor)
        let (first, _) = try await review(controller, url)
        // Merged without the app (as before I-08b): the document has the types, not the files.
        #expect(editor.perform(first.command))
        controller.cancelImport()
        #expect(editor.gdtfFiles(for: editor.store.document).isEmpty)
        let (again, _) = try await review(controller, url)
        #expect(again.isNoOp)
        #expect(controller.applyImport())
        #expect(editor.gdtfFiles(for: editor.store.document) == [Self.gdtfName: Synth.gdtf()])
    }
}

@Suite("Stored centring offset (I-08b)")
@MainActor
struct OriginMemoryTests {
    static func deckWorld(_ doc: StageDocument) throws -> SIMD3<Double> {
        let deck = try #require(doc.sceneNodeIDs().first { doc.node($0)?.name == "Deck 2x1" })
        return try #require(doc.worldTransform(of: deck)).translation
    }

    @Test(arguments: [ImportSettings.Origin.centre, .centreOnFloor])
    func aChangedFileLandsInTheSamePlace(origin: ImportSettings.Origin) async throws {
        let (editor, undoManager) = makeEditor()
        let controller = ImportExportController(editor: editor)
        let first = try Paths.temporaryFile("rig.mvr", contents: Synth.rig(fixtureAX: 500))
        let (p1, _) = try await review(controller, first) { $0.origin = origin }
        let offset = try #require(p1.originOffset)
        #expect(offset != .zero)
        #expect(!p1.reusedStoredOrigin)
        #expect(grouped(undoManager) { controller.applyImport() })
        controller.cancelImport()
        let key = ImportOriginMemory.key(origin: origin, formatID: "mvr", fileName: "rig.mvr")
        #expect(ImportOriginMemory.decode(editor.store.document.foreignData[key]) == offset)
        let deckBefore = try Self.deckWorld(editor.store.document)

        // The same file again: nothing to do.
        let (same, _) = try await review(controller, first) { $0.origin = origin }
        #expect(same.isNoOp, "\(same.summary)")
        #expect(same.reusedStoredOrigin)
        controller.cancelImport()

        // A changed file (a fixture moved 8.5 m, so the bounds and their centre change), same name.
        let changed = try Paths.temporaryFile("rig.mvr", contents: Synth.rig(fixtureAX: 9000))
        let (p2, summary) = try await review(controller, changed) { $0.origin = origin }
        #expect(p2.reusedStoredOrigin && p2.originOffset == offset)
        #expect(summary.placement.contains { $0.hasPrefix("Same offset") })
        #expect(grouped(undoManager) { controller.applyImport() })
        controller.cancelImport()
        #expect(simd_distance(try Self.deckWorld(editor.store.document), deckBefore) < 1e-9)
        #expect(editor.store.document.sceneNodeIDs().count == p1.result.fragment.sceneNodeIDs().count)

        // Without reuse, the changed file is centred on its own bounds: the deck moves.
        let (p3, _) = try await review(controller, changed) { $0.origin = origin; $0.reuseStoredOrigin = false }
        #expect(!p3.reusedStoredOrigin && p3.originOffset != offset)
        controller.cancelImport()

        // Undo removes the stored offset with the first import.
        editor.undo()
        editor.undo()
        #expect(editor.store.document.foreignData[key] == nil)
    }

    @Test func keepingTheFileCoordinatesStoresNothing() async throws {
        let (editor, _) = makeEditor()
        let controller = ImportExportController(editor: editor)
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let (p, _) = try await review(controller, url)
        #expect(p.originOffset == nil)
        #expect(controller.applyImport())
        #expect(!editor.store.document.foreignData.keys.contains { $0.hasPrefix(ImportOriginMemory.prefix) })
    }

    @Test func offsetsReadBackExactly() {
        let offsets: [SIMD3<Double>] = [SIMD3(-0.1, 1.0 / 3.0, -12_345.678_901_234_5), SIMD3(.leastNonzeroMagnitude, -0.0, 1e300)]
        for o in offsets { #expect(ImportOriginMemory.decode(ImportOriginMemory.encode(o)) == o) }
        #expect(ImportOriginMemory.decode("1 2") == nil)
        #expect(ImportOriginMemory.decode("1 2 nan") == nil)
    }
}

@Suite("Re-import warnings (I-08b)")
@MainActor
struct ReimportWarningTests {
    /// The demo rig exported to MVR by the app, then imported back into itself.
    func exportedDemoRig() async throws -> (StageEditor, UndoManager, ImportExportController, URL) {
        let (editor, undoManager) = makeEditor(try SampleDocuments.demoRig())
        let controller = ImportExportController(editor: editor)
        let (_, _, data) = try await exportMVR(controller)
        let url = try Paths.temporaryFile("demo.mvr", contents: data)
        return (editor, undoManager, controller, url)
    }

    @Test func reviewSaysWhatTheReimportLoses() async throws {
        let (editor, _, controller, url) = try await exportedDemoRig()
        let before = editor.store.document
        let (prepared, summary) = try await review(controller, url)
        #expect(!prepared.impact.isEmpty)
        #expect(prepared.impact.count(.fixtureRelinked) > 0)
        // PERF-02: the parametric objects' parameters come back from VisionStage's UserData block.
        #expect(prepared.impact.count(.parametricToGeometry) + prepared.impact.count(.parametricParameters) == 0)
        #expect(summary.reimportIntro != nil)
        #expect(!summary.isClean)
        #expect(summary.reimport.map(\.kind) == prepared.impact.kinds)
        #expect(summary.reimport.allSatisfy { !$0.isSkipped && !$0.text.isEmpty })
        for line in summary.reimport { print("  ", line.text, "|", line.skipLabel) }
        // Every node it lists exists and would change.
        for id in prepared.impact.nodes.values.joined() {
            #expect(before.node(id) != nil)
            #expect(prepared.summary.updatedNodes.contains(id))
        }
        #expect(editor.store.document == before)
    }

    /// Skipping a kind keeps those objects as they are, and drops the placeholder fixture types
    /// (and their GDTF files) nothing uses any more.
    @Test func skippingAKindKeepsThoseObjects() async throws {
        let (editor, undoManager, controller, url) = try await exportedDemoRig()
        let before = editor.store.document
        let (prepared, _) = try await review(controller, url)
        let relinked = try #require(prepared.impact.nodes[.fixtureRelinked])
        let parametric = (prepared.impact.nodes[.parametricToGeometry] ?? []) + (prepared.impact.nodes[.parametricParameters] ?? [])

        for kind in prepared.impact.kinds { controller.setSkipped(kind, true) }
        guard case let .review(skipping, summary) = controller.importStage else { Issue.record("no review"); return }
        #expect(skipping.skipped == Set(prepared.impact.kinds))
        #expect(summary.reimport.allSatisfy { $0.isSkipped })
        #expect(skipping.impact == prepared.impact)  // still listed, with the option on
        #expect(skipping.summary.updatedNodes.count < prepared.summary.updatedNodes.count)

        #expect(grouped(undoManager) { controller.applyImport() })
        let after = editor.store.document
        for id in relinked + parametric {
            #expect(after.node(id)?.kind == before.node(id)?.kind, "\(before.node(id)?.name ?? "?")")
        }
        // No fixture type, mesh or material was added that nothing uses.
        let added = Set(after.fixtureTypes.ids).subtracting(before.fixtureTypes.ids)
        let used = Set(after.fixtures().compactMap { $0.fixture.gdtf?.fixtureTypeID })
        #expect(added.isSubset(of: used))
        let (meshes, materials) = Self.references(after)
        #expect(Set(after.meshes.ids).subtracting(before.meshes.ids).isSubset(of: meshes))
        #expect(Set(after.materials.ids).subtracting(before.materials.ids).isSubset(of: materials))
        #expect(Set(editor.gdtfFiles(for: after).keys).isSubset(of: Set(after.fixtureTypes.values.map(\.fileName))))

        // Turning an option off again plans the loss back in.
        controller.cancelImport()
        editor.undo()
        _ = try await review(controller, url)
        controller.setSkipped(.fixtureRelinked, true)
        controller.setSkipped(.fixtureRelinked, false)
        guard case let .review(again, _) = controller.importStage else { Issue.record("no review"); return }
        #expect(again.skipped.isEmpty)
        #expect(again.summary == prepared.summary)
    }

    /// Every mesh and material a node, a symbol's content or a fixture type refers to.
    static func references(_ doc: StageDocument) -> (meshes: Set<MeshID>, materials: Set<MaterialID>) {
        var meshes = Set<MeshID>(), materials = Set<MaterialID>()
        func visit(_ items: [GeometryItem]) {
            for item in items {
                if case .mesh(let ref) = item.source {
                    meshes.insert(ref.meshID)
                    materials.formUnion(ref.materials.compactMap { $0 })
                }
            }
        }
        for node in doc.nodes.values {
            switch node.kind {
            case .geometry(let g): visit(g.items)
            case .parametric(let p): visit(p.importedGeometry)
            case .fixture(let f): visit(f.geometry)
            default: break
            }
        }
        for type in doc.fixtureTypes.values {
            for model in type.details?.models ?? [] { if let id = model.meshID { meshes.insert(id) } }
        }
        for c in doc.classes.values { if let id = c.materialID { materials.insert(id) } }
        return (meshes, materials)
    }

    /// Skipping relinked fixtures keeps their GDTF type only: a patch changed in the file (the
    /// usual round trip: export, patch in a console, re-import) still comes in.
    @Test func skippingRelinkedFixturesKeepsTheFilesPatch() async throws {
        let (editor, _, controller, url) = try await exportedDemoRig()
        let before = editor.store.document
        let (prepared, _) = try await review(controller, url)
        controller.cancelImport()
        let id = try #require(prepared.impact.nodes[.fixtureRelinked]?.first)
        let old = try #require(before.node(id)?.kind.fixture)
        var result = prepared.result
        try result.fragment.updateNode(id) { node in
            guard case .fixture(var f) = node.kind else { return }
            f.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 1, universe: 9, address: 101)])
            node.kind = .fixture(f)
        }
        let again = try ImportPipeline.prepare(prepared.request, settings: prepared.settings, result: result,
                                               document: before, skipping: [.fixtureRelinked])
        #expect(ImportPipeline.apply(again, to: editor))
        let new = try #require(editor.store.document.node(id)?.kind.fixture)
        #expect(new.gdtf == old.gdtf)
        #expect(new.patch?.addresses.first?.universe == 9 && new.patch?.addresses.first?.address == 101)
    }

    /// The same file without VisionStage's UserData block (as another application would write it
    /// back) still warns that the decks and trusses lose their parameters.
    @Test func aFileWithoutVisionStagesBlockStillWarns() async throws {
        let (editor, _) = makeEditor(try SampleDocuments.demoRig())
        let controller = ImportExportController(editor: editor)
        var (entries, _, _) = try await exportMVR(controller)
        let scene = entries.removeValue(forKey: "GeneralSceneDescription.xml")
        let xml = String(decoding: try #require(scene), as: UTF8.self)
        let stripped = xml.replacingOccurrences(of: #"<Data provider="VisionStage"[\s\S]*?</Data>"#, with: "", options: .regularExpression)
        #expect(stripped != xml)
        let url = try Paths.temporaryFile("demo-elsewhere.mvr", contents: Synth.mvr(xml: stripped, files: entries))
        let (prepared, _) = try await review(controller, url)
        #expect(prepared.impact.count(.parametricToGeometry) > 0)
        #expect(prepared.impact.count(.parametricParameters) > 0)
    }

    /// A deck edited after the export: re-importing the older file gives it the file's (older)
    /// parameters. That is an update from the file, not a loss.
    @Test func restoredParametersWithOtherValuesAreNotALoss() async throws {
        let (editor, _, controller, url) = try await exportedDemoRig()
        let deckID = try #require(editor.store.document.nodes.values.first { $0.kind.parametric?.typeID == .deck }?.id)
        var deck = try #require(editor.store.document.node(deckID)?.kind.parametric)
        deck[parameter: "width"] = .length(3)
        let kind = NodeProperty<NodeKind>(name: "kind", get: { $0.kind }, set: { $0.kind = $1 })
        _ = try editor.store.apply(SetNodeValuesCommand(kind, values: [deckID: .parametric(deck)], actionName: "Edit"))
        let (prepared, _) = try await review(controller, url)
        #expect(prepared.summary.updatedNodes.contains(deckID))
        #expect(prepared.impact.nodes.values.joined().contains(deckID) == false)
        #expect(ReimportImpact.loss(from: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(2)])),
                                    to: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(3)]))) == nil)
        #expect(ReimportImpact.loss(from: .parametric(ParametricObject(typeID: .truss, parameters: ["length": .length(2)], catalogProductID: "t")),
                                    to: .parametric(ParametricObject(typeID: .truss))) == .parametricParameters)
    }

    @Test func aPlainImportHasNoWarning() async throws {
        let (editor, _) = makeEditor()
        let controller = ImportExportController(editor: editor)
        let url = try Paths.temporaryFile("rig.mvr", contents: Synth.rig())
        let (prepared, summary) = try await review(controller, url)
        #expect(prepared.impact.isEmpty)
        #expect(summary.reimport.isEmpty && summary.reimportIntro == nil)
    }
}

@Suite("Report text in the UI language (I-08b, P3-01)")
@MainActor
struct ReportFrenchTests {
    static let samples = [
        "Units: mm (from the file).",
        "Robin MegaPointe.gdtf is not in the archive; its fixtures keep a placeholder type.",
        "SPLINE entities are not supported",
        "Something new happened.",
    ]

    /// English is the development language: the packages' English text is shown unchanged.
    @Test func englishShowsThePackagesText() {
        for english in Self.samples {
            #expect(ReportText.localized(english, language: "en") == english)
            #expect(ReportText.localized(english, language: "en-GB") == english)
        }
        // A language without report translations falls back to English, like the UI.
        #expect(ReportText.localized(Self.samples[0], language: "de") == Self.samples[0])
    }

    /// French goes through the translation table; unknown text stays English.
    @Test func frenchUsesTheTranslations() {
        #expect(ReportText.localized(Self.samples[0], language: "fr") == "Unités : mm (lu dans le fichier).")
        #expect(ReportText.localized(Self.samples[1], language: "fr-CA")
                == "Robin MegaPointe.gdtf n’est pas dans l’archive : ses appareils gardent un type provisoire.")
        #expect(ReportText.localized(Self.samples[2], language: "fr") == "Les entités SPLINE ne sont pas prises en charge")
        #expect(ReportText.localized(Self.samples[3], language: "fr") == Self.samples[3])
        for english in Self.samples { #expect(ReportText.localized(english, language: "fr") == ReportFrench.text(english)) }
    }

    @Test func knownMessagesAreTranslated() {
        let cases: [(String, String)] = [
            ("Units: mm (from the file).", "Unités : mm (lu dans le fichier)."),
            ("Robin MegaPointe.gdtf is not in the archive; its fixtures keep a placeholder type.",
             "Robin MegaPointe.gdtf n’est pas dans l’archive : ses appareils gardent un type provisoire."),
            ("Robe Lighting Robin MegaPointe → catalog product robe-megapointe (by partial name).",
             "Robe Lighting Robin MegaPointe → produit du catalogue robe-megapointe (nom partiel)."),
            ("$INSUNITS = 99 is not a length unit VisionStage knows; the unit was assumed.",
             "$INSUNITS = 99 n’est pas une unité connue : l’unité a été supposée."),
            ("SPLINE entities are not supported", "Les entités SPLINE ne sont pas prises en charge"),
        ]
        for (english, french) in cases { #expect(ReportFrench.text(english) == french) }
        // Unknown text stays as it is.
        #expect(ReportFrench.text("Something new happened.") == "Something new happened.")
        #expect(!ReportFrench.isKnown("Units: mm (from the file). And more"))
    }

    /// Runs the real importers and the MVR exporter on the test files, and lists the messages that
    /// stay in English. The common ones must be translated.
    @Test func realReportsAreMostlyFrench() async throws {
        let registry = AppInterchange.registry
        var texts: [String] = []
        func collect(_ report: InterchangeReport) {
            texts += report.notes.map(\.text) + report.messages.map(\.text)
        }
        for url in [try Paths.temporaryFile("rig.mvr", contents: Synth.rig()),
                    try Paths.temporaryFile("nogdtf.mvr", contents: Synth.rig(gdtf: nil)),
                    Paths.meshFixture("cubes.obj"), Paths.meshFixture("cubes_mm_zup.stl")] {
            collect(try await registry.importFile(at: url).report)
        }
        let dxf = Paths.root.appendingPathComponent("Packages/VisionStageInterchange/Tests/Fixtures/DXF")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dxf.path))?.filter({ $0.hasSuffix(".dxf") }).sorted() ?? [] {
            if let result = try? await registry.importFile(at: dxf.appendingPathComponent(name)) { collect(result.report) }
        }
        let doc = try SampleDocuments.demoRig()
        collect(try MVRExporter().exportData(doc, scope: .document, options: ExportOptions(includeHidden: true)).report)
        // An imported rig exported with its GDTF file.
        let rig = try await registry.importFile(at: try Paths.temporaryFile("rig.mvr", contents: Synth.rig()))
        var merged = StageDocument()
        _ = try ImportMergeCommand(rig).apply(to: &merged)
        collect(try MVRExporter().exportData(merged, scope: .document, options: ExportOptions(gdtfFiles: rig.gdtfFiles)).report)

        let unique = Array(Set(texts)).sorted()
        let english = unique.filter { !ReportFrench.isKnown($0) }
        print("Report texts: \(unique.count) distinct, \(english.count) left in English:")
        for text in english { print("  EN:", text) }
        #expect(unique.count > 20)
        // These come up in nearly every MVR import or export.
        let common = ["Units: ", "Up axis: ", "MVR 1.6 from ", "embedded unchanged.", "has no catalog product",
                      "is not in the archive; its fixtures keep a placeholder type."]
        for fragment in common {
            let matching = unique.filter { $0.contains(fragment) }
            #expect(!matching.isEmpty, "no message with \(fragment)")
            #expect(matching.allSatisfy { ReportFrench.isKnown($0) }, "\(matching)")
        }
    }

    /// The summary's report text goes through `ReportText` in the UI language: English in this
    /// test process (no French localization), so the package's text is shown as it is.
    @Test func theSummaryShowsTheUILanguage() async throws {
        let (editor, _) = makeEditor()
        let controller = ImportExportController(editor: editor)
        let url = try Paths.temporaryFile("nogdtf.mvr", contents: Synth.rig(gdtf: nil))
        let (_, summary) = try await review(controller, url)
        #expect(ReportText.uiLanguage.hasPrefix("en"))
        let english = try #require(summary.issues.first { $0.text.hasSuffix("its fixtures keep a placeholder type.") })
        #expect(ReportText.localized(english.text, language: "fr").hasSuffix("ses appareils gardent un type provisoire."))
    }
}
