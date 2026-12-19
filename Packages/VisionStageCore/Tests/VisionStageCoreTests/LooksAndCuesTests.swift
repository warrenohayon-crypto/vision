import Foundation
import Testing
@testable import VisionStageCore

/// Card L3-01: looks, cue list, crossfades and follows (with a fake clock), commands and the file.
@Suite("Looks and cues")
struct LooksAndCuesTests {
    let a = NodeID(), b = NodeID(), c = NodeID()
    let red = LookColor(red: 1, green: 0, blue: 0)
    let blue = LookColor(red: 0, green: 0, blue: 1)

    /// Two looks (A red full, B blue half, pan 90) and three cues.
    func program(fade: Double = 2, delay: Double = 0, follow: Double? = nil) -> (LightingProgram, [Cue]) {
        let l1 = Look(name: "Warm", states: [a: FixtureLookState(intensity: 1, color: red, pan: 0)])
        let l2 = Look(name: "Cold", states: [a: FixtureLookState(intensity: 0.5, color: blue, pan: 90),
                                             b: FixtureLookState(intensity: 1)])
        let l3 = Look(name: "Dark", states: [a: FixtureLookState(intensity: 0)])
        let cues = [Cue(lookID: l1.id, fadeTime: fade, delay: delay, followTime: follow),
                    Cue(lookID: l2.id, fadeTime: fade, delay: delay, followTime: follow),
                    Cue(lookID: l3.id, fadeTime: fade, delay: delay)]
        return (LightingProgram(looks: IDTable([l1, l2, l3]), cues: cues), cues)
    }

    // MARK: Interpolation

    @Test func endpointsAreExactAndEqualEndsDoNotMove() {
        let x = FixtureLookState(intensity: 0.3, color: LookColor(red: 0.2, green: 0.7, blue: 0.1), pan: 12)
        let y = FixtureLookState(intensity: 0.9, color: blue, pan: 40)
        #expect(LookInterpolation.mix(x, y, t: 0) == x)
        #expect(LookInterpolation.mix(x, y, t: 1) == y)
        #expect(LookInterpolation.mix(x, x, t: 0.37) == x)
        // A colour that is the same at both ends comes back bit-exact mid-fade (no OKLab noise).
        let z = FixtureLookState(intensity: 0.1, color: x.color)
        #expect(LookInterpolation.mix(x, z, t: 0.5).color == x.color)
    }

    @Test func colourFadesInOKLab() throws {
        let mid = LookInterpolation.mixOKLab(red, blue, 0.5)
        // Perceptual midpoint of red and blue is a fairly bright purple, not linear-RGB (0.5, 0, 0.5).
        #expect(mid.red > 0.5 && mid.blue > 0.5)
        #expect(mid.green < 0.4)
        // Round trip of a pure colour through OKLab is accurate.
        let back = LookInterpolation.mixOKLab(red, red, 0.5)
        #expect(abs(back.red - 1) < 1e-6 && abs(back.green) < 1e-6 && abs(back.blue) < 1e-6)
        // Grey stays grey.
        let grey = LookInterpolation.mixOKLab(LookColor(red: 0, green: 0, blue: 0), .white, 0.5)
        #expect(abs(grey.red - grey.green) < 1e-6 && abs(grey.green - grey.blue) < 1e-6)
    }

    @Test func panTakesTheShortestWayAndTiltDoesNot() {
        let x = FixtureLookState(pan: 170, tilt: 170), y = FixtureLookState(pan: -170, tilt: -170)
        let mid = LookInterpolation.mix(x, y, t: 0.5)
        #expect(abs(mid.pan! - 180) < 1e-9)          // through 180, not 0
        #expect(abs(mid.tilt! - 0) < 1e-9)           // tilt is mechanical: straight
        let q = LookInterpolation.mix(FixtureLookState(pan: 350), FixtureLookState(pan: 10), t: 0.25)
        #expect(abs(q.pan! - 355) < 1e-9)            // 20° forward through 360, not 340° back
    }

