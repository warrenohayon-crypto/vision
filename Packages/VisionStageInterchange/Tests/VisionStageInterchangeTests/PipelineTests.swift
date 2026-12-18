import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("Import and export pipeline with a fake format")
struct PipelineTests {
    let registry = FormatRegistry(importers: [FakeImporter()], exporters: [FakeExporter()])
    let boxA = "A0000000-0000-0000-0000-00000000000A"
    let boxB = "B0000000-0000-0000-0000-00000000000B"

    private func file(unit: String? = "mm", upAxis: String? = "y", ax: Double = 1000, extra: [FakeFile.Box] = []) -> FakeFile {
        FakeFile(unit: unit, upAxis: upAxis, boxes: [
            .init(id: boxA, name: "Deck", layer: "Stage", position: [ax, 0, 0], size: [2000, 500, 1000]),
            .init(id: boxB, name: "Riser", layer: "Stage", parent: boxA, position: [0, 500, 0], size: [1000, 200, 1000]),
        ] + extra)
    }

    @Test func importDetectsNormalizesAndReports() async throws {
        let url = try TestFiles.write(try file().data(), named: "stage.vsfake")
        let log = ProgressLog()
        let result = try await registry.importFile(at: url, progress: log.reporter)

        // Normalized: mm → m, Y-up → Z-up. The riser sits 0.5 m above the deck origin (+Z).
        let doc = result.fragment
        let a = NodeID(UUID(uuidString: boxA)!), b = NodeID(UUID(uuidString: boxB)!)
        #expect(doc.node(a)?.transform.translation == SIMD3(1, 0, 0))
        expectClose(try #require(doc.worldTransform(of: b)).translation, SIMD3(1, 0, 0.5))
        // Report: counts, decisions, bounds.
        #expect(result.report.tally("box") == .init(converted: 2))
        #expect(result.report.tally("layer").converted == 1)
        #expect(result.report.sourceSpace?.space == SourceSpace(unit: .millimetre, upAxis: .y))
        #expect(result.report.sourceSpace?.unitOrigin == .file)
        let bounds = try #require(result.report.bounds)
        expectClose(bounds.size, SIMD3(2, 1, 0.7), tolerance: 1e-6)
        #expect(result.report.warnings.isEmpty)
        // Progress: starts at 0, never goes back, ends at 1.
        let fractions = log.updates.map(\.fractionCompleted)
        #expect(fractions.first == 0)
        #expect(fractions.last == 1)
        #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func overridesWinOverTheFile() async throws {
        let url = try TestFiles.write(try file().data(), named: "stage.vsfake")
        let options = ImportOptions(unitOverride: .centimetre, upAxisOverride: .z)
        let result = try await registry.importFile(at: url, options: options)
        let b = NodeID(UUID(uuidString: boxB)!)
        expectClose(try #require(result.fragment.worldTransform(of: b)).translation, SIMD3(10, 5, 0))
        #expect(result.report.sourceSpace?.unitOrigin == .override)
    }

    @Test func unitlessFilesWarnAndImplausibleSizesWarn() async throws {
        // No unit: assumed metres, so 1000-unit boxes become a 2 km stage: both warnings appear.
        let wide = FakeFile.Box(id: UUID().uuidString, name: "Wide", layer: "Stage", position: [0, 0, 0], size: [5000, 1, 1])
        let url = try TestFiles.write(try file(unit: nil, upAxis: nil, extra: [wide]).data(), named: "stage.vsfake")
        let result = try await registry.importFile(at: url)
        #expect(result.report.sourceSpace?.unitOrigin == .assumed)
        #expect(result.report.warnings.contains { $0.text.contains("Units: m (assumed") })
        #expect(result.report.warnings.contains { $0.text.contains("very large") })
        #expect(!result.report.isClean)
    }

    @Test func farAwayMeshesAreRecentredAfterImport() async throws {
        // A venue drawn 5 km from the origin, with geometry baked into the mesh (as some
        // exporters do): the finisher recentres it.
        let url = try TestFiles.write(try file(unit: "m", upAxis: "z", ax: 0).data(), named: "venue.vsfake")
        struct FarImporter: Importer {
            var formats: [InterchangeFormat] { [.fake] }
            func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                            progress: ProgressReporter) async throws -> ImportResult {
                var result = try await FakeImporter().importFile(at: url, format: format, options: options, progress: progress)
                for var mesh in result.fragment.meshes.sortedByID {
                    mesh.positions = mesh.positions.map { $0 + SIMD3<Float>(5000, 0, 0) }
                    result.fragment.meshes.upsert(mesh)
                }
                return result
            }
        }
        let far = FormatRegistry(importers: [FarImporter()])
        let result = try await far.importFile(at: url)
        for mesh in result.fragment.meshes {
            let b = try #require(mesh.bounds)
            #expect(abs((b.min.x + b.max.x) / 2) < 1)
        }
        #expect(result.report.notes.contains { $0.text.contains("Recentred 2 mesh") })
        #expect(try #require(result.report.bounds).min.x >= 4999)

        let untouched = try await far.importFile(at: url, options: ImportOptions(meshRecentringThreshold: nil))
        #expect(untouched.fragment.meshes.allSatisfy { ($0.bounds?.min.x ?? 0) >= 4999 })
    }

    @Test func partialContentGoesInTheReportNotAnError() async throws {
        let bad = FakeFile.Box(id: "C0000000-0000-0000-0000-00000000000C", name: "Spline", layer: "Stage",
                               position: [0, 0, 0], size: [1, 1, 1], unsupported: true)
        let url = try TestFiles.write(try file(extra: [bad]).data(), named: "stage.vsfake")
        let result = try await registry.importFile(at: url)
        #expect(result.report.tally("box") == .init(converted: 2, lost: 1))
        #expect(result.report.messages(for: .lost).first?.sourceReference == bad.id)
        #expect(result.report.summary == "3 converted, 0 approximated, 1 lost")
    }

    @Test func malformedAndUnknownFilesThrow() async throws {
        let broken = try TestFiles.write(Data("VSFAKE\nnot json".utf8), named: "broken.vsfake")
        await #expect(throws: (any Error).self) { try await registry.importFile(at: broken) }
        let wrong = try TestFiles.write(Data("hello".utf8), named: "notes.vsfake")
        await #expect(throws: InterchangeError.self) { try await registry.importFile(at: wrong, format: .fake) }
        let mvr = try TestFiles.write(Data([0x50, 0x4B, 0x03, 0x04]), named: "rig.mvr")
        await #expect(throws: InterchangeError.noImporter(formatID: "mvr")) { try await registry.importFile(at: mvr) }
        await #expect(throws: InterchangeError.noImporter(formatID: "mvr")) { try await registry.importFile(at: mvr, format: .mvr) }
    }

    @Test func cancellationStopsTheImport() async throws {
        let boxes = (0..<200).map { i in
            FakeFile.Box(id: UUID().uuidString, name: "Box \(i)", layer: "Stage", position: [Double(i), 0, 0], size: [1, 1, 1])
        }
        let url = try TestFiles.write(try FakeFile(unit: "m", upAxis: "z", boxes: boxes).data(), named: "big.vsfake")
        let options = ImportOptions(formatSettings: ["fake.slow": "true"])
        let registry = self.registry
        let task = Task { try await registry.importFile(at: url, options: options) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func progressSubranges() throws {
        let log = ProgressLog()
        let outer = log.reporter
        let inner = outer.subrange(0.5...1).subrange(0...0.5)
        try inner.report(0.5, phase: "x")
        try inner.report(2, phase: "clamped")
        try ProgressReporter.none.report(0.3, phase: "ignored")
        #expect(log.updates.map(\.fractionCompleted) == [0.625, 0.75])
        #expect(log.updates.map(\.phase) == ["x", "clamped"])
    }

    @Test func importThenMergeThenReimport() async throws {
        var doc = try SampleDocuments.demoRig()
        let original = doc
        let url = try TestFiles.write(try file().data(), named: "stage.vsfake")
        let first = try await registry.importFile(at: url)
        _ = try ImportMergeCommand(first).apply(to: &doc)
        #expect(doc.nodeCount == original.nodeCount + 2)
        #expect(doc.layer(named: "Stage") != nil)

        // The file changes: the deck moves 1 m. Same file name → same derived IDs → update.
        try file(ax: 2000).data().write(to: url)
        let second = try await registry.importFile(at: url)
        let command = ImportMergeCommand(second)
        let plan = try command.plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty)
        #expect(plan.summary.updatedNodes == [NodeID(UUID(uuidString: boxA)!)])
        #expect(plan.summary.addedLayers.isEmpty)
        _ = try command.apply(to: &doc)
        #expect(doc.nodeCount == original.nodeCount + 2)
        #expect(doc.node(NodeID(UUID(uuidString: boxA)!))?.transform.translation == SIMD3(2, 0, 0))
        #expect(doc.validate().isEmpty)
    }

    // MARK: Export

    @Test func exportWritesInTheTargetSpace() async throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L", elevation: 1)
        doc.layers = [layer]
        let a = try doc.add(StageNode(name: "A", kind: .group, transform: StageTransform(translation: SIMD3(1, 2, 3)), layerID: layer.id))
        try doc.add(StageNode(name: "Note", kind: .annotation(Annotation(text: "x")), layerID: layer.id), under: a)
        try doc.add(StageNode(name: "Hidden", kind: .group, layerID: layer.id, isVisible: false))
        let url = try TestFiles.makeDirectory().appendingPathComponent("out.vsfake")

        let report = try await registry.exportFile(doc, to: url, options: ExportOptions(targetSpace: SourceSpace(unit: .millimetre, upAxis: .y)))
        let text = try String(contentsOf: url, encoding: .utf8)
        // Model (1, 2, 4) m Z-up → (1000, 4000, -2000) mm Y-up.
        #expect(text == "VSFAKE-EXPORT\nA 1000.0 4000.0 -2000.0")
        #expect(report.tally("node").converted == 1)
        #expect(report.tally("annotation").lost == 1)

        let all = try await registry.exportFile(doc, scope: .nodes([a]), to: url, format: .fake, options: ExportOptions(includeHidden: true))
        #expect(all.tally("node").converted == 1)
        await #expect(throws: InterchangeError.unrecognizedFormat(fileName: "out.dxf")) {
            try await registry.exportFile(doc, to: url.deletingLastPathComponent().appendingPathComponent("out.dxf"))
        }
        await #expect(throws: InterchangeError.noExporter(formatID: "dxf")) {
            try await registry.exportFile(doc, to: url, format: .dxf)
        }
    }

    @Test func exportScopeResolvesSubtreesInDocumentOrder() throws {
        let doc = try SampleFragment.make()
        let ids = ExportScope.nodes([SampleFragment.trussB, SampleFragment.trussGroup, NodeID()]).sceneNodeIDs(in: doc)
        #expect(ids == [SampleFragment.trussGroup, SampleFragment.trussA, SampleFragment.fixture, SampleFragment.trussB])
        #expect(ExportScope.document.sceneNodeIDs(in: doc) == doc.sceneNodeIDs())
    }
}
