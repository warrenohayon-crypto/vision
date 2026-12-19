//
//  CuePlaybackController.swift
//  VisionStage
//
//  Looks & Cues for one document (card L3-01): the programmer, cue playback (GO / BACK / jump /
//  release) and the display-rate loop that drives fades through `FixtureOutputHub`, the same
//  renderer path as live DMX input (no geometry rebuilds; only changed fixtures are redrawn).
//  Playback state is per window session and never saved; looks and cues are document edits
//  through `StageEditor.perform` (undoable).
//
//  API for other features (presentation mode, P3-02): `CuePlaybackController.for(editor)` then
//  `playCue(_:)`, `go()`, `back()`, `release()`.
//

import Foundation
import Observation
import VisionStageCore

@MainActor
@Observable
final class CuePlaybackController {
    @ObservationIgnored private static var controllers: [ObjectIdentifier: CuePlaybackController] = [:]

    /// The controller of `editor`'s document (created on first use).
    static func `for`(_ editor: StageEditor) -> CuePlaybackController {
        for c in controllers.values where c.editor == nil { c.stopLoop() }
        controllers = controllers.filter { $0.value.editor != nil }
        if let c = controllers[ObjectIdentifier(editor)] { return c }
        let c = CuePlaybackController(editor: editor)
        controllers[ObjectIdentifier(editor)] = c
        return c
    }

    // MARK: State shown in the panel

    var programmer = LookProgrammer() {
        didSet { if programmer.values != oldValue.values { pushOutput(); startLoopIfNeeded() } }
    }
    /// The look the Update / Recall / Rename buttons act on.
    var selectedLookID: LookID?
    /// The cue last fired, the one GO fires next, and the running fade (0...1).
    private(set) var currentCueID: CueID?
    private(set) var nextCueID: CueID?
    private(set) var fadeProgress: Double?
    /// The panel's "add to selection" switch: clicking fixtures in 3D/plan toggles them.
    var addsToSelection = false
    /// Release time for the Release button (seconds).
    var releaseTime: Double = 2
    /// Default fade for recorded cues.
    var defaultFadeTime: Double = 3
    /// True while a text field of the panel has focus: Space types a space instead of GO.
    @ObservationIgnored var isEditingText = false

    // MARK: Internals

    @ObservationIgnored private weak var editor: StageEditor?
    @ObservationIgnored private var player = CuePlayer()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    @ObservationIgnored private var designedCache: [NodeID: FixtureLookState]?

    private init(editor: StageEditor) {
        self.editor = editor
        observer = editor.store.addChangeObserver { [weak self] event in self?.documentChanged(event.change) }
        refreshStatus()
    }

    private var program: LightingProgram { editor?.store.document.lightingProgram ?? LightingProgram() }
    private var now: Double { FixtureOutputHub.now }

    // MARK: Transport

    /// Fires the next cue. Returns false at the end of the list (or without cues).
    @discardableResult
    func go() -> Bool {
        let fired = player.go(program, at: now, designed: designed)
        afterTransport()
        return fired
    }

    func back() {
        player.back(program, at: now, designed: designed)
        afterTransport()
    }

    /// Fires one cue with its own delay, fade and follow (presentation mode calls this).
    @discardableResult
    func playCue(_ id: CueID) -> Bool {
        let fired = player.play(id, in: program, at: now, designed: designed)
        afterTransport()
        return fired
    }

    /// Fades every fixture back to its designed state (and leaves the cue list).
    func release() {
        player.release(at: now, fadeTime: releaseTime, designed: designed)
        afterTransport()
    }

    // MARK: Looks and cues (document edits)

    /// The current playback output (what Store Look saves under the programmer).
    var playbackOutput: [NodeID: FixtureLookState] { player.output(at: now, designed: designed) }

    @discardableResult
    func storeLook(name: String? = nil) -> LookID? {
        guard let editor else { return nil }
        let id = LookID()
        let name = name ?? LookProgrammer.nextLookName(in: program)
        guard editor.perform(programmer.storeLookCommand(name: name, id: id, playback: playbackOutput, in: editor.store.document)) else { return nil }
        selectedLookID = id
        return id
    }

    func updateSelectedLook() {
        guard let editor, let id = selectedLookID else { return }
        do { editor.perform(try programmer.updateLookCommand(id, in: editor.store.document)) } catch { editor.errorMessage = String(describing: error) }
    }

    func recallSelectedLook() {
        guard let id = selectedLookID, let look = program.looks[id] else { return }
        programmer.recall(look)
    }

