import Foundation
import simd
import Testing
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport
@testable import AppLogic

@Suite("Registry and detection")
struct RegistryTests {
    @Test func registryOffersMVRGDTFAndTheCompiledMeshFormats() {
        let ids = Set(AppInterchange.registry.importableFormats.map(\.id))
        for id in ["mvr", "gdtf", "usd", "usdz", "obj", "stl", "ply"] { #expect(ids.contains(id), "missing \(id)") }
        #expect(ids.contains("glb") == MeshImportLoaders.hasGLTF)
        #expect(ids.contains("gltf") == MeshImportLoaders.hasGLTF)
        for id in ["fbx", "3ds", "dae"] { #expect(ids.contains(id) == MeshImportLoaders.hasAssimp, "\(id)") }
        // DXF import (I-04) is registered; formats without an importer are not offered (DWG, IFC).
        #expect(ids.contains("dxf"))
        #expect(!ids.contains("dwg") && !ids.contains("ifc"))
        // MVR (I-03) and DXF (I-05) export are registered; I-07 adds more.
        #expect(Set(AppInterchange.registry.exportableFormats.map(\.id)).isSuperset(of: ["mvr", "dxf"]))
    }

    @Test func pickerTypesCoverEveryImportableExtension() {
        let formats = AppInterchange.registry.importableFormats
        let types = ImportPipeline.contentTypes(for: formats)
        #expect(types.contains(.usdz))
        for ext in formats.flatMap(\.fileExtensions) {
            #expect(types.contains { $0.tags[.filenameExtension]?.contains(ext) == true }, "no picker type for .\(ext)")
        }
    }

    @Test func the3DSDecoderForMVRExistsOnlyWithAssimp() {
        let decoders = AppInterchange.embeddedMeshDecoders(MeshImportLoaders.loaderSet)
        #expect((decoders["3ds"] != nil) == MeshImportLoaders.hasAssimp)
    }

    @Test func detectsByContentAndExtension() throws {
        let registry = AppInterchange.registry
        #expect(try ImportPipeline.detect(Paths.meshFixture("cubes.obj"), registry: registry).format.id == "obj")
        #expect(try ImportPipeline.detect(Paths.meshFixture("cubes_mm_zup.stl"), registry: registry).format.id == "stl")
        #expect(try ImportPipeline.detect(Paths.meshFixture("cubes_cm.usdz"), registry: registry).format.id == "usdz")
        let request = try ImportPipeline.detect(Paths.meshFixture("cubes.obj"), registry: registry)
        #expect(request.fileName == "cubes.obj")
    }

    @Test func unknownFilesFailWithAReadableMessage() throws {
        let url = try Paths.temporaryFile("notes.txt", contents: Data("hello".utf8))
        #expect(throws: InterchangeError.self) { try ImportPipeline.detect(url, registry: AppInterchange.registry) }
        do {
            _ = try ImportPipeline.detect(url, registry: AppInterchange.registry)
        } catch {
            #expect(ImportPipeline.message(for: error).contains("isn’t a file format"))
        }
    }
}

@Suite("Import settings")
struct ImportSettingsTests {
    @Test func defaultsDependOnTheFormat() {
        let mvr = ImportSettings.defaults(for: .mvr, fileName: "rig.mvr")
        #expect(mvr.layer == .fileLayers)
        #expect(mvr.importOptions().layerPlacement == .sourceLayers)
        let obj = ImportSettings.defaults(for: .obj, fileName: "Décor scène.obj")
        #expect(obj.layer == .newLayer)
        #expect(obj.importOptions().layerPlacement == .newLayer(name: "Décor scène"))
        #expect(obj.unit == nil && obj.upAxis == nil)
        #expect(obj.importOptions().unitOverride == nil)
        #expect(obj.importOptions().originAlignment == .keep)
    }

    @Test func choicesMapToImportOptions() {
        let layer = LayerID()
        var s = ImportSettings()
        s.unit = .millimetre
        s.upAxis = .y
        s.origin = .centreOnFloor
        s.layer = .existing(layer)
        let o = s.importOptions()
        #expect(o.unitOverride == .millimetre)
        #expect(o.upAxisOverride == .y)
        #expect(o.originAlignment == .centreOnFloor)
        #expect(o.layerPlacement == .existingLayer(layer))
        s.origin = .centre
        #expect(s.importOptions().originAlignment == .centreOnOrigin)
        s.layer = .newLayer
        s.newLayerName = "   "
        #expect(s.importOptions().layerPlacement == .newLayer(name: "Import"))
    }

    @Test func aDeletedTargetLayerFallsBackToANewLayer() {
        var s = ImportSettings()
        s.layer = .existing(LayerID())
        #expect(s.validated(against: StageDocument()).layer == .newLayer)
        var doc = StageDocument()
        let layer = DesignLayer(name: "A")
        doc.layers = [layer]
        s.layer = .existing(layer.id)
        #expect(s.validated(against: doc).layer == .existing(layer.id))
    }
}

@Suite("Import flow")
@MainActor
struct ImportFlowTests {
    /// OBJ (Model I/O, always compiled in) through the whole flow: pick, options, import off the
    /// main actor, review, merge as one undo step, undo, redo.
    @Test func objImportMergesAsOneUndoStep() async throws {
        let (editor, undoManager) = makeEditor()
        let before = editor.store.document
        let controller = ImportExportController(editor: editor)
        controller.open(Paths.meshFixture("cubes.obj"))
        guard case let .options(request, settings) = controller.importStage else {
            Issue.record("expected options, got \(controller.importStage)"); return
        }
        #expect(request.format.id == "obj")
        #expect(settings.layer == .newLayer && settings.newLayerName == "cubes")

        controller.runImport(settings)
        #expect(controller.isBusy)
        await controller.waitForTask()
        guard case let .review(prepared, summary) = controller.importStage else {
            Issue.record("expected review, got \(controller.importStage)"); return
        }
        #expect(!prepared.isNoOp)
        #expect(controller.progress == 1)
        // The size readout: two 1 m cubes side by side, Y-up OBJ turned Z-up.
        let size = try #require(prepared.report.bounds?.size)
        #expect(simd_distance(size, SIMD3(3, 1, 1)) < 1e-3)
        // These tests run without the app's compiled string catalog, so the text is the English
        // source (plural keys uninflected); the catalog's variations are checked in the built app.
        let m = ImportReportSummary.metres
        #expect(summary.size == "Size: \(m(3)) × \(m(1)) × \(m(1)) m (W × D × H)")
        #expect(summary.decisions.contains { $0.hasPrefix("Units: Metres (assumed") })
        #expect(summary.placement.contains { $0.hasPrefix("1 ") && $0.contains("created") })
        #expect(summary.placement.contains { $0.hasSuffix("added") })
        // Nothing changed yet.
        #expect(editor.store.document == before)

        #expect(grouped(undoManager) { controller.applyImport() })
        guard case .done = controller.importStage else { Issue.record("expected done"); return }
        let after = editor.store.document
        #expect(after.layers.map(\.name) == ["Calque 1", "cubes"])
        let cubesLayer = try #require(after.layers.last)
        #expect(after.sceneNodeIDs().count == prepared.summary.addedNodes.count)
        #expect(after.sceneRootIDs.allSatisfy { after.node($0)?.layerID == cubesLayer.id })
        #expect(undoManager.canUndo && undoManager.undoActionName == "Import cubes.obj")
        #expect(editor.document == after)  // the panel's copy follows

        editor.undo()
        #expect(editor.store.document == before)
        #expect(editor.document == before)
        editor.redo()
        #expect(editor.store.document == after)

        controller.cancelImport()
        guard case .idle = controller.importStage else { Issue.record("expected idle"); return }
    }

    /// Re-importing the same unchanged file is a no-op: no undo step, nothing duplicated.
    @Test func unchangedReimportIsANoOp() async throws {
        let (editor, undoManager) = makeEditor()
        let controller = ImportExportController(editor: editor)
        for pass in 0..<2 {
            controller.open(Paths.meshFixture("cubes_mm_zup.stl"))
            guard case let .options(_, settings) = controller.importStage else { Issue.record("no options"); return }
            controller.runImport(settings)
            await controller.waitForTask()
            guard case let .review(prepared, summary) = controller.importStage else { Issue.record("no review"); return }
            #expect(prepared.isNoOp == (pass == 1))
            #expect(summary.isNoOp == (pass == 1))
            if pass == 0 {
                #expect(grouped(undoManager) { controller.applyImport() })
            } else {
                // Nothing to apply: the sheet just closes, without touching the undo history.
                #expect(controller.applyImport())
                guard case .idle = controller.importStage else { Issue.record("expected idle"); return }
            }
            controller.cancelImport()
        }
        // The second time the review said nothing changes, and applying it registered nothing.
        #expect(editor.store.document.layers.map(\.name) == ["Calque 1", "cubes_mm_zup"])
        undoManager.undo()
        #expect(editor.store.document.sceneNodeIDs().isEmpty)
        #expect(!undoManager.canUndo)
    }

    @Test func importIntoAnExistingLayerCentredOnTheFloor() async throws {
        let (editor, undoManager) = makeEditor()
        let layer = try #require(editor.document.layers.first)
        let controller = ImportExportController(editor: editor)
        controller.open(Paths.meshFixture("cubes.obj"))
        guard case var .options(_, settings) = controller.importStage else { Issue.record("no options"); return }
        settings.layer = .existing(layer.id)
        settings.origin = .centreOnFloor
        settings.unit = .centimetre  // the user says the file is in cm: 100× smaller
        controller.runImport(settings)
        await controller.waitForTask()
        guard case let .review(prepared, summary) = controller.importStage else { Issue.record("no review"); return }
        #expect(summary.decisions.contains("Units: Centimetres (chosen in the import options)"))
        let size = try #require(prepared.report.bounds?.size)
        #expect(simd_distance(size, SIMD3(0.03, 0.01, 0.01)) < 1e-5)
        _ = grouped(undoManager) { controller.applyImport() }
        let doc = editor.store.document
        #expect(doc.layers.count == 1)
        #expect(doc.sceneRootIDs.allSatisfy { doc.node($0)?.layerID == layer.id })
        #expect(prepared.summary.originOffset != .zero)
    }

    /// The official MVR sample through the app's registry (opt-in: the file is not committed).
    @Test(.enabled(if: Paths.mvrSample != nil))
    func officialMVRSample() async throws {
        let url = try #require(Paths.mvrSample)
        let (editor, undoManager) = makeEditor()
        let before = editor.store.document
        let controller = ImportExportController(editor: editor)
        controller.open(url)
        guard case let .options(request, settings) = controller.importStage else {
            Issue.record("expected options, got \(controller.importStage)"); return
        }
        #expect(request.format.id == "mvr")
        #expect(settings.layer == .fileLayers)
        controller.runImport(settings)
        await controller.waitForTask()
        guard case let .review(prepared, summary) = controller.importStage else {
            Issue.record("expected review, got \(controller.importStage)"); return
        }
        // R-01 §6: 12 objects, 4 of them fixtures.
        #expect(prepared.result.fragment.sceneNodeIDs().count == 12)
        // Its GDTF geometry is 3DS: loaded through Assimp when compiled in, otherwise reported lost.
        let lostMeshes = prepared.report.categories.filter { $0.hasSuffix("mesh") }.reduce(0) { $0 + prepared.report.tally($1).lost }
        if MeshImportLoaders.hasAssimp { #expect(lostMeshes == 0) } else { #expect(lostMeshes > 0) }
        print("basic_gdtf.mvr:", summary.totals, "| Assimp:", MeshImportLoaders.hasAssimp)
        for line in summary.placement + summary.decisions + summary.warnings { print("  ", line) }

        #expect(grouped(undoManager) { controller.applyImport() })
        let after = editor.store.document
        #expect(after.sceneNodeIDs().count == 12)
        #expect(after.sceneNodeIDs().filter { after.node($0)?.kind.fixture != nil }.count == 4)
        #expect(after.fixtureTypes.count == 1)
        #expect(after.validate().isEmpty)
        // I-08b: the GDTF file is kept with the document, byte for byte.
        #expect(!prepared.result.gdtfFiles.isEmpty)
        #expect(editor.gdtfFiles(for: after) == prepared.result.gdtfFiles)
        editor.undo()
        #expect(editor.store.document == before)
        editor.redo()
        #expect(editor.store.document == after)
    }

    @Test func importRunsOffTheMainThread() async throws {
        let log = ProbeLog()
        let registry = FormatRegistry(importers: [ProbeImporter(log: log)])
        let (editor, undoManager) = makeEditor()
        let controller = ImportExportController(editor: editor, registry: registry)
        controller.open(try Paths.temporaryFile("thing.probe", contents: Data("PROBE".utf8)))
        guard case let .options(request, settings) = controller.importStage else { Issue.record("no options"); return }
        #expect(request.format.id == "probe")
        controller.runImport(settings)
        await controller.waitForTask()
        #expect(log.ranOnMainThread == [false])
        guard case let .review(_, summary) = controller.importStage else { Issue.record("no review"); return }
        #expect(summary.totals == "1 converted, 0 approximated, 1 lost")
        #expect(summary.issues.map(\.text) == ["Light not supported"])
        #expect(summary.rows.map(\.label) == ["Groups", "Lights"])
        #expect(grouped(undoManager) { controller.applyImport() })
        #expect(editor.store.document.sceneNodeIDs().count == 1)
    }

    @Test func cancellingARunningImportChangesNothing() async throws {
        let log = ProbeLog()
        let registry = FormatRegistry(importers: [ProbeImporter(log: log, slow: true)])
        let (editor, _) = makeEditor()
        let before = editor.store.document
        let controller = ImportExportController(editor: editor, registry: registry)
        controller.open(try Paths.temporaryFile("slow.probe", contents: Data("PROBE".utf8)))
        guard case let .options(_, settings) = controller.importStage else { Issue.record("no options"); return }
        controller.runImport(settings)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(controller.isBusy)
        controller.cancelImport()
        await controller.waitForTask()
        guard case .idle = controller.importStage else { Issue.record("expected idle, got \(controller.importStage)"); return }
        #expect(!controller.isBusy)
        #expect(editor.store.document == before)
        #expect(!editor.canUndo)
    }

    @Test func damagedFileShowsAFailure() async throws {
        let (editor, _) = makeEditor()
        let before = editor.store.document
        let controller = ImportExportController(editor: editor)
        // Detected as STL by its extension (STL has no reliable signature) …
        controller.open(try Paths.temporaryFile("broken.stl", contents: Data([0, 1, 2, 3])))
        guard case let .options(_, settings) = controller.importStage else {
            Issue.record("expected options, got \(controller.importStage)"); return
        }
        // … so the importer fails, and the sheet says so.
        controller.runImport(settings)
        await controller.waitForTask()
        guard case .failed(let message) = controller.importStage else {
            Issue.record("expected failure, got \(controller.importStage)"); return
        }
        print("failure message:", message)
        #expect(!message.isEmpty)
        #expect(editor.store.document == before)
        controller.cancelImport()
        guard case .idle = controller.importStage else { Issue.record("expected idle"); return }
    }
}

@Suite("Export flow")
@MainActor
struct ExportFlowTests {
    @Test func exportFormatsComeFromTheRegistry() async throws {
        let log = ProbeLog()
        let (editor, _) = makeEditor(try SampleDocuments.festivalDemo())
        #expect(ImportExportController(editor: editor).exportableFormats.map(\.id).contains("mvr"))

        let registry = FormatRegistry(exporters: [ProbeExporter(log: log)])
        let controller = ImportExportController(editor: editor, registry: registry)
        #expect(controller.exportableFormats.map(\.id) == ["probe"])
        controller.beginExport()
        controller.runExport(.probe)
        await controller.waitForTask()
        guard case let .done(file, summary) = controller.exportStage else {
            Issue.record("expected done, got \(controller.exportStage)"); return
        }
        #expect(log.ranOnMainThread == [false])
        #expect(file.url.pathExtension == "probe")
        let text = try String(contentsOf: file.url, encoding: .utf8)
        #expect(text.hasPrefix("PROBE"))
        #expect(summary.converted == editor.document.sceneNodeIDs().count)
        controller.cancelExport()
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test func appRegistryOffersTheMeshExportFormats() {
        let ids = Set(AppInterchange.registry.exportableFormats.map(\.id))
        #expect(ids.isSuperset(of: ["mvr", "dxf", "glb", "usdz", "obj", "stl"]), "\(ids.sorted())")
    }

    @Test func objExportCarriesItsMaterialFile() async throws {
        let (editor, _) = makeEditor(try SampleDocuments.festivalDemo())
        let controller = ImportExportController(editor: editor)
        let obj = try #require(controller.exportableFormats.first { $0.id == "obj" })
        controller.beginExport()
        controller.runExport(obj)
        await controller.waitForTask()
        guard case let .done(file, _) = controller.exportStage else {
            Issue.record("expected done, got \(controller.exportStage)"); return
        }
        #expect(file.url.pathExtension == "obj")
        #expect(file.companions.map(\.pathExtension) == ["mtl"])
        let saved = try ExportedFileDocument(file: file)
        #expect(saved.files.map(\.name) == file.allURLs.map(\.lastPathComponent))
        controller.cancelExport()
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test func selectionOnlyExportsTheSelectedBranch() async throws {
        let log = ProbeLog()
        let (editor, _) = makeEditor(try SampleDocuments.festivalDemo())
        let root = try #require(editor.document.sceneRootIDs.first)
        editor.selectedID = root
        let controller = ImportExportController(editor: editor, registry: FormatRegistry(exporters: [ProbeExporter(log: log)]))
        controller.beginExport()
        controller.runExport(.probe, selectionOnly: true)
        await controller.waitForTask()
        guard case let .done(_, summary) = controller.exportStage else { Issue.record("expected done"); return }
        #expect(summary.converted == ExportScope.nodes([root]).sceneNodeIDs(in: editor.document).count)
        #expect(summary.converted < editor.document.sceneNodeIDs().count)
        controller.cancelExport()
    }

    @Test func fileNamesAreSafe() {
        #expect(ExportPipeline.fileName(title: "Festival: Main/Stage", format: .usdz) == "Festival- Main-Stage.usdz")
        #expect(ExportPipeline.fileName(title: "  ", format: .mvr) == "VisionStage.mvr")
        #expect(ExportPipeline.fileName(title: "..hidden", format: .mvr) == "hidden.mvr")
    }
}

@Suite("Mesh baking for MVR")
struct MeshBakingTests {
    @Test func nodeTransformsAreBakedIntoPositionsAndNormals() {
        let mesh = ImportedScene.Mesh(name: "tri", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                                      normals: Array(repeating: SIMD3(0, 0, 1), count: 3),
                                      parts: [.init(material: 0, indices: [0, 1, 2]), .init(material: 7, indices: [])])
        var parent = matrix_identity_double4x4
        parent.columns.3 = SIMD4(10, 0, 0, 1)
        var child = matrix_identity_double4x4
        child.columns.0 = SIMD4(2, 0, 0, 0)  // scale X by 2
        let scene = ImportedScene(roots: [.init(name: "p", transform: parent, children: [.init(name: "c", transform: child, meshes: [0])])],
                                  meshes: [mesh], materials: [.init(name: "red", baseColor: SIMD4(1, 0, 0, 1))],
                                  fallbackSpace: .threeDSInMVR,
                                  report: ImportReport(formatID: "3ds", sourceName: "t.3ds"))
        let asset = MeshAsset(bakingScene: scene)
        #expect(asset.primitives.count == 1)  // the empty part is skipped
        #expect(asset.primitives[0].positions == [SIMD3(10, 0, 0), SIMD3(12, 0, 0), SIMD3(10, 1, 0)])
        #expect(asset.primitives[0].normals.allSatisfy { simd_distance($0, SIMD3(0, 0, 1)) < 1e-12 })
        #expect(asset.primitives[0].material == 0)
        #expect(asset.materials.map(\.name) == ["red"])
        #expect(asset.materials[0].baseColor == StageColor(red: 1, green: 0, blue: 0))
    }

    @Test func multiPartMeshesKeepOnlyTheVerticesEachPartUses() {
        // A quad split into two triangles with different materials: 4 vertices, 3 per part.
        let mesh = ImportedScene.Mesh(name: "quad", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)],
                                      parts: [.init(material: 0, indices: [0, 1, 2]), .init(material: 1, indices: [0, 2, 3])])
        let scene = ImportedScene(roots: [.init(name: "n", meshes: [0])], meshes: [mesh],
                                  materials: [.init(name: "a"), .init(name: "b")],
                                  report: ImportReport(formatID: "3ds", sourceName: "q.3ds"))
        let asset = MeshAsset(bakingScene: scene)
        #expect(asset.primitives.map(\.positions.count) == [3, 3])
        #expect(asset.primitives[1].positions == [SIMD3(0, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)])
        #expect(asset.primitives[1].indices == [0, 1, 2])
        #expect(asset.primitives.map(\.material) == [0, 1])
    }
}