    @Test func unsetEndsUseDesignedValuesOrSnap() {
        let lit = FixtureLookState(intensity: 0.4, color: red, pan: 30, zoom: 10, strobe: 5)
        // Fading to unset without designed values: intensity heads for full, the rest hold, then
        // the fixture goes back to designed at the end.
        let half = LookInterpolation.mix(lit, nil, t: 0.5)
        #expect(abs(half.intensity! - 0.7) < 1e-9)
        #expect(half.color == red && half.pan == 30 && half.zoom == 10 && half.strobe == 5)
        #expect(LookInterpolation.mix(lit, nil, t: 1).isEmpty)
        // With designed colour and zoom the fade is continuous.
        let designed = FixtureLookState(color: .white, zoom: 20)
        let d = LookInterpolation.mix(lit, nil, t: 0.5, designed: designed)
        #expect(abs(d.zoom! - 15) < 1e-9)
        #expect(d.color != red && d.color != .white)
        // Unset → set snaps to the target at the start.
        let up = LookInterpolation.mix(nil, FixtureLookState(intensity: 0, pan: -45, strobe: 3), t: 0.01)
        #expect(up.pan == -45 && up.strobe == 3 && abs(up.intensity! - 0.99) < 1e-9)
        // Map version drops fixtures that end up with nothing set.
        #expect(LookInterpolation.mix([a: lit], [:], t: 1).isEmpty)
    }

    // MARK: Playback with a fake clock

    @Test func goCrossfadesOverTheFadeTime() {
        let (p, cues) = program(fade: 2)
        var player = CuePlayer()
        #expect(player.output(at: 0).isEmpty)
        let fired1 = player.go(p, at: 10); #expect(fired1)
        #expect(player.currentCueID == cues[0].id)
        // From designed (unset = full) to cue 1 (full red): intensity stays 1; colour snaps to red.
        #expect(player.output(at: 11)[a]?.color == red)
        player.update(p, at: 12)
        #expect(player.output(at: 12) == p.states(of: cues[0]))
        #expect(!player.isRunning(at: 12))

        let fired2 = player.go(p, at: 20); #expect(fired2)
        #expect(player.progress(at: 21) == 0.5)
        let mid = player.output(at: 21)
        #expect(abs(mid[a]!.intensity! - 0.75) < 1e-9)
        #expect(abs(mid[a]!.pan! - 45) < 1e-9)
        #expect(mid[b]!.intensity == 1)                        // unset (1) → 1
        player.update(p, at: 22.0001)
        #expect(player.output(at: 22.0001) == p.states(of: cues[1]))
    }

    @Test func delayHoldsThenFades() {
        let (p, cues) = program(fade: 1, delay: 3)
        var player = CuePlayer()
        player.go(p, at: 0); player.update(p, at: 10)
        player.go(p, at: 10)
        #expect(player.output(at: 12.9) == p.states(of: cues[0]))   // still holding
        #expect(player.progress(at: 12) == 0)
        #expect(player.isRunning(at: 12.9))
        #expect(abs(player.output(at: 13.5)[a]!.intensity! - 0.75) < 1e-9)
        #expect(player.output(at: 14) == p.states(of: cues[1]))
    }

    @Test func goDuringAFadeContinuesFromWhatIsOnStage() {
        let (p, cues) = program(fade: 4)
        var player = CuePlayer()
        player.go(p, at: 0, designed: [:]); player.update(p, at: 5)
        player.go(p, at: 5)                                         // cue 2: intensity 1 → 0.5 over 4 s
        let atGo = player.output(at: 7)                             // halfway: 0.75
        player.go(p, at: 7)                                         // cue 3: → 0, from 0.75
        #expect(player.output(at: 7) == atGo)                       // no jump
        #expect(abs(player.output(at: 9)[a]!.intensity! - 0.375) < 1e-9)
        #expect(player.currentCueID == cues[2].id)
        let pastEnd = player.go(p, at: 20); #expect(!pastEnd)                   // end of list
    }

    @Test func backAndJumpAndRelease() {
        let (p, cues) = program(fade: 2)
        var player = CuePlayer()
        player.back(p, at: 0)                                       // nothing playing: no-op
        #expect(player.currentCueID == nil)
        player.play(cues[1].id, in: p, at: 0)
        player.update(p, at: 3)
        #expect(player.output(at: 3) == p.states(of: cues[1]))
        player.back(p, at: 3)                                       // to cue 1 in cue 2's fade time
        #expect(player.currentCueID == cues[0].id)
        player.update(p, at: 5)
        #expect(player.output(at: 5) == p.states(of: cues[0]))
        player.back(p, at: 5)                                       // out of the list
        #expect(player.currentCueID == nil)
        player.update(p, at: 8)
        #expect(player.output(at: 8).isEmpty)
        #expect(player.nextCue(in: p)?.id == cues[0].id)

        player.play(cues[2].id, in: p, at: 10); player.update(p, at: 20)
        player.release(at: 20)
        #expect(player.output(at: 20).isEmpty && player.currentCueID == nil)
        let playedUnknown = player.play(CueID(), in: p, at: 21); #expect(!playedUnknown)
    }

