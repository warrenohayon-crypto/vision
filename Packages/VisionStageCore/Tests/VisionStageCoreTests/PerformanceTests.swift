import Foundation
import Testing
@testable import VisionStageCore

@Suite("Scale")
struct PerformanceTests {
    /// 10,000 fixtures in 100 groups: catches anything quadratic in insert, traversal, transforms,
    /// visibility, validation and coding. Times are printed for the report (debug build).
    @Test func tenThousandNodes() throws {
        let clock = ContinuousClock()
        var (doc, layer) = makeEmptyDoc()
        let build = try clock.measure {
            for g in 0..<100 {
                let gid = try doc.add(group("Group \(g)", layer: layer, at: SIMD3(Double(g), 0, 6)))
                for i in 0..<99 {
                    try doc.add(StageNode(name: "Fixture \(g)-\(i)", kind: .fixture(FixtureData(patch: DMXPatch(universe: g + 1, address: i * 5 + 1))),
                                          transform: StageTransform(translation: SIMD3(0, Double(i) * 0.5, 0)), layerID: layer), under: gid)
                }
            }
        }
        #expect(doc.nodeCount == 10_000)

        var worlds: [NodeID: StageTransform] = [:]
        let transforms = clock.measure { worlds = doc.worldTransforms() }
        #expect(worlds.count == 10_000)
        var visible = 0
        let visibility = clock.measure { visible = doc.visibleSceneNodeIDs().count }
        #expect(visible == 10_000)
        var issues: [ValidationIssue] = []
        let validation = clock.measure { issues = doc.validate() }
        #expect(issues.isEmpty)
        var data = Data()
        let encode = try clock.measure { data = try JSONEncoder().encode(doc) }
        var decoded: StageDocument?
        let decode = try clock.measure { decoded = try JSONDecoder().decode(StageDocument.self, from: data) }
        #expect(decoded == doc)

        print("10k nodes: build \(build), worldTransforms \(transforms), visibility \(visibility), validate \(validation), encode \(encode) (\(data.count / 1024) KiB JSON), decode \(decode)")
        #expect(build < .seconds(10))
    }
}
