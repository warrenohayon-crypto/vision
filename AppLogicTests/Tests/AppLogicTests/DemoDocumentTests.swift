import Foundation
import PDFKit
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// "New from Demo Rig": the demo's names follow the UI language (CONTENT-01), and the showcase demo
/// (DEMO-02) gives every panel real, clean data.
@Suite("Demo document")
@MainActor
struct DemoDocumentTests {
    @Test func namesFollowTheUILanguage() throws {
        let english = try StageFileDocument.demo(language: "en").editor.document
        let french = try StageFileDocument.demo(language: "fr-FR").editor.document
        #expect(english.info.title == "Summer Festival — Main Stage" && french.info.title == "Festival d'été — Grande scène")
        #expect(english.nodes.contains { $0.name == "Back Truss" } && english.nodes.contains { $0.name == "Hoist Front SR" })
        #expect(french.nodes.contains { $0.name == "Pont lointain" } && french.nodes.contains { $0.name == "Moteur face jardin" })
        #expect(english.nodes.ids == french.nodes.ids)
        // Any other language gets the English demo.
        #expect(try StageFileDocument.demo(language: "de").editor.document.info.title == "Summer Festival — Main Stage")
    }

    @Test func everyPanelHasCleanData() async throws {
        let file = try StageFileDocument.demo(language: "en")
        let editor = file.editor
        let doc = editor.document

        // Patch sheet (L1-02): every fixture patched from the document's channel table, no errors.
        let fixtures = doc.nodes.filter { $0.kind.fixture != nil }
        #expect(fixtures.count >= 18)
        #expect(Set(PatchChannelCounts(document: doc).channels.keys)
            == Set(fixtures.compactMap { $0.kind.fixture?.catalogProductID }))
        let patch = doc.patchReport(footprints: doc.patchFootprints)
        #expect(!patch.hasErrors)
        #expect(patch.issues.isEmpty, "\(patch.issues)")
        #expect(patch.entries.count == fixtures.count && patch.entries.allSatisfy(\.isPatched))

        // Rigging & Power (P1-02), through the panel's controller.
        let production = ProductionController.for(editor)
        production.showsOverlay = true
        await production.refreshNow()
        let rigging = try #require(production.rigging)
        #expect(rigging.runs.count >= 3 && rigging.runs.allSatisfy { $0.pointIDs.count >= 2 })
        #expect(rigging.points.count >= 6)
        #expect(rigging.worstSeverity != .red)
        #expect(rigging.points.allSatisfy { $0.status.severity != .red } && rigging.runs.allSatisfy { $0.status.severity != .red })
        #expect(!rigging.issues.contains { $0.severity == .red })
        let power = try #require(production.power)
        #expect(power.issues.isEmpty, "\(power.issues)")
        #expect(power.unassignedWatts == 0 && !power.circuits.isEmpty)
        production.showsOverlay = false

        // Equipment list (P1-01) and the overview.
        let equipment = EquipmentList(document: doc)
        #expect(equipment.totals.counts.placements > 0)
        #expect(equipment.totals.flownWeight > 0 && equipment.totals.groundWeight > 0 && equipment.totals.totalPower > 0)
        #expect(StageTotals(document: doc).activeCount > 0)

        // Looks & Cues (L3-01): the cue list plays, and each GO lights the rig.
        let program = doc.lightingProgram
        #expect(program.looks.count >= 2 && program.cues.count == 4 && program.missingFixtures(in: doc).isEmpty)
        var player = CuePlayer()
        for (k, cue) in program.cues.enumerated() {
            let went = player.go(program, at: Double(k) * 100)
            #expect(went)
            #expect(player.currentIndex(in: program) == k)
            let output = player.output(at: Double(k) * 100 + 50)
            #expect(output.values.contains { ($0.intensity ?? 0) > 0 }, "\(cue.name)")
        }

        // Presentation (P3-02): three views and an A/B option pair.
        let presentation = doc.presentationSetup
        #expect(presentation.viewpoints.count >= 3)
        #expect(presentation.options.count == 2 && presentation.optionGroups.count == 1)

        // Sheets (D3-01): the document's sheet prints as one PDF page.
        let sheets = SheetsModel(editor: editor)
        #expect(sheets.sheets.count == 1)
        let pdf = try #require(PDFDocument(data: await sheets.pdfData()))
        #expect(pdf.pageCount == 1)

        // The LED wall shows the bundled test pattern.
        let content = try #require(SampleDocuments.showcaseLEDContent)
        #expect(editor.resourceLibrary[SampleDocuments.showcaseLEDContentName] == content)
        #expect(editor.resourceURL(SampleDocuments.showcaseLEDContentName) != nil)

        // Save and reopen: the same document and content.
        let snapshot = file.makeSnapshot()
        #expect(snapshot.package.textures == [SampleDocuments.showcaseLEDContentName: content])
        let read = try StageFileDocument.read(try StageFileDocument.wrapper(for: snapshot.package))
        #expect(read.problems.isEmpty, "\(read.problems)")
        #expect(read.package.document == snapshot.package.document)
        #expect(read.package.textures == snapshot.package.textures)
        let reopened = StageFileDocument(package: read.package)
        #expect(reopened.editor.document == snapshot.package.document)
    }

    /// The notes every report export writes for the demo have French text (the app shows them in French).
    @Test func reportNotesForTheDemoHaveFrench() async throws {
        let doc = try StageFileDocument.demo(language: "en").editor.document
        var notes = EquipmentListCSVExporter.exportData(doc).1.notes.map(\.text)
        notes += FixtureScheduleCSVExporter.exportData(doc).1.notes.map(\.text)
        notes += RiggingCSVExporter.exportData(doc).1.notes.map(\.text)
        notes += PowerCSVExporter.exportData(doc).1.notes.map(\.text)
        notes += try PDFSheetExporter().exportData(doc).1.notes.map(\.text)
        for note in Set(notes) { #expect(ReportFrench.isKnown(note), "\(note)") }
        // A clean demo: nothing unpatched, nothing without weight.
        #expect(!notes.contains { $0.contains("not patched") || $0.contains("no weight data") }, "\(notes)")
    }
}