    @discardableResult
    func recordCue() -> CueID? {
        guard let editor else { return nil }
        let r = programmer.recordCueCommand(lookName: LookProgrammer.nextLookName(in: program), fadeTime: defaultFadeTime,
                                            playback: playbackOutput, in: editor.store.document)
        guard editor.perform(r.command) else { return nil }
        selectedLookID = r.cue.lookID
        return r.cue.id
    }

    func addCue(playing lookID: LookID) {
        guard let editor else { return }
        let index = player.currentIndex(in: program).map { $0 + 1 }
        do { editor.perform(try LightingCommands.addCue(Cue(lookID: lookID, fadeTime: defaultFadeTime), at: index, in: editor.store.document)) }
        catch { editor.errorMessage = String(describing: error) }
    }

    func renameLook(_ id: LookID, to name: String) {
        guard let editor, program.looks[id]?.name != name else { return }
        do { editor.perform(try LightingCommands.renameLook(id, to: name, in: editor.store.document)) } catch {}
    }

    func deleteLook(_ id: LookID) {
        guard let editor else { return }
        do { editor.perform(try LightingCommands.deleteLook(id, in: editor.store.document)) } catch {}
        if selectedLookID == id { selectedLookID = nil }
    }

    /// Edits a cue's timing or name. Repeated edits with the same `key` (a slider or stepper
    /// scrub) form one undo step; call ``endCueEdit(_:)`` when the control is released.
    func editCue(_ id: CueID, key: AnyHashable? = nil, _ body: (inout Cue) -> Void) {
        guard let editor, let command = try? LightingCommands.editCue(id, in: editor.store.document, body) else { return }
        if let key { editor.update(command, interaction: key) } else { editor.perform(command) }
    }

    func endCueEdit(_ key: AnyHashable) { editor?.endInteraction(key) }

    func indexOfCue(_ id: CueID) -> Int? { program.cueIndex(id) }

    func deleteCues(_ ids: Set<CueID>) {
        guard let editor, !ids.isEmpty else { return }
        editor.perform(LightingCommands.deleteCues(ids, in: editor.store.document))
    }

    func moveCues(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard let editor else { return }
        editor.perform(LightingCommands.moveCues(fromOffsets: offsets, toOffset: destination, in: editor.store.document))
    }

    // MARK: Output

    /// The designed colour and beam angle of each fixture (from the 3D view), cached until the
    /// document changes.
    private var designed: [NodeID: FixtureLookState] {
        if let designedCache { return designedCache }
        guard let editor else { return [:] }
        let d = FixtureOutputHub.for(editor).designedStates()
        if !d.isEmpty { designedCache = d }
        return d
    }

    private func documentChanged(_ change: DocumentChange) {
        designedCache = nil
        guard let editor else { return }
        programmer.prune(to: editor.store.document)
        if change.tables.contains(.lighting) || !change.removed.isEmpty || !change.added.isEmpty {
            player.refresh(program)
            if let id = selectedLookID, program.looks[id] == nil { selectedLookID = nil }
            pushOutput()
        }
    }

    private func afterTransport() {
        pushOutput()
        startLoopIfNeeded()
    }

    private func pushOutput() {
        guard let editor else { return }
        let t = now
        player.update(program, at: t, designed: designed)
        FixtureOutputHub.for(editor).setLooks(programmer: programmer.values, playback: player.output(at: t, designed: designed))
        refreshStatus()
    }

    private func refreshStatus() {
        let p = program
        let t = now
        let current = player.currentCueID, next = player.nextCue(in: p)?.id, progress = player.progress(at: t)
        if currentCueID != current { currentCueID = current }
        if nextCueID != next { nextCueID = next }
        if fadeProgress != progress { fadeProgress = progress }
    }

    /// Runs at display rate while a delay, fade or follow is pending, or something strobes.
    private func startLoopIfNeeded() {
        guard loop == nil, needsFrames else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: LiveInputController.frameInterval)
                guard let self, self.editor != nil else { return }
                self.pushOutput()
                if !self.needsFrames { self.loop = nil; return }
            }
        }
    }

    private var needsFrames: Bool {
        guard let editor else { return false }
        return player.isRunning(at: now) || FixtureOutputHub.for(editor).isAnimated
    }

    private func stopLoop() {
        loop?.cancel(); loop = nil
        if let observer, let editor { editor.store.removeChangeObserver(observer) }
        observer = nil
    }
}
