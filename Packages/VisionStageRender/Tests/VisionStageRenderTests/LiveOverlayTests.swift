import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

/// L2-01: live DMX states over the designed beams, without rebuilding anything.
@MainActor
@Suite("Live overlay")
struct LiveOverlayTests {
    let doc: StageDocument
    let renderer: DocumentRenderer
    let spot: NodeID

    init() throws {
        doc = try SampleDocuments.demoRig()
        renderer = DocumentRenderer()
        renderer.load(doc)
        spot = doc.fixtures()[0].node.id
    }

    func beam() -> BeamHint? { renderer.drawnBeams(of: spot).first }

    @Test func panAndTiltTurnTheBeamAndOverrideTheFocusPoint() throws {
        let designed = try #require(beam())
        let builds = renderer.statistics.contentBuilds
        let local = try #require(renderer.entity(for: spot)).transform.matrix

        renderer.setLiveStates([spot: FixtureLiveState(pan: 0, tilt: 0)], time: 0)
        let home = try #require(beam())
        // Home: straight down the hanging fixture's −Z (the demo rig hangs fixtures unrotated).
        #expect(home.direction.z < -0.999)
        #expect(simd_dot(home.direction, designed.direction) < 0.999)    // the focus point no longer aims it

        renderer.setLiveStates([spot: FixtureLiveState(pan: 90, tilt: 45)], time: 0)
        let turned = try #require(beam())
        #expect(abs(turned.direction.z + cos(Float.pi / 4)) < 1e-3)        // 45° from straight down
        #expect(abs(turned.direction.x + sin(Float.pi / 4)) < 1e-3)        // tilt about X (−Z → +Y), then pan 90° about Z (+Y → −X)
        #expect(simd_distance(turned.apex, home.apex) < 1e-4)              // the lens stays on the pan axis

        // Nothing was rebuilt and the node itself did not move.
        #expect(renderer.statistics.contentBuilds == builds)
        #expect(renderer.entity(for: spot)!.transform.matrix == local)
        #expect(renderer.statistics.lastLiveBeamNodes == 1)
    }

    @Test func invertPanAndTilt() throws {
        var d = doc
        try d.updateNode(spot) { node in
            guard case .fixture(var f) = node.kind else { return }
            f.invertPan = true
            node.kind = .fixture(f)
        }
        let r = DocumentRenderer()
        r.load(d)
        r.setLiveStates([spot: FixtureLiveState(pan: 90, tilt: 45)], time: 0)
        let b = try #require(r.drawnBeams(of: spot).first)
        #expect(abs(b.direction.x - sin(Float.pi / 4)) < 1e-3)               // mirrored
    }

    @Test func dimmerColourAndZoom() throws {
        let designed = try #require(beam())
        renderer.setLiveStates([spot: FixtureLiveState(intensity: 0.5, color: SIMD3(1, 0, 0), beamAngle: 10)], time: 0)
        let b = try #require(beam())
        #expect(abs(b.opacity - designed.opacity * 0.5) < 1e-5)
        #expect(b.color.red == 1 && b.color.green == 0 && b.color.blue == 0)
        #expect(abs(b.radius - b.length * tan(5 * Float.pi / 180)) < 1e-4)
        // No pan/tilt channel: still aimed at the focus point.
        #expect(simd_dot(b.direction, designed.direction) > 0.9999)
        // A red bucket exists alongside the designed ones.
        #expect(renderer.beamBucketCount >= 2)

        renderer.setLiveStates([spot: FixtureLiveState(intensity: 0)], time: 0)
        #expect(beam() == nil)
        #expect(renderer.beamCount == 19)
    }

    @Test func dimmerSteps() throws {
        // A fade crosses many opacity buckets (not 2–5 as with F-10's 20 steps).
        let designed = try #require(beam())
        var keys = Set<BeamLayer.BucketKey>()
        for i in 1...50 {
            renderer.setLiveStates([spot: FixtureLiveState(intensity: Double(i) / 50)], time: 0)
            keys.insert(BeamLayer.BucketKey(beam()!.color, opacity: beam()!.opacity))
        }
        #expect(keys.count >= Int(designed.opacity * 200 * 0.9))
    }

    @Test func strobeAndShutter() throws {
        renderer.setLiveStates([spot: FixtureLiveState(shutter: .closed)], time: 0)
        #expect(beam() == nil)
        renderer.setLiveStates([spot: FixtureLiveState(shutter: .strobe(hz: 10))], time: 0.01)
        #expect(beam() != nil)
        renderer.setLiveStates([spot: FixtureLiveState(shutter: .strobe(hz: 10))], time: 0.05)
        #expect(beam() == nil)
        #expect(renderer.statistics.lastLiveBeamNodes == 1)     // strobing fixtures redraw every frame
    }

    @Test func clearingRestoresTheDesign() throws {
        let designed = renderer.beamLayer.lastBeams
        renderer.setLiveStates([spot: FixtureLiveState(intensity: 0.2, color: SIMD3(0, 0, 1), pan: 30)], time: 0)
        renderer.setLiveStates([:], time: 0)
        #expect(renderer.beamLayer.lastBeams == designed)
        #expect(renderer.liveNodeCount == 0)
    }

    @Test func unchangedStatesCostNothing() throws {
        let states = [spot: FixtureLiveState(intensity: 0.7)]
        renderer.setLiveStates(states, time: 0)
        renderer.beamLayer.commit()
        renderer.setLiveStates(states, time: 1)
        #expect(renderer.statistics.lastLiveBeamNodes == 0)
    }

    @Test func liveStateSurvivesEdits() throws {
        // A document edit that rebuilds the fixture's beams keeps drawing the live state.
        renderer.setLiveStates([spot: FixtureLiveState(intensity: 0)], time: 0)
        var d = doc
        try d.updateNode(spot) { node in
            node.transform = StageTransform(translation: SIMD3(1, 0, 0)) * node.transform
        }
        renderer.apply(DocumentChange(changed: [spot]), to: d)
        #expect(beam() == nil)
    }

    @Test func applyLiveIsPure() {
        let hint = BeamHint(apex: [0, 0, -0.5], direction: [0, 0, -1], length: 6, radius: 0.35, color: .white, opacity: 0.2)
        #expect(DocumentRenderer.applyLive(FixtureLiveState(), to: hint, fixture: nil, time: 0) == hint)
        let tilted = DocumentRenderer.applyLive(FixtureLiveState(tilt: 90), to: hint, fixture: nil, time: 0)!
        #expect(abs(tilted.direction.y - 1) < 1e-5)                      // tilt +90° about X turns −Z to +Y
    }
}
