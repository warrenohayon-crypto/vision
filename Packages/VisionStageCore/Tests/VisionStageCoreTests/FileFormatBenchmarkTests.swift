import Foundation
import Testing
@testable import VisionStageCore

@Suite("File format scale")
struct FileFormatBenchmarkTests {
    /// 10,000 nodes: 100 groups, each with 98 patched fixtures and one mesh node (20 shared
    /// box meshes). Prints the timings for the report; the limits only catch gross regressions.
    @Test func saveAndLoadTenThousandNodes() throws {
        var (doc, layer) = makeEmptyDoc()
        let meshes = (0..<20).map { SampleDocuments.boxMesh(name: "Box \($0)", size: SIMD3(1, 1, Float($0 + 1))) }
        for m in meshes { doc.meshes.upsert(m) }
        for g in 0..<100 {
            let gid = try doc.add(group("Group \(g)", layer: layer, at: SIMD3(Double(g), 0, 6)))
            try doc.add(StageNode(name: "Mesh \(g)", kind: .geometry(.mesh(MeshReference(meshID: meshes[g % 20].id))), layerID: layer), under: gid)
            for i in 0..<98 {
                try doc.add(StageNode(name: "Fixture \(g)-\(i)", kind: .fixture(FixtureData(patch: DMXPatch(universe: g + 1, address: i * 5 + 1),
                                                                                          fixtureID: "\(g * 100 + i)")),
                                      transform: StageTransform(translation: SIMD3(0, Double(i) * 0.5, 0)), layerID: layer), under: gid)
            }
        }
        #expect(doc.nodeCount == 10_000)
        let package = VStagePackage(document: doc)

        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("Big.vstage")
        let writer = VStageWriter(appVersion: "bench")
        let clock = ContinuousClock()

        var contents = VStageFileContents()
        let encode = try clock.measure { contents = try writer.fileContents(of: package) }
        let write = try clock.measure { try VStageWriter.write(contents, to: url) }
        let save = try clock.measure { try writer.write(package, to: url) }

        var loaded = VStageFileContents()
        let readFiles = try clock.measure { loaded = try VStageReader.loadFiles(at: url) }
        var result: VStageReadResult?
        let decode = try clock.measure { result = try VStageReader().read(loaded) }
        let validate = clock.measure { _ = doc.validate() }
        let load = try clock.measure { result = try VStageReader().read(contentsOf: url) }

        #expect(result?.package == package)
        #expect(result?.problems == [])

        let jsonBytes = contents.files[VStageFormat.documentPath]?.count ?? 0
        print("""
        .vstage 10k nodes (\(Self.buildConfiguration) build): \
        save \(save) [encode \(encode) + write \(write)], \
        load \(load) [read files \(readFiles) + decode/validate \(decode), of which validate \(validate)]; \
        document.json \(jsonBytes / 1024) KiB, package \(contents.totalByteCount / 1024) KiB in \(contents.files.count) files
        """)
        #expect(save < .seconds(10))
        #expect(load < .seconds(10))
    }

    static var buildConfiguration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }
}
