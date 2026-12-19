import Foundation
import Testing
import VisionStageCore
@testable import AppLogic

// Card L3-01: the Looks & Cues programmer (selection, values, store / update / recall) and its
// edits through the editor's undo bridge.

@MainActor
@Suite("Look programmer")
struct LookProgrammerTests {
    let editor: StageEditor
    let fixtures: [NodeID]

    init() throws {
        editor = StageEditor(document: try SampleDocuments.demoRig())
        fixtures = LookProgrammer.fixtures(in: editor.document).map(\.id)
    }

    @Test func fixtureListIsSortedByFixtureNumber() {
        let items = LookProgrammer.fixtures(in: editor.document)
        #expect(items.count == 20)
        #expect(items.first?.label == "101")
        #expect(items.map(\.label) == items.map(\.label).sorted { Int($0)! < Int($1)! })
    }

    @Test func selectionFollowsTheEditor() throws {
        var p = LookProgrammer()
        p.editorSelected(fixtures[0], in: editor.document, adding: false)
        #expect(p.selection == [fixtures[0]])
        p.editorSelected(fixtures[1], in: editor.document, adding: true)
        p.editorSelected(fixtures[2], in: editor.document, adding: true)
        #expect(p.selection == Set(fixtures[0...2]))
        p.editorSelected(fixtures[1], in: editor.document, adding: true)     // toggles off
        #expect(p.selection == [fixtures[0], fixtures[2]])
        // Selecting something that is not a fixture leaves the programmer alone.
        let truss = try #require(editor.document.sceneNodeIDs().first { editor.document.node($0)?.kind.fixture == nil })
        p.editorSelected(truss, in: editor.document, adding: false)
        p.editorSelected(nil, in: editor.document, adding: false)
        #expect(p.selection == [fixtures[0], fixtures[2]])
    }

    @Test func valuesApplyToTheSelectionAndRelease() {
        var p = LookProgrammer()
        p.selection = [fixtures[0], fixtures[1]]
        p.setIntensity(1.4)                       // clamped
        p.setColor(LookColor(red: 0, green: 0.5, blue: 1))
        p.setPanTilt(pan: 45, tilt: -30)
        p.selection = [fixtures[1]]
        p.setZoom(15)
        p.setStrobe(-3)                           // clamped to open
        #expect(p.values[fixtures[0]] == FixtureLookState(intensity: 1, color: LookColor(red: 0, green: 0.5, blue: 1), pan: 45, tilt: -30))
        #expect(p.values[fixtures[1]]?.zoom == 15 && p.values[fixtures[1]]?.strobe == 0)
        #expect(p.isSet(.panTilt) && p.isSet(.zoom))
        p.release(.panTilt)
        #expect(p.values[fixtures[1]]?.pan == nil && p.values[fixtures[0]]?.pan == 45)   // only the selection
        #expect(!p.isSet(.panTilt))
        // The controls show the first selected fixture, programmer over the stage.
        let shown = p.displayed(order: fixtures, onStage: [fixtures[1]: FixtureLookState(intensity: 0.2, tilt: 10)])
        #expect(shown.intensity == 1 && shown.tilt == 10 && shown.zoom == 15)
        p.clear()
        #expect(p.isEmpty && p.selection == [fixtures[1]])
    }

    @Test func storeUpdateRecallAndUndo() throws {
        var p = LookProgrammer()
        p.selection = [fixtures[0]]
        p.setIntensity(0.5)
        // Store saves what is on stage: the programmer over playback.
        let playback: [NodeID: FixtureLookState] = [fixtures[0]: FixtureLookState(color: .white), fixtures[3]: FixtureLookState(intensity: 0)]
        let id = LookID()
        let name = LookProgrammer.nextLookName(in: editor.document.lightingProgram)
        #expect(name == "Look 1")
        #expect(editor.perform(p.storeLookCommand(name: name, id: id, playback: playback, in: editor.store.document)))
        let look = try #require(editor.document.lightingProgram.looks[id])
        #expect(look.states == [fixtures[0]: FixtureLookState(intensity: 0.5, color: .white), fixtures[3]: FixtureLookState(intensity: 0)])
        #expect(editor.isDirty && editor.canUndo)
        #expect(LookProgrammer.nextLookName(in: editor.document.lightingProgram) == "Look 2")

        // Update merges only what the programmer sets.
        p.clear()
        p.selection = [fixtures[3]]
        p.setPan(90)
        #expect(editor.perform(try p.updateLookCommand(id, in: editor.store.document)))
        #expect(editor.document.lightingProgram.looks[id]?.states[fixtures[3]] == FixtureLookState(intensity: 0, pan: 90))

        // Recall loads the look for editing.
        var q = LookProgrammer()
        q.recall(try #require(editor.document.lightingProgram.looks[id]))
        #expect(q.selection == [fixtures[0], fixtures[3]])
        #expect(q.values[fixtures[3]]?.pan == 90)

        // Record Cue: a look and its cue in one undo step.
        let r = q.recordCueCommand(lookName: "Look 2", fadeTime: 4, playback: [:], in: editor.store.document)
        #expect(editor.perform(r.command))
        #expect(editor.document.lightingProgram.cues == [r.cue])
        editor.undo()
        #expect(editor.document.lightingProgram.cues.isEmpty && editor.document.lightingProgram.looks.count == 1)
        editor.undo(); editor.undo()
        #expect(editor.document.lighting == nil)
        #expect(!editor.isDirty)
    }

    @Test func pruneDropsDeletedFixturesFromTheSelection() throws {
        var p = LookProgrammer()
        p.selection = [fixtures[0], fixtures[1]]
        p.setIntensity(0.3)
        var doc = editor.document
        try doc.removeNode(fixtures[0])
        p.prune(to: doc)
        #expect(p.selection == [fixtures[1]])
        #expect(p.values[fixtures[0]] != nil)        // kept for undo of the delete
    }
}
