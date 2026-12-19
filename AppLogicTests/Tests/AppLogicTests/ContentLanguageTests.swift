import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// CONTENT-01: English text from the packages that the app shows, and its French.
@Suite("Content language")
@MainActor
struct ContentLanguageTests {
    /// Every note the CSV reports (P1-01) can write has a French translation.
    @Test func csvReportNotesHaveFrench() throws {
        var notes: [String] = []
        for doc in [try SampleDocuments.festivalDemo(), try SampleDocuments.demoRig(), StageDocument()] {
            notes += EquipmentListCSVExporter.exportData(doc).1.notes.map(\.text)
            notes += FixtureScheduleCSVExporter.exportData(doc).1.notes.map(\.text)
        }
        let unique = Set(notes)
        #expect(unique.count == 4, "\(unique.sorted())")
        for note in unique { #expect(ReportFrench.isKnown(note), "\(note)") }
        #expect(ReportText.localized("32 fixture(s) are not patched.", language: "fr") == "32 appareil(s) non patché(s).")
        #expect(ReportText.localized("27 item(s) have no weight data: weight totals are estimates.", language: "fr")
                == "27 élément(s) sans poids connu : les totaux de poids sont des estimations.")
        #expect(ReportText.localized("The list is empty: no equipment in the exported scope.", language: "fr")
                == "La liste est vide : aucun matériel dans la sélection exportée.")
        #expect(ReportText.localized("The schedule is empty: no fixtures in the exported scope.", language: "fr")
                == "Le tableau est vide : aucun appareil dans la sélection exportée.")
        #expect(ImportReportSummary.label(forCategory: "items") == "Items")
        #expect(ImportReportSummary.label(forCategory: "fixtures") == "Fixtures")
    }

    /// Every note the PDF Sheets export (D3-01) can write has a French translation.
    @Test func pdfSheetNotesHaveFrench() throws {
        var doc = try SampleDocuments.festivalDemo()
        let empty = try PDFSheetExporter().exportData(doc).1.notes.map(\.text)
        // A sheet without viewports, and one whose equipment table is far too small.
        doc.sheets = SheetSet(sheets: [Sheet(), Sheet(viewports: [SheetViewport(content: .equipmentTable, tableSize: [100, 30])])])
        let notes = Set(empty + (try PDFSheetExporter().exportData(doc)).1.notes.map(\.text))
        #expect(notes.count == 3, "\(notes.sorted())")
        for note in notes { #expect(ReportFrench.isKnown(note), "\(note)") }
        #expect(ReportText.localized("2 sheet(s) have no viewports.", language: "fr") == "2 planche(s) sans fenêtre.")
        #expect(ImportReportSummary.label(forCategory: "sheets") == "Sheets")
        #expect(ImportReportSummary.label(forCategory: "viewports") == "Viewports")
    }

    /// Every English default action name of a core command goes through `CommandNames`, and each
    /// has a French translation in the string catalog.
    @Test func coreActionNamesAreLocalized() throws {
        let sources = Paths.root.appendingPathComponent("Packages/VisionStageCore/Sources/VisionStageCore")
        var defaults = Set<String>()
        let pattern = try Regex(#"actionName: String = "([^"]+)""#)
        for case let url as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for match in text.matches(of: pattern) { defaults.insert(String(match.output[1].substring!)) }
        }
        #expect(defaults.contains("Auto-Patch") && defaults.contains("Renumber Fixtures"))
        let mapping = try String(contentsOf: Paths.root.appendingPathComponent("VisionStage/Document/CommandNames.swift"),
                                 encoding: .utf8)
        let catalog = try JSONSerialization.jsonObject(
            with: Data(contentsOf: Paths.root.appendingPathComponent("VisionStage/Localizable.xcstrings"))) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        for name in defaults.sorted() {
            #expect(mapping.contains("case \"\(name)\":"), "\(name) is not in CommandNames")
            let key = name == "Group" ? "undo.group" : name
            let entry = strings[key] as? [String: Any]
            let fr = (entry?["localizations"] as? [String: Any])?["fr"]
            #expect(fr != nil, "no French for \(key)")
        }
        // Names the app localized itself, and unknown names, pass through.
        #expect(CommandNames.localized("Déplacer") == "Déplacer")
        #expect(CommandNames.localized("Add MegaPointe") == "Add MegaPointe")
    }
}

/// The About sheet and Mac About panel (CONTENT-01).
@Suite("About")
struct AboutInfoTests {
    @Test func acknowledgementsBecomePlainText() throws {
        let markdown = try String(contentsOf: Paths.root.appendingPathComponent("VisionStage/Acknowledgements.md"),
                                  encoding: .utf8)
        let text = AboutInfo.plainText(fromMarkdown: markdown)
        #expect(text.hasPrefix("VisionStage — Acknowledgements"))
        #expect(text.contains("GLTFKit2") && text.contains("Permission is hereby granted"))
        #expect(!text.contains("```") && !text.contains("## ") && !text.contains("Maintainers:"))
        #expect(!text.contains("\n\n\n"))
    }

    @Test func versionTextReadsTheBundle() {
        // The test bundle has no app version; the format still holds.
        #expect(AboutInfo.versionText(bundle: Bundle(for: BundleToken.self)).contains(" ("))
    }
}

private final class BundleToken {}
