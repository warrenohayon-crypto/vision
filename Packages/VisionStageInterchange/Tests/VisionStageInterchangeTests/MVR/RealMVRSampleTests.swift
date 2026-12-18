import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// Opt-in checks against real exported files, which are not committed (manufacturer GDTFs and
/// customer data; PLAN H5). Point `VISIONSTAGE_MVR_SAMPLES` at a folder holding them:
///
///     VISIONSTAGE_MVR_SAMPLES=~/mvr-samples swift test --filter RealMVRSample
///
/// - `basic_gdtf.mvr` from github.com/mvrdevelopment/spec (`proposal/mvr-update-for-gdtf12`),
///   MVR 1.4, the only public real sample (R-01 §5).
enum RealSamples {
    static var folder: URL? {
        guard let path = ProcessInfo.processInfo.environment["VISIONSTAGE_MVR_SAMPLES"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func has(_ name: String) -> Bool {
        folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? false
    }
}

@Suite("Real MVR samples (opt-in)")
struct RealMVRSampleTests {
    @Test(.enabled(if: RealSamples.has("basic_gdtf.mvr")))
    func specRepoBasicSample() async throws {
        let url = try #require(RealSamples.folder).appendingPathComponent("basic_gdtf.mvr")
        let registry = FormatRegistry(importers: [MVRImporter()])
        let result = try await registry.importFile(at: url)
        let doc = result.fragment
        // R-01 §6: 12 objects, 8 SceneObjects and 4 fixtures (type "Robin MegaPointe", all unpatched).
        #expect(doc.sceneNodeIDs().count == 12)
        let fixtures = doc.sceneNodeIDs().compactMap { doc.node($0)?.kind.fixture }
        #expect(fixtures.count == 4)
        #expect(fixtures.allSatisfy { $0.patch == nil })
        #expect(doc.fixtureTypes.count == 1)
        let type = try #require(doc.fixtureTypes.values.first)
        #expect(type.name == "Robin MegaPointe")
        #expect(type.details?.modes.map(\.footprints.first?.footprint) == [39, 34])
        // R-01 §6: a fixture at (−0.525, −0.422, 4.349) m.
        let world = doc.worldTransforms()
        let positions = doc.sceneNodeIDs().filter { doc.node($0)?.kind.fixture != nil }.compactMap { world[$0]?.translation }
        #expect(positions.contains { simd_distance($0, SIMD3(-0.524846521, -0.422203502, 4.348757076)) < 1e-6 })
        #expect(fixtures.allSatisfy { $0.catalogProductID == "robe-megapointe" })
        // Its geometry is 3DS, which needs I-06: reported, not fatal.
        #expect(result.report.tally("mesh").lost > 0)
        #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
        print("basic_gdtf.mvr:", result.report.summary)
        for c in result.report.categories { print("  \(c): \(result.report.tally(c))") }
        for n in result.report.notes { print("  note:", n.text) }
        // Re-import is a no-op.
        var merged = StageDocument()
        _ = try ImportMergeCommand(result).apply(to: &merged)
        #expect(try ImportMergeCommand(try await registry.importFile(at: url)).plan(for: merged).isNoOp)
    }
}
