import Foundation
import Testing
@testable import VisionStageRenderJob

@Suite struct ProgressParserTests {
    /// Blender 5.2.2's real output for a 64-sample festival-demo render (driver script lines and
    /// Blender's own log), captured by `BlenderEndToEndTests` with `VISIONSTAGE_RENDER_OUT`.
    func fixtureLines() throws -> [String] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/blender-5.2.2-festival-64spp", withExtension: "log"))
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
    }

    @Test func realLogGoesThroughThePhasesInOrder() throws {
        var parser = RenderProgressParser()
        var phases: [RenderProgress.Phase] = []
        var fractions: [Double] = []
        var done: (path: String, seconds: Double?)?
        for line in try fixtureLines() {
            switch parser.parse(line: line) {
            case .progress(let p)?:
                if phases.last != p.phase { phases.append(p.phase) }
                fractions.append(p.fraction)
            case .done(let path, let seconds)?: done = (path, seconds)
            case .failed(let m)?: Issue.record("unexpected failure \(m)")
            case nil: break
            }
        }
        #expect(phases == [.loadingScene, .preparingRenderer, .rendering, .saving])
        #expect(fractions == fractions.sorted())  // never goes backwards
        #expect(done?.path == "/tmp/job/render.png")
        #expect((done?.seconds ?? 0) > 0)
        #expect(parser.last.phase == .finished && parser.last.fraction == 1)
        #expect(parser.last.sample == 64 && parser.last.totalSamples == 64)
    }

    @Test func samplesMapIntoTheMiddleOfTheBar() {
        var parser = RenderProgressParser()
        guard case .progress(let half)? = parser.parse(line: #"VSRENDER {"event":"stats","text":"Remaining: 00:05.20 | Mem: 7390M | Sample 32/64"}"#) else {
            Issue.record("no progress"); return
        }
        #expect(half.phase == .rendering && half.sample == 32 && half.totalSamples == 64)
        #expect(abs(half.fraction - (0.1 + 0.5 * 0.85)) < 1e-9)
        #expect(half.message == "Sample 32/64")
    }

    @Test func coldKernelCompileIsPreparing() {
        var parser = RenderProgressParser()
        guard case .progress(let p)? = parser.parse(line: #"VSRENDER {"event":"stats","text":"Mem: 1M | Loading render kernels (may take a few minutes the first time)"}"#) else {
            Issue.record("no progress"); return
        }
        #expect(p.phase == .preparingRenderer)
        #expect(p.message.hasPrefix("Loading render kernels"))
    }

    @Test func errorsAndForeignLines() {
        var parser = RenderProgressParser()
        #expect(parser.parse(line: "02:49:39 | INFO: Data are loaded") == nil)
        #expect(parser.parse(line: "VSRENDER not json") == nil)
        #expect(parser.parse(line: #"VSRENDER {"event":"error","message":"RuntimeError: boom"}"#) == .failed("RuntimeError: boom"))
    }
}
