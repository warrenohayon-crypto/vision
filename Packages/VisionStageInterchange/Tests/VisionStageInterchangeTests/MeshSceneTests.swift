import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// I-06: the pure-Swift half of generic 3D import (no Model I/O, GLTFKit2 or Assimp here;
/// those are tested in VisionStageMeshImport).
@Suite("Mesh scene builder")
struct MeshSceneBuilderTests {
    /// A unit cube from 0 to 1 (source units).
    static let cube = ImportedScene.Mesh(
        name: "Cube",
        positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0),
                    SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)],
        parts: [.init(material: 0, indices: [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7]),
                .init(material: nil, indices: [0, 1, 5, 0, 5, 4]),
                .init(material: 0, indices: [3, 7, 6, 3, 6, 2])])

    /// Y-up, centimetres: a "Truss" group 100 cm up holding two cubes 200 cm apart (two nodes
    /// named "Box", sharing one mesh), plus a node that draws a mesh and has a child.
    static func scene(unit: LinearUnit? = .centimetre, up: UpAxis? = .y) -> ImportedScene {
        let box = ImportedScene.Node(name: "Box", meshes: [0])
        var right = box
        right.transform = translation(200, 0, 0)
        let lamp = ImportedScene.Node(name: "Lamp", transform: translation(0, 0, 50), meshes: [0],
                                      children: [ImportedScene.Node(name: "", meshes: [0])])
        let truss = ImportedScene.Node(name: "Truss", transform: translation(0, 100, 0), children: [box, right, lamp])
        return ImportedScene(roots: [truss], meshes: [cube],
                             materials: [ImportedScene.Material(name: "Red", baseColor: SIMD4(1, 0, 0, 1))],
                             fileUnit: unit, fileUpAxis: up, fallbackSpace: SourceSpace(unit: .metre, upAxis: .y),
                             report: ImportReport(formatID: "test", sourceName: "rig.test"))
    }

    static func translation(_ x: Double, _ y: Double, _ z: Double) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(x, y, z, 1)
        return m
    }

    func build(_ scene: ImportedScene = scene(), options: ImportOptions = ImportOptions()) throws -> MeshSceneBuilder.Output {
        try MeshSceneBuilder.build(scene, fileName: "rig.test", format: .obj, options: options)
    }

    func nodes(_ doc: StageDocument) -> [StageNode] { doc.allNodeIDsInOrder().compactMap(doc.node) }

    @Test func hierarchyBecomesGroupsAndGeometry() throws {
        let out = try build()
        let doc = out.fragment
        #expect(doc.sceneRootIDs == [out.rootID])
        #expect(nodes(doc).map(\.name) == ["rig", "Truss", "Box", "Box", "Lamp", "Lamp geometry", "Node"])
        #expect(nodes(doc).map(\.kind.tag) == [.group, .group, .geometry, .geometry, .group, .geometry, .geometry])
        // One shared mesh, one material; the default-material part gets its own slot.
        #expect(doc.meshes.count == 1)
        #expect(doc.materials.count == 1)
        let mesh = try #require(doc.meshes.sortedByID.first)
        #expect(mesh.parts.count == 2)
        #expect(mesh.parts.map(\.materialSlot) == [0, 1])
        #expect(mesh.triangleCount == 8)
        guard case .mesh(let ref) = try #require(nodes(doc)[2].kind.geometryItems.first?.source) else { Issue.record("no mesh"); return }
        #expect(ref.materials == [doc.materials.sortedByID[0].id, nil])
        #expect(doc.validate().allSatisfy { if case .missingLayer = $0 { true } else { false } })
    }

    @Test func unitsAndAxisAreConvertedOnce() throws {
        let doc = try build().fragment
        let world = doc.worldTransforms()
        let n = nodes(doc)
        // Truss: 100 cm up along Y → 1 m along model Z.
        expectClose(try #require(world[n[1].id]).translation, SIMD3(0, 0, 1))
        // Second box: 200 cm along X.
        expectClose(try #require(world[n[3].id]).translation, SIMD3(2, 0, 1))
        // Lamp: 50 cm along source Z → −0.5 m along model Y.
        expectClose(try #require(world[n[4].id]).translation, SIMD3(0, -0.5, 1))
        let bounds = try #require(DocumentBounds.sceneBounds(of: doc))
        // The cube is 1 cm: source (x, y, z) → model (x, −z, y).
        expectClose(bounds.min, SIMD3(0, -0.51, 1), tolerance: 1e-6)
        expectClose(bounds.max, SIMD3(2.01, 0, 1.01), tolerance: 1e-6)
    }

    @Test func reportRecordsTheSpace() throws {
        let report = try build(Self.scene(unit: nil, up: nil)).report
        #expect(report.sourceSpace?.unitOrigin == .assumed)
        #expect(report.sourceSpace?.space.unit == .metre)
        #expect(report.notes.contains { $0.severity == .warning && $0.text.contains("Units") })
        #expect(report.tally("mesh").converted == 1)
        #expect(report.tally("geometry node").converted == 4)
        let overridden = try build(options: ImportOptions(unitOverride: .millimetre, upAxisOverride: .z)).report
        #expect(overridden.sourceSpace?.space == SourceSpace(unit: .millimetre, upAxis: .z))
        #expect(overridden.sourceSpace?.unitOrigin == .override)
    }

    @Test func idsAreStableAndKeyedByFileAndPath() throws {
        let a = try build().fragment
        let b = try build().fragment
        #expect(a == b)
        // Duplicate names are told apart; empty names get a position key.
        let ids = Set(nodes(a).map(\.id))
        #expect(ids.count == nodes(a).count)
        let other = try MeshSceneBuilder.build(Self.scene(), fileName: "other.test", format: .obj, options: ImportOptions()).fragment
        #expect(Set(nodes(other).map(\.id)).isDisjoint(with: ids))
        // An explicit key overrides the file name.
        let keyed = try MeshSceneBuilder.build(Self.scene(), fileName: "renamed.test", format: .obj, options: ImportOptions(),
                                               idKey: ["mesh3d", "rig.test"]).fragment
        #expect(Set(nodes(keyed).map(\.id)) == ids)
    }

    @Test func reimportThroughTheMergeIsANoOp() throws {
        var doc = StageDocument()
        _ = try ImportMergeCommand(fragment: try build().fragment, sourceName: "rig.test").apply(to: &doc)
        #expect(doc.layers.map(\.name) == ["rig.test"])
        let plan = try ImportMergeCommand(fragment: try build().fragment, sourceName: "rig.test").plan(for: doc)
        #expect(plan.isNoOp)
    }

    @Test func badSceneIsMalformed() {
        var scene = Self.scene()
        scene.meshes[0].parts[0].indices.append(99)
        #expect(throws: InterchangeError.self) { try build(scene) }
        var bad = Self.scene()
        bad.roots[0].children[0].meshes = [5]
        #expect(!bad.dataIssues.isEmpty)
    }

    @Test func geometryItemsFlattenTheHierarchy() throws {
        var doc = StageDocument()
        let conversion = CoordinateConversion(from: SourceSpace(unit: .centimetre, upAxis: .y))
        let items = MeshSceneBuilder.geometryItems(of: Self.scene(), into: &doc, conversion: conversion, idKey: ["mvr", "f", "lamp.glb"])
        #expect(items.count == 4)
        #expect(doc.meshes.count == 1)
        expectClose(items[1].transform.translation, SIMD3(2, 0, 1))
        // Converted once: the stored mesh is in metres, Z up (cube 0…1 cm → 0…0.01 m, Y→Z).
        let mesh = try #require(doc.meshes.sortedByID.first)
        let bounds = try #require(mesh.bounds)
        #expect(simd_length(SIMD3<Double>(bounds.max) - SIMD3(0.01, 0, 0.01)) < 1e-6)
        // Again: same IDs, mesh not converted twice.
        _ = MeshSceneBuilder.geometryItems(of: Self.scene(), into: &doc, conversion: conversion, idKey: ["mvr", "f", "lamp.glb"])
        #expect(doc.meshes.sortedByID.first == mesh)
    }

    @Test func loaderSetChoosesByExtension() throws {
        struct Stub: MeshSceneLoader {
            var formats: [InterchangeFormat] { [.obj] }
            func loadScene(data: Data, fileName: String, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
                MeshSceneBuilderTests.scene()
            }
        }
        let set = MeshLoaderSet([Stub()])
        #expect(try set.loadScene(data: Data(), fileName: "a/b.OBJ").meshes.count == 1)
        #expect(throws: InterchangeError.unrecognizedFormat(fileName: "x.fbx")) { try set.loadScene(data: Data(), fileName: "x.fbx") }
    }

    @Test func importerRunsThroughTheRegistry() async throws {
        struct Stub: MeshSceneLoader {
            var formats: [InterchangeFormat] { [.obj] }
            func loadScene(data: Data, fileName: String, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
                MeshSceneBuilderTests.scene()
            }
        }
        let registry = FormatRegistry(importers: [MeshSceneImporter(loader: Stub())])
        let url = try TestFiles.write(Data("v 0 0 0\n".utf8), named: "rig.obj")
        let result = try await registry.importFile(at: url)
        #expect(result.report.bounds != nil)
        #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
    }
}

/// FIX-B: fuzzing found `nan`, `1e999` and `1e38` coordinates passing through the STL, OBJ, USDA
/// and 3DS loaders into the document.
@Suite("Mesh scene builder: unusable numbers")
struct MeshSceneUnusableNumberTests {
    @Test func nonFiniteVerticesAndTransformsAreDroppedAndReported() throws {
        let nan = Float.nan
        let mesh = ImportedScene.Mesh(
            name: "Bad", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(nan, 0, 0), SIMD3(1e38, 0, 0)],
            normals: [SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(.infinity, 0, 1), SIMD3(0, 0, 1), SIMD3(0, 0, 1)],
            parts: [ImportedScene.Mesh.Part(material: nil, indices: [0, 1, 2, 0, 1, 3, 4, 1, 2])])
        var broken = matrix_identity_double4x4
        broken[3][0] = .infinity
        let scene = ImportedScene(roots: [ImportedScene.Node(name: "N", transform: broken, meshes: [0])], meshes: [mesh],
                                  report: ImportReport(formatID: "obj", sourceName: "bad.obj"))
        let out = try MeshSceneBuilder.build(scene, fileName: "bad.obj", format: .obj, options: ImportOptions())
        let built = try #require(out.fragment.meshes.sortedByID.first)
        #expect(built.parts.flatMap(\.indices) == [0, 1, 2])
        #expect(built.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        #expect(built.normals.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        #expect(out.report.tallies["triangle"]?.lost == 2)
        #expect(out.report.tallies["transform"]?.lost == 1)
        for (_, t) in out.fragment.worldTransforms() {
            #expect((0..<4).allSatisfy { c in (0..<4).allSatisfy { t.matrix[c][$0].isFinite } })
        }
    }

    @Test func cleanScenesAreUntouched() throws {
        let scene = MeshSceneBuilderTests.scene()
        #expect(scene.withUsableNumbers().meshes == scene.meshes)
        #expect(scene.withUsableNumbers().roots == scene.roots)
    }
}

@Suite("Unit metadata")
struct UnitMetadataTests {
    @Test func usdaLayerMetadata() {
        let text = """
        #usda 1.0
        (
            defaultPrim = "Root"
            doc = "a ) inside a string, and metersPerUnit = 5 too"
            metersPerUnit = 0.01
            upAxis = "Z"
        )

        def Xform "Root" { double metersPerUnit = 7 }
        """
        let v = USDLayerMetadata.read(data: Data(text.utf8))
        #expect(v == USDLayerMetadata.Values(metersPerUnit: 0.01, upAxis: .z, readable: true))
        let bare = USDLayerMetadata.read(data: Data("#usda 1.0\n\ndef Xform \"A\" (\n  metersPerUnit = 3\n)\n{}\n".utf8))
        #expect(bare == USDLayerMetadata.Values(readable: true))
        #expect(USDLayerMetadata.read(data: Data("garbage".utf8)).readable == false)
    }

    // Tiny crate files written by OpenUSD 26.11 (`usd-core`): metres + Y up (1.0 is inlined as
    // a float), nothing authored, and inches (0.0254 is stored out of line as a double).
    static let crateMetreY = "UFhSLVVTREMACAAAAAAAAKYBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAABQAAAAoAAAAAAAAARAAAAAAAAABHAAAAAAAAAADwNTstKQBtZXRlcnNQZXJVbml0AHVwQXhpcwBZAHByaW1DaGlsZHJlbgBBAABzcGVjaWZpZXIAdHlwZU5hbWUAWGZvcm0AAAAAAAAAAAAFAAAAAAAAAAoAAAAAAAAAAIABAAAAUAACAyYAAAAAAAAAAKAAAIA/AAAJQAMAAQAwC0BYBwAhACkGAMAAACpACQAAAAAAC0AHAAAAAAAAAAwAAAAAAAAAAKABAAAAQREA/QT7AgAAAAAAAAACAAAAAAAAAAgAAAAAAAAAAGABAAAAAQAIAAAAAAAAAABgBgAAAAT/BwAAAAAAAAAAUP////8AAgAAAAAAAAAIAAAAAAAAAABgAQAAAAEACAAAAAAAAAAAYAQAAAABAAgAAAAAAAAAAGAHAAAABP8GAAAAAAAAAFRPS0VOUwAAAAAAAAAAAABkAAAAAAAAAF8AAAAAAAAAU1RSSU5HUwAAAAAAAAAAAMMAAAAAAAAACAAAAAAAAABGSUVMRFMAAAAAAAAAAAAAywAAAAAAAABIAAAAAAAAAEZJRUxEU0VUUwAAAAAAAAATAQAAAAAAABwAAAAAAAAAUEFUSFMAAAAAAAAAAAAAAC8BAAAAAAAAPwAAAAAAAABTUEVDUwAAAAAAAAAAAAAAbgEAAAAAAAA4AAAAAAAAAA=="
    static let crateNothing = "UFhSLVVTREMACAAAAAAAAH8BAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAgAAAAcAAAAAAAAALQAAAAAAAAAwAAAAAAAAAADwHjstKQBwcmltQ2hpbGRyZW4AQQAAc3BlY2lmaWVyAHR5cGVOYW1lAFhmb3JtAAAAAAAAAAAAAwAAAAAAAAAIAAAAAAAAAABgAQAAAAQDGAAAAAAAAAAAIFgAAQAQKQUA0AAAACpABgAAAAAAC0AFAAAAAAAAAAwAAAAAAAAAAKACAAAARQEA/wH9AgAAAAAAAAACAAAAAAAAAAgAAAAAAAAAAGABAAAAAQAIAAAAAAAAAABgAwAAAAT/BwAAAAAAAAAAUP////8AAgAAAAAAAAAIAAAAAAAAAABgAQAAAAEACAAAAAAAAAAAYAIAAAABAAgAAAAAAAAAAGAHAAAABP8GAAAAAAAAAFRPS0VOUwAAAAAAAAAAAABkAAAAAAAAAEgAAAAAAAAAU1RSSU5HUwAAAAAAAAAAAKwAAAAAAAAACAAAAAAAAABGSUVMRFMAAAAAAAAAAAAAtAAAAAAAAAA4AAAAAAAAAEZJRUxEU0VUUwAAAAAAAADsAAAAAAAAABwAAAAAAAAAUEFUSFMAAAAAAAAAAAAAAAgBAAAAAAAAPwAAAAAAAABTUEVDUwAAAAAAAAAAAAAARwEAAAAAAAA4AAAAAAAAAA=="
    static let crateInch = "UFhSLVVTREMACAAAAAAAAJsBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKYKRiV1Apo/AQAAAAAAAAADAAAACAAAAAAAAAA7AAAAAAAAAD4AAAAAAAAAAPAsOy0pAG1ldGVyc1BlclVuaXQAcHJpbUNoaWxkcmVuAEEAAHNwZWNpZmllcgB0eXBlTmFtZQBYZm9ybQAAAAAAAAAAAAQAAAAAAAAACAAAAAAAAAAAYAEAAAAQAx4AAAAAAAAAACBYAAEAMAkAYAcAIQApBgDAAAAqQAcAAAAAAAtABgAAAAAAAAAMAAAAAAAAAACgAQAAAFEEAP4D/AIAAAAAAAAAAgAAAAAAAAAIAAAAAAAAAABgAQAAAAEACAAAAAAAAAAAYAQAAAAE/wcAAAAAAAAAAFD/////AAIAAAAAAAAACAAAAAAAAAAAYAEAAAABAAgAAAAAAAAAAGADAAAAAQAIAAAAAAAAAABgBwAAAAT/BgAAAAAAAABUT0tFTlMAAAAAAAAAAAAAbAAAAAAAAABWAAAAAAAAAFNUUklOR1MAAAAAAAAAAADCAAAAAAAAAAgAAAAAAAAARklFTERTAAAAAAAAAAAAAMoAAAAAAAAAPgAAAAAAAABGSUVMRFNFVFMAAAAAAAAACAEAAAAAAAAcAAAAAAAAAFBBVEhTAAAAAAAAAAAAAAAkAQAAAAAAAD8AAAAAAAAAU1BFQ1MAAAAAAAAAAAAAAGMBAAAAAAAAOAAAAAAAAAA="

    @Test func usdcCrateMetadata() throws {
        let metre = USDLayerMetadata.read(data: try #require(Data(base64Encoded: Self.crateMetreY)))
        #expect(metre == USDLayerMetadata.Values(metersPerUnit: 1, upAxis: .y, readable: true))
        let nothing = USDLayerMetadata.read(data: try #require(Data(base64Encoded: Self.crateNothing)))
        #expect(nothing == USDLayerMetadata.Values(readable: true))
        let inch = USDLayerMetadata.read(data: try #require(Data(base64Encoded: Self.crateInch)))
        #expect(inch.metersPerUnit == 0.0254)
        #expect(LinearUnit.fromMetresPerUnit(0.0254) == .inch)
        // Damaged: huge sizes and offsets must fail cleanly, not trap.
        let good = [UInt8](try #require(Data(base64Encoded: Self.crateInch)))
        let tocOffset = Int(good[16]) | Int(good[17]) << 8
        for patch: [UInt8] in [Array(repeating: 0xFF, count: 8), [0xF0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]] {
            var bad = good
            bad.replaceSubrange(16..<24, with: patch)                                       // TOC offset
            #expect(USDLayerMetadata.read(data: Data(bad)).readable == false)
        }
        for section in 0..<6 {                                                               // each section's start and size
            for field in [16, 24] {
                var bad = good
                let at = tocOffset + 8 + section * 32 + field
                bad.replaceSubrange(at..<at + 8, with: Array(repeating: 0xFF, count: 8))
                _ = USDLayerMetadata.read(data: Data(bad))
            }
        }
        // Inside the TOKENS and FIELDS sections: every 8-byte window set to 0xFF.
        for offset in stride(from: 88, to: tocOffset - 8, by: 1) {
            var bad = good
            bad.replaceSubrange(offset..<offset + 8, with: Array(repeating: 0xFF, count: 8))
            _ = USDLayerMetadata.read(data: Data(bad))
        }
        // Damaged: truncated after the header.
        let truncated = try #require(Data(base64Encoded: Self.crateInch)).prefix(120)
        #expect(USDLayerMetadata.read(data: truncated).readable == false)
    }

    @Test func usdzHoldsTheLayer() throws {
        var zip = ZipWriter()
        try zip.add("scene.usdc", try #require(Data(base64Encoded: Self.crateInch)), method: .store)
        let v = USDLayerMetadata.read(data: try zip.finish())
        #expect(v.metersPerUnit == 0.0254)
    }

    @Test func fbxGlobalSettings() {
        #expect(FBXGlobalSettings.unit(unitScaleFactor: 1) == .centimetre)
        #expect(FBXGlobalSettings.unit(unitScaleFactor: 100) == .metre)
        #expect(FBXGlobalSettings.unit(unitScaleFactor: 2.54) == .inch)
        #expect(FBXGlobalSettings.unit(unitScaleFactor: 0.1) == .millimetre)
        #expect(FBXGlobalSettings.unit(unitScaleFactor: 0) == nil)
        #expect(FBXGlobalSettings.upAxis(axis: 1, sign: 1) == .y)
        #expect(FBXGlobalSettings.upAxis(axis: 2, sign: 1) == .z)
        #expect(FBXGlobalSettings.upAxis(axis: 0, sign: 1) == nil)
        #expect(FBXGlobalSettings.upAxis(axis: 2, sign: -1) == nil)
        #expect(LinearUnit.fromMetresPerUnit(0.5)?.name == "0.5 m")
    }

    @Test func lz4AndIntegerCoding() {
        // Literal "abc", then a match of 6 at distance 3 → "abcabcabc"; final literal "!".
        var out: [UInt8] = []
        let block: [UInt8] = [0x32, 0x61, 0x62, 0x63, 0x03, 0x00, 0x10, 0x21]
        #expect(LZ4.decompressBlock(block[...], into: &out, limit: 100))
        #expect(String(decoding: out, as: UTF8.self) == "abcabcabc!")
        var tooSmall: [UInt8] = []
        #expect(!LZ4.decompressBlock(block[...], into: &tooSmall, limit: 4))
        // Common delta 1; codes: common, int8 (+5), int16 (−300), int32 (+70000).
        let encoded: [UInt8] = [1, 0, 0, 0, 0b1110_0100, 5, 0xD4, 0xFE, 0x70, 0x11, 0x01, 0x00]
        #expect(IntegerCoding.decode32(encoded, count: 4) == [1, 6, UInt32(bitPattern: -294), UInt32(bitPattern: -294 + 70000)])
    }
}
