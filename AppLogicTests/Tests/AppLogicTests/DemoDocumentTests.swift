import Foundation
import Testing
import VisionStageCore
@testable import AppLogic

/// "New from Demo Rig" (CONTENT-01): the demo's names follow the UI language.
@Suite("Demo document")
@MainActor
struct DemoDocumentTests {
    @Test func namesFollowTheUILanguage() throws {
        let english = try StageFileDocument.demo(language: "en").editor.document
        let french = try StageFileDocument.demo(language: "fr-FR").editor.document
        #expect(english.info.title == "New Event" && french.info.title == "Nouvel Événement")
        #expect(english.nodes.contains { $0.name == "Stairs SR" })
        #expect(french.nodes.contains { $0.name == "Escalier jardin" })
        #expect(english.nodes.ids == french.nodes.ids)
        // Any other language gets the English demo.
        #expect(try StageFileDocument.demo(language: "de").editor.document.info.title == "New Event")
    }
}