    @Test func followsFireAtTheirScheduledTimes() {
        // Cue 1 and 2 follow after 5 s; cue 3 has no follow.
        let (p, cues) = program(fade: 1, follow: 5)
        var player = CuePlayer()
        player.go(p, at: 100)
        #expect(player.followTime == 105)
        // A late frame at 112 fires both follows at 105 and 110 exactly.
        player.update(p, at: 112)
        #expect(player.currentCueID == cues[2].id)
        #expect(player.followTime == nil)
        #expect(player.output(at: 112) == p.states(of: cues[2]))
        // Stepping frame by frame gives the same timeline.
        var stepped = CuePlayer()
        stepped.go(p, at: 100)
        var t = 100.0
        while t < 112 { t += 1.0 / 60; stepped.update(p, at: t) }
        #expect(stepped.currentCueID == cues[2].id)
        // The fade into cue 2 started at 105: halfway at 105.5.
        var probe = CuePlayer()
        probe.go(p, at: 100); probe.update(p, at: 105.5)
        #expect(probe.currentCueID == cues[1].id)
        #expect(abs(probe.output(at: 105.5)[a]!.intensity! - 0.75) < 1e-9)
        // BACK cancels a pending follow.
        probe.back(p, at: 106)
        #expect(probe.followTime == nil)
    }

    @Test func followShorterThanTheFadeOverlaps() {
        let (p, cues) = program(fade: 4, follow: 1)
        var player = CuePlayer()
        player.go(p, at: 0)
        player.update(p, at: 1.5)                                   // cue 2 fired at 1, mid-fade of cue 1
        #expect(player.currentCueID == cues[1].id)
        #expect(player.isRunning(at: 1.5))
    }

    @Test func refreshFollowsAnUpdatedLook() throws {
        let (p, cues) = program(fade: 0)
        var player = CuePlayer()
        player.go(p, at: 0)
        var edited = p
        edited.looks[cues[0].lookID]!.states[c] = FixtureLookState(intensity: 0.2)
        player.refresh(edited)
        #expect(player.output(at: 1)[c]?.intensity == 0.2)
        // Deleting the playing cue: GO still advances to what came after it.
        edited.cues.remove(at: 0)
        player.refresh(edited)
        #expect(player.nextCue(in: edited)?.id == cues[1].id)
    }

    // MARK: Merge

    @Test func liveBeatsProgrammerBeatsPlayback() {
        let playback: [NodeID: FixtureLookState] = [a: FixtureLookState(intensity: 0.5, color: red), b: FixtureLookState(intensity: 0.2)]
        let programmer: [NodeID: FixtureLookState] = [a: FixtureLookState(pan: 30), c: FixtureLookState(strobe: 4)]
        let live: [NodeID: FixtureLiveState] = [b: FixtureLiveState(intensity: 1, color: SIMD3(0, 1, 0))]
        let out = FixtureOutputMerge.merge(live: live, programmer: programmer, playback: playback)
        #expect(out[a] == FixtureLiveState(intensity: 0.5, color: SIMD3(1, 0, 0), pan: 30))
        #expect(out[b] == live[b])
        #expect(out[c]?.shutter == .strobe(hz: 4) && out[c]?.intensity == 1)
        #expect(out.count == 3)
    }

    // MARK: Commands and the file

