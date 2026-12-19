import Foundation
import RealityKit
import Testing
import VisionStageCore
@testable import VisionStageRender

/// L3-01: cue playback goes through the live-state path and redraws only the fixtures that change.
@MainActor
@Suite("Cue playback rendering")
struct CuePlaybackRenderTests {
    @Test func playbackRedrawsOnlyChangedFixturesAndRebuildsNothing() throws {
        let doc = try SampleDocuments.demoRig()
        let renderer = DocumentRenderer()
        renderer.load(doc)
        let fixtures = doc.fixtures().map(\.node.id)
        #expect(fixtures.count >= 10)
        let designed = renderer.designedLookStates()
        #expect(designed.count == fixtures.count)

        // Look 1 sets every fixture; look 2 changes only the first three.
        var states1: [NodeID: FixtureLookState] = [:]
        for id in fixtures { states1[id] = FixtureLookState(intensity: 0.8, color: LookColor(red: 1, green: 0.5, blue: 0)) }
        var states2 = states1
        for id in fixtures.prefix(3) { states2[id] = FixtureLookState(intensity: 0.3, color: LookColor(red: 0, green: 0, blue: 1), pan: 40) }
        let l1 = Look(name: "1", states: states1), l2 = Look(name: "2", states: states2)
        let program = LightingProgram(looks: IDTable([l1, l2]), cues: [Cue(lookID: l1.id, fadeTime: 0), Cue(lookID: l2.id, fadeTime: 2)])

        let builds = renderer.statistics.contentBuilds
        let fullBuilds = renderer.statistics.fullBuilds
        var player = CuePlayer()
        func frame(_ t: Double) {
            player.update(program, at: t, designed: designed)
            let out = FixtureOutputMerge.merge(live: [:], programmer: [:], playback: player.output(at: t, designed: designed))
            renderer.setLiveStates(out, time: t)
        }
        player.go(program, at: 0, designed: designed)
        frame(0)
        #expect(renderer.statistics.lastLiveBeamNodes == fixtures.count)
        frame(0.5)
        #expect(renderer.statistics.lastLiveBeamNodes == 0)                 // settled: nothing redrawn

        player.go(program, at: 1, designed: designed)
        for t in stride(from: 1.0, through: 3.0, by: 1.0 / 60) {
            frame(t)
            #expect(renderer.statistics.lastLiveBeamNodes <= 3)
        }
        frame(3.1)
        #expect(renderer.statistics.lastLiveBeamNodes == 0)
        // Mid-fade the first fixture's beam was between the two colours; at the end it is blue.
        let beam = try #require(renderer.drawnBeams(of: fixtures[0]).first)
        #expect(beam.color.blue > 0.99 && beam.color.red < 0.01)
        let other = try #require(renderer.drawnBeams(of: fixtures[5]).first)
        #expect(abs(other.color.green - 0.5) < 1e-3)
        #expect(renderer.statistics.contentBuilds == builds)
        #expect(renderer.statistics.fullBuilds == fullBuilds)

        // Release: back to the designed beams.
        player.release(at: 4)
        frame(4)
        #expect(renderer.liveNodeCount == 0)
        #expect(renderer.statistics.lastLiveBeamNodes == fixtures.count)
    }

    @Test func designedStateMatchesTheDrawnBeam() throws {
        let doc = try SampleDocuments.demoRig()
        let renderer = DocumentRenderer()
        renderer.load(doc)
        let id = doc.fixtures()[0].node.id
        let s = try #require(renderer.designedLookState(of: id))
        let beam = try #require(renderer.drawnBeams(of: id).first)
        #expect(abs(s.color!.red - Double(beam.color.red)) < 1e-6)
        #expect(s.zoom! > 1 && s.zoom! < 120)
        #expect(s.intensity == nil && s.pan == nil)
        // Fading to the designed state ends exactly on the designed beam's colour.
        renderer.setLiveStates([id: FixtureLookState(color: s.color, zoom: s.zoom).liveState], time: 0)
        let redrawn = try #require(renderer.drawnBeams(of: id).first)
        #expect(abs(redrawn.radius - beam.radius) < 1e-4)
    }
}
