import Foundation
import Testing
@testable import VisionStageInterchange

@Suite("Format detection")
struct DetectionTests {
    let registry = FormatRegistry()
    let zipHeader = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])

    private func best(_ name: String, _ header: Data) -> String? {
        registry.detect(fileName: name, header: header).first?.format.id
    }

    @Test func zipIsDisambiguatedByExtension() {
        #expect(best("rig.mvr", zipHeader) == "mvr")
        #expect(best("Robe@Spot.gdtf", zipHeader) == "gdtf")
        #expect(best("model.usdz", zipHeader) == "usdz")
        // A bare ZIP proves nothing on its own.
        #expect(registry.detect(fileName: "archive.zip", header: zipHeader).isEmpty)
    }

    @Test func extensionIsCaseInsensitive() {
        #expect(best("RIG.MVR", zipHeader) == "mvr")
        #expect(best("Plan.DxF", Data("  0\r\nSECTION\r\n".utf8)) == "dxf")
    }

    @Test func contentBeatsExtension() {
        // A DWG renamed to .dxf is still a DWG.
        let matches = registry.detect(fileName: "plan.dxf", header: Data("AC1032\0\0\0".utf8))
        #expect(matches.first?.format.id == "dwg")
        #expect(matches.first?.signatureStrength == .strong)
        #expect(matches.contains { $0.format.id == "dxf" && $0.contentContradictsExtension })
        // A GLB with the wrong extension.
        #expect(best("download.bin", Data("glTF\u{2}\0\0\0".utf8)) == "glb")
    }

    @Test func asciiDXFWithIndentationAndLineEndings() {
        for header in ["  0\nSECTION\n  2\nHEADER", "0\r\nSECTION\r\n", "\u{FEFF}  0\r\nSECTION", "999\nmade by X\n  0\nSECTION"] {
            #expect(best("unnamed", Data(header.utf8)) == "dxf", "\(header.debugDescription)")
        }
    }

    @Test func textAndBinarySignatures() {
        #expect(best("a.fbx", Data("Kaydara FBX Binary  \0".utf8)) == "fbx")
        #expect(best("x", Data("; FBX 7.4.0 project file".utf8)) == "fbx")
        #expect(best("x", Data("#usda 1.0\n".utf8)) == "usd")
        #expect(best("x", Data("PXR-USDC".utf8)) == "usd")
        #expect(best("x", Data("ply\nformat ascii 1.0".utf8)) == "ply")
        #expect(best("x", Data("<?xml version=\"1.0\"?>\n<COLLADA xmlns=".utf8)) == "dae")
        #expect(best("x", Data("ISO-10303-21;\nHEADER;".utf8)) == "ifc")
        // ASCII STL: weak on its own, confirmed by the extension.
        let stl = registry.detect(fileName: "part.stl", header: Data("solid part\n".utf8))
        #expect(stl.first?.format.id == "stl")
        #expect(stl.first?.score == 3)
    }

    @Test func extensionOnlyFormats() {
        let obj = registry.detect(fileName: "chair.obj", header: Data("# Blender\nv 0 0 0\n".utf8))
        #expect(obj.first?.format.id == "obj")
        #expect(obj.first?.signatureStrength == nil)
        // Binary STL has no signature at all.
        #expect(best("part.stl", Data(repeating: 0, count: 84)) == "stl")
    }

    @Test func contentContradictingExtensionIsFlaggedAndRanksLow() {
        let matches = registry.detect(fileName: "model.glb", header: Data("{\"asset\":{}}".utf8))
        let glb = matches.first { $0.format.id == "glb" }
        #expect(glb?.contentContradictsExtension == true)
        #expect(glb?.score == 1)
        // An empty file (or a directory) is matched by extension only, without a contradiction.
        let empty = registry.detect(fileName: "model.glb", header: Data())
        #expect(empty.first?.format.id == "glb")
        #expect(empty.first?.contentContradictsExtension == false)
    }

    @Test func unknownFilesMatchNothing() {
        #expect(registry.detect(fileName: "notes.txt", header: Data("hello".utf8)).isEmpty)
    }

    @Test func detectFromURLReadsTheHeader() throws {
        let url = try TestFiles.write(Data("glTF".utf8) + Data(repeating: 1, count: 10_000), named: "thing.dat")
        #expect(try registry.detect(url: url).first?.format.id == "glb")
        let folder = try TestFiles.makeDirectory().appendingPathComponent("scene.usdz")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(try registry.detect(url: folder).first?.format.id == "usdz")
        #expect(throws: InterchangeError.self) { try registry.detect(url: folder.appendingPathComponent("missing.mvr")) }
    }

    @Test func importFormatNeedsAnImporter() throws {
        let mvr = try TestFiles.write(zipHeader, named: "rig.mvr")
        #expect(throws: InterchangeError.noImporter(formatID: "mvr")) { try registry.importFormat(for: mvr) }
        let txt = try TestFiles.write(Data("hello".utf8), named: "notes.txt")
        #expect(throws: InterchangeError.unrecognizedFormat(fileName: "notes.txt")) { try registry.importFormat(for: txt) }

        var withFake = FormatRegistry()
        withFake.register(FakeImporter())
        let fake = try TestFiles.write(Data("VSFAKE\n{}".utf8), named: "renamed.txt")
        #expect(try withFake.importFormat(for: fake) == .fake)
        #expect(withFake.importableFormats == [.fake])
    }

    @Test func registeringReplacesFormatsAndLaterRegistrationsWin() {
        var registry = FormatRegistry()
        let count = registry.formats.count
        let custom = InterchangeFormat(id: "obj", name: "OBJ (custom)", fileExtensions: ["obj"])
        registry.add(custom)
        #expect(registry.formats.count == count)
        #expect(registry.format(id: "obj")?.name == "OBJ (custom)")

        struct Other: Importer {
            var formats: [InterchangeFormat] { [.fake] }
            func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                            progress: ProgressReporter) async throws -> ImportResult {
                throw InterchangeError.unsupported("never")
            }
        }
        registry.register(FakeImporter())
        registry.register(Other())
        #expect(registry.importer(for: .fake) is Other)
        #expect(registry.formats.count == count + 1)
    }

    @Test func knownFormatsHaveUniqueIDsAndExtensions() {
        let ids = InterchangeFormat.knownFormats.map(\.id)
        #expect(Set(ids).count == ids.count)
        let exts = InterchangeFormat.knownFormats.flatMap(\.fileExtensions)
        #expect(Set(exts).count == exts.count)
        #expect(InterchangeFormat.usd.preferredExtension == "usd")
    }
}