    @Test func commandsUndoExactly() throws {
        var doc = try SampleDocuments.demoRig()
        let fixtures = doc.sceneNodeIDs().filter { doc.node($0)?.kind.fixture != nil }
        let f0 = fixtures[0], f1 = fixtures[1]
        let lookID = LookID()
        let store = LightingCommands.storeLook(name: "Look 1", states: [f0: FixtureLookState(intensity: 0.5), f1: FixtureLookState()],
                                               id: lookID, in: doc)
        let (afterStore, change) = try checkApplyUndoRedo(store, on: doc)
        #expect(change.tables == .lighting && change.changed.isEmpty)
        #expect(afterStore.lightingProgram.looks[lookID]?.states.count == 1)   // empty state dropped
        doc = afterStore

        let update = try LightingCommands.updateLook(lookID, merging: [f0: FixtureLookState(color: blue), f1: FixtureLookState(pan: 10)], in: doc)
        doc = try checkApplyUndoRedo(update, on: doc).after
        #expect(doc.lightingProgram.looks[lookID]?.states[f0] == FixtureLookState(intensity: 0.5, color: blue))
        #expect(doc.lightingProgram.looks[lookID]?.states[f1] == FixtureLookState(pan: 10))

        let cue = Cue(lookID: lookID, fadeTime: 2)
        doc = try checkApplyUndoRedo(try LightingCommands.addCue(cue, in: doc), on: doc).after
        doc = try checkApplyUndoRedo(try LightingCommands.editCue(cue.id, in: doc) { $0.fadeTime = 5; $0.followTime = 1 }, on: doc).after
        #expect(doc.lightingProgram.cues[0].fadeTime == 5)
        let rec = LightingCommands.recordCue(lookName: "Look 2", states: [f1: FixtureLookState(intensity: 0)], cue: Cue(lookID: LookID()), in: doc)
        doc = try checkApplyUndoRedo(rec, on: doc).after
        #expect(doc.lightingProgram.cues.count == 2)
        doc = try checkApplyUndoRedo(LightingCommands.moveCues(fromOffsets: [1], toOffset: 0, in: doc), on: doc).after
        #expect(doc.lightingProgram.cues[1].id == cue.id)
        doc = try checkApplyUndoRedo(try LightingCommands.renameLook(lookID, to: "Front wash", in: doc), on: doc).after
        // Deleting a look removes its cues; undo brings both back.
        let deleted = try checkApplyUndoRedo(try LightingCommands.deleteLook(lookID, in: doc), on: doc).after
        #expect(deleted.lightingProgram.cues.count == 1 && deleted.lightingProgram.looks.count == 1)
        #expect(throws: LightingError.self) { try LightingCommands.addCue(Cue(lookID: LookID()), in: doc) }
        // Removing everything stores nothing again.
        let empty = LightingCommands.setProgram(LightingProgram(), actionName: "Clear")
        let cleared = try checkApplyUndoRedo(empty, on: doc).after
        #expect(cleared.lighting == nil)
    }

    @Test @MainActor func storeCoalescesInADocumentStore() throws {
        let store = DocumentStore(document: try SampleDocuments.demoRig())
        let id = LookID()
        try store.apply(LightingCommands.storeLook(name: "A", states: [:], id: id, in: store.document))
        let cue = Cue(lookID: id)
        try store.apply(try LightingCommands.addCue(cue, in: store.document))
        for v in stride(from: 0.0, through: 3, by: 0.5) {
            try store.apply(try LightingCommands.editCue(cue.id, in: store.document) { $0.fadeTime = v }, coalescingKey: "fade")
        }
        store.endCoalescing()
        #expect(store.document.lightingProgram.cues[0].fadeTime == 3)
        try store.undo()
        #expect(store.document.lightingProgram.cues[0].fadeTime == Cue(lookID: id).fadeTime)
    }

    @Test func looksRoundTripThroughVStage() throws {
        var package = try demoRigPackage()
        var doc = package.document
        let f = doc.sceneNodeIDs().first { doc.node($0)?.kind.fixture != nil }!
        let look = Look(name: "Pitch look", states: [f: FixtureLookState(intensity: 0.8, color: red, pan: -20, tilt: 15, zoom: 12, strobe: 0)])
        doc.lightingProgram = LightingProgram(looks: IDTable([look]), cues: [Cue(lookID: look.id, name: "Opening", fadeTime: 2.5, delay: 1, followTime: 4)])
        package.document = doc
        let writer = VStageWriter(appVersion: "test")
        let contents = try writer.fileContents(of: package)
        let result = try VStageReader().read(contents)
        #expect(result.package == package)
        #expect(result.problems == [])
        #expect(try writer.fileContents(of: result.package) == contents)   // deterministic
        // A document without looks writes no `lighting` key at all.
        let plain = try writer.fileContents(of: VStagePackage(document: try SampleDocuments.demoRig()))
        let json = String(decoding: plain.files[VStageFormat.documentPath] ?? Data(), as: UTF8.self)
        #expect(!json.contains("\"lighting\""))
    }
}
