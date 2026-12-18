import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("GDTF reader and importer")
struct GDTFTests {
    @Test func readsTypeModesGeometryAndPhysicalData() throws {
        let result = try GDTFReader().read(Synth.gdtf(), fileName: "Robe@Robin_MegaPointe@Rev7.gdtf")
        let type = result.fixtureType
        #expect(type.name == "Robin MegaPointe")
        #expect(type.manufacturer == "Robe Lighting")
        #expect(type.gdtfFixtureTypeID == UUID(uuidString: Synth.spotTypeGUID))
        #expect(type.revision == "Rev 7")
        #expect(type.fileName == "Robe@Robin_MegaPointe@Rev7.gdtf")
        #expect(type.id == GDTFReader.fixtureTypeID(gdtfFixtureTypeID: UUID(uuidString: Synth.spotTypeGUID), fileName: type.fileName))
        let details = try #require(type.details)
        #expect(details.dataVersion == "1.1")
        #expect(details.shortName == "MegaP")
        #expect(details.physical == GDTFPhysicalData(weight: 22.5, powerConsumption: 470, legHeight: 0.1,
                                                     operatingTemperatureLow: 0, operatingTemperatureHigh: 45))
        #expect(details.wheelCount == 2 && details.wheelSlotCount == 3)

        // Geometry tree: Base → Yoke → Head → (Beam, unknown future node); references; template Pixel.
        #expect(details.geometries.map(\.name) == ["Base", "Pixel"])
        let base = details.geometries[0]
        #expect(base.children.map(\.type) == ["Axis", "GeometryReference", "GeometryReference"])
        let head = base.children[0].children[0]
        #expect(head.type == "Axis" && head.name == "Head")
        #expect(head.transform.translation == SIMD3(0, 0, -0.3))
        #expect(head.children.map(\.type) == ["Beam", "FutureGeometry"])
        #expect(base.children[1].referencedGeometry == "Pixel")
        let beam = try #require(head.children[0].beam)
        #expect(beam.beamType == "Spot" && beam.beamAngle == 42 && beam.fieldAngle == 45 && beam.beamRadius == 0.06)
        #expect(beam.luminousFlux == 12000 && beam.colorTemperature == 7500 && beam.throwRatio == 1)
        #expect(details.allGeometryNodes.count == 9)
        #expect(details.beams.count == 2)
        #expect(result.report.tally("geometry").converted == 9)

        // Modes: the 16-bit mode spans 39 slots (highest offset, not channel count); the pixel mode
        // has a second break through two GeometryReferences (offsets 1 and 4, three channels each).
        #expect(details.modes.map(\.name) == ["Mode 1 - Standard 16 - bit", "Pixel mode"])
        #expect(details.modes[0].channelCount == 4)
        #expect(details.modes[0].footprints == [.init(dmxBreak: 1, footprint: 39)])
        #expect(details.modes[1].footprints == [.init(dmxBreak: 1, footprint: 1), .init(dmxBreak: 2, footprint: 6)])
        #expect(type.modes == [.init(name: "Mode 1 - Standard 16 - bit", footprint: 39), .init(name: "Pixel mode", footprint: 6)])
    }

    @Test func loadsGLTFModelsFittedToTheirSize() throws {
        let result = try GDTFReader().read(Synth.gdtf(), fileName: "spot.gdtf")
        let models = try #require(result.fixtureType.details?.models)
        #expect(models.map(\.name) == ["Base", "Yoke", "Head", "Pixel"])
        #expect(models[2].file == nil && models[2].primitiveType == "Head")
        let meshID = try #require(models[0].meshID)
        let mesh = try #require(result.meshes.first { $0.id == meshID })
        let b = try #require(mesh.bounds)
        // 0.4 (Length, X) × 0.3 (Width, Y) × 0.2 (Height, Z) after Y-up → Z-up.
        expectClose(SIMD3<Double>(b.max - b.min), SIMD3(0.4, 0.3, 0.2), tolerance: 1e-6)
        #expect(models[1].meshID == nil)   // 3DS: no decoder
        #expect(result.report.tally("model") == .init(converted: 1, approximated: 2, lost: 1))
    }

    @Test func aPluggedIn3DSDecoderIsUsed() throws {
        let decoder: EmbeddedMeshDecoder = { _, name in
            #expect(name == "models/3ds/yoke(1).3ds")
            return MeshAsset(primitives: [.init(positions: [SIMD3(0, 0, 0), SIMD3(100, 0, 0), SIMD3(0, 0, 100)], indices: [0, 1, 2])])
        }
        let result = try GDTFReader(meshDecoders: ["3ds": decoder]).read(Synth.gdtf(), fileName: "spot.gdtf")
        #expect(result.fixtureType.details?.models[1].meshID != nil)
        #expect(result.report.tally("model").lost == 0)
    }

    @Test func toleratesNewerVersionsAndUnknownNodes() throws {
        let newer = try GDTFReader().read(Synth.gdtf(dataVersion: "2.0", extraXML: "<NewSection><Thing/></NewSection>"), fileName: "a.gdtf")
        #expect(newer.fixtureType.details?.dataVersion == "2.0")
        #expect(newer.report.warnings.isEmpty)
        let future = try GDTFReader().read(Synth.gdtf(dataVersion: "3.4"), fileName: "a.gdtf")
        #expect(future.report.warnings.count == 1)
        let missing = try GDTFReader().read(Synth.gdtf(dataVersion: ""), fileName: "a.gdtf")
        #expect(missing.report.warnings.count == 1)
        #expect(missing.fixtureType.modes.count == 2)
    }

    @Test func malformedArchivesThrow() throws {
        #expect(throws: InterchangeError.self) { try GDTFReader().read(Data("not a zip".utf8), fileName: "x.gdtf") }
        var noDescription = ZipWriter()
        try noDescription.add("readme.txt", Data("hi".utf8))
        #expect(throws: InterchangeError.self) { try GDTFReader().read(try noDescription.finish(), fileName: "x.gdtf") }
        var badXML = ZipWriter()
        try badXML.add("description.xml", Data("<GDTF><FixtureType Name=".utf8))
        #expect(throws: InterchangeError.self) { try GDTFReader().read(try badXML.finish(), fileName: "x.gdtf") }
        var wrongRoot = ZipWriter()
        try wrongRoot.add("description.xml", Data("<Other/>".utf8))
        #expect(throws: InterchangeError.self) { try GDTFReader().read(try wrongRoot.finish(), fileName: "x.gdtf") }
    }

    @Test func matrixParsing() throws {
        let t = try #require(GDTFReader.parseMatrix("{0,-1,0,1}{1,0,0,2}{0,0,1,3}{0,0,0,1}"))
        // Row-major text: the first row is (m00 m01 m02 tx).
        #expect(t.translation == SIMD3(1, 2, 3))
        #expect(t.apply(toVector: SIMD3(1, 0, 0)) == SIMD3(0, 1, 0))
        #expect(GDTFReader.parseMatrix("{1,0,0}{0,1,0}{0,0,1}") == .identity)
        #expect(GDTFReader.parseMatrix("{1,0}{0,1}") == nil)
        #expect(GDTFReader.parseMatrix("{0,0,0,0}{0,0,0,0}{0,0,0,0}{0,0,0,1}") == nil)
    }

    @Test func catalogMatching() throws {
        let matcher = FixtureCatalogMatcher(catalog: .bundled)
        #expect(matcher.match(manufacturer: "Robe Lighting", names: ["Robin MegaPointe"])?.productID == "robe-megapointe")
        #expect(matcher.match(manufacturer: "Robe", names: ["MegaPointe"]) == .init(productID: "robe-megapointe", isExact: true))
        #expect(matcher.match(manufacturer: "Martin Professional", names: ["MAC Aura XB"])?.productID == "martin-mac-aura-xb")
        #expect(matcher.match(manufacturer: "Robe", names: ["Unknown Blaster 9000"]) == nil)
        #expect(matcher.match(manufacturer: "Nobody", names: ["MegaPointe"]) == nil)
        // Loose matches are refused: a short generic name, and a brand that only shares letters.
        #expect(matcher.match(manufacturer: "Robe", names: ["Spot"]) == nil)
        #expect(matcher.match(manufacturer: "Robert Juliat", names: ["MegaPointe"]) == nil)
        #expect(matcher.match(manufacturer: "ClayPaky", names: ["Sharpy"])?.productID == "clay-paky-sharpy")
        #expect(matcher.match(manufacturer: "Clay Paky S.p.A.", names: ["Sharpy Plus"])?.productID == "clay-paky-sharpy-plus")
        let custom = ProductCatalog(products: [CatalogProduct(id: "x-spot", brand: "Acme", model: "Spot 1", category: .lighting,
                                                              family: "Spot", shape: .movingHead, width: 0.3, height: 0.5, depth: 0.3)])
        #expect(FixtureCatalogMatcher(catalog: custom).match(manufacturer: "ACME Inc", names: ["spot-1"])?.productID == "x-spot")
    }

    @Test func standaloneImportThroughTheRegistry() async throws {
        let url = try TestFiles.write(Synth.gdtf(), named: "Robe@Robin_MegaPointe@Rev7.gdtf")
        let registry = FormatRegistry(importers: [MVRImporter(), GDTFImporter()])
        #expect(try registry.importFormat(for: url).id == "gdtf")
        let result = try await registry.importFile(at: url)
        #expect(result.fragment.fixtureTypes.count == 1)
        #expect(result.fragment.nodeCount == 0)
        #expect(result.fragment.meshes.count == 1)
        #expect(result.report.tally("catalog.matched").converted == 1)
        #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
        // Merging puts the type in the library; re-importing is a no-op.
        var doc = StageDocument()
        _ = try ImportMergeCommand(result).apply(to: &doc)
        #expect(doc.fixtureTypes.count == 1)
        let again = try await registry.importFile(at: url)
        #expect(try ImportMergeCommand(again).plan(for: doc).isNoOp)
    }
}
