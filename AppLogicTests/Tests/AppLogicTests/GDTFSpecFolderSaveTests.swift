import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// FIX-B (review finding #3): an MVR whose GDTFSpec names a file in a folder of the archive
/// (`fixtures/Robin MegaPointe.gdtf`) made every save and autosave throw `invalidResourceName`.
@Suite("GDTF spec in a folder saves (FIX-B)")
@MainActor
struct GDTFSpecFolderSaveTests {
    /// Import → save → write to disk → reopen → export MVR → save again: no throw, the GDTF keeps
    /// its spec and its bytes all the way.
    @Test(arguments: ["fixtures/Robin MegaPointe.gdtf", "a\\b/..\\Robin MegaPointe.gdtf"])
    func importSaveReopenExport(spec: String) async throws {
        let original = Synth.gdtf()
        let xml = Synth.rigXML().replacingOccurrences(of: "<GDTFSpec>Robin MegaPointe.gdtf</GDTFSpec>", with: "<GDTFSpec>\(spec)</GDTFSpec>")
        let data = Synth.mvr(xml: xml, files: ["truss.glb": Synth.triangle, spec: original])
        let url = try Paths.temporaryFile("rig.mvr", contents: data)
        let file = StageFileDocument.empty()
        let controller = ImportExportController(editor: file.editor)
        let (prepared, _) = try await review(controller, url)
        #expect(prepared.result.gdtfFiles == [spec: original])
        #expect(controller.applyImport())
        controller.cancelImport()

        let snapshot = file.makeSnapshot()
        let wrapper = try StageFileDocument.wrapper(for: snapshot.package)   // threw before FIX-B
        let packageURL = try Paths.temporaryFile("Show.vstage", contents: Data()).deletingLastPathComponent().appendingPathComponent("Saved.vstage")
        try wrapper.write(to: packageURL, options: .atomic, originalContentsURL: nil)

        let read = try StageFileDocument.read(try FileWrapper(url: packageURL))
        #expect(read.problems.isEmpty, "\(read.problems)")
        #expect(read.package.gdtfFiles == [spec: original])
        let reopened = StageFileDocument(package: read.package, readProblems: read.problems)
        let (entries, report, _) = try await exportMVR(ImportExportController(editor: reopened.editor))
        #expect(entries[spec] == original)
        #expect(report.tally("gdtf").lost == 0)
        #expect(throws: Never.self) { _ = try StageFileDocument.wrapper(for: reopened.makeSnapshot().package) }
    }

    /// A package that is already poisoned (an unstorable texture name, however it got there)
    /// still saves; the bad file is left out and listed.
    @Test func poisonedPackageStillSaves() throws {
        let package = VStagePackage(document: StageDocument(), textures: ["../escape.png": Data([1]), "ok.png": Data([2])])
        let contents = try VStageWriter(appVersion: "test").fileContents(of: package)
        #expect(contents.skippedResources == ["textures/../escape.png"])
        #expect(throws: Never.self) { _ = try StageFileDocument.wrapper(for: package) }
    }
}
