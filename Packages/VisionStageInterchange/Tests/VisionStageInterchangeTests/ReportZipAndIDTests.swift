import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("Import report")
struct ReportTests {
    @Test func talliesAndCappedMessages() {
        var report = ImportReport(formatID: "dxf", sourceName: "plan.dxf", maxMessagesPerCategory: 2)
        report.converted("layer", count: 6)
        for i in 0..<5 { report.approximated("entity.SPLINE", message: "spline \(i) as polyline", source: "handle \(i)") }
        report.lost("entity.PROXY", count: 3, message: "proxy objects are not supported")
        #expect(report.tally("layer") == .init(converted: 6))
        #expect(report.tally("entity.SPLINE").approximated == 5)
        #expect(report.totals == .init(converted: 6, approximated: 5, lost: 3))
        #expect(report.count(.lost) == 3)
        #expect(report.messages.count == 3)          // 2 spline messages kept, 1 proxy
        #expect(report.droppedMessageCount == 3)
        #expect(report.categories == ["entity.PROXY", "entity.SPLINE", "layer"])
        #expect(report.summary == "6 converted, 5 approximated, 3 lost")
        #expect(!report.isClean)
        #expect(report.tally("unknown").total == 0)
    }

    @Test func mergeNestedReports() {
        var mvr = ImportReport(formatID: "mvr", sourceName: "rig.mvr")
        mvr.converted("fixture", count: 4)
        var gdtf = ImportReport(formatID: "gdtf", sourceName: "Spot.gdtf")
        gdtf.converted("geometry", count: 7)
        gdtf.lost("wheel", message: "animated gobo")
        gdtf.note("GDTF 1.2", severity: .info)
        mvr.merge(gdtf, categoryPrefix: "gdtf.")
        mvr.merge(gdtf, categoryPrefix: "gdtf.")
        #expect(mvr.tally("gdtf.geometry").converted == 14)
        #expect(mvr.messages.map(\.category) == ["gdtf.wheel", "gdtf.wheel"])
        #expect(mvr.notes.count == 2)
    }

    @Test func cleanReportAndCodableRoundTrip() throws {
        var report = ImportReport(formatID: "glb", sourceName: "chair.glb")
        report.converted("mesh", count: 3)
        report.sourceSpace = ImportOptions().resolveSourceSpace(fileUnit: .metre, fileUpAxis: .y, fallback: .model)
        report.notes += report.sourceSpace!.notes
        report.bounds = ModelBounds(min: .zero, max: SIMD3(1, 1, 1))
        #expect(report.isClean)
        let data = try JSONEncoder().encode(report)
        #expect(try JSONDecoder().decode(ImportReport.self, from: data) == report)
    }

    @Test func scaleWarnings() {
        #expect(ImportFinisher.scaleWarning(for: ModelBounds(min: .zero, max: SIMD3(20, 10, 8))) == nil)
        #expect(ImportFinisher.scaleWarning(for: ModelBounds(min: .zero, max: SIMD3(20_000, 1, 1)))?.contains("very large") == true)
        #expect(ImportFinisher.scaleWarning(for: ModelBounds(min: .zero, max: SIMD3(0.02, 0.01, 0.01)))?.contains("only") == true)
        #expect(ImportFinisher.scaleWarning(for: ModelBounds(min: .zero, max: .zero)) == nil)
        #expect(ImportFinisher.scaleWarning(for: nil) == nil)
    }
}

@Suite("ZIP reader and writer")
struct ZipTests {
    @Test func roundTripStoreAndDeflate() throws {
        let xml = Data(String(repeating: "<Fixture name=\"Spot\"/>\n", count: 200).utf8)
        let binary = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var writer = ZipWriter()
        try writer.add("GeneralSceneDescription.xml", xml)
        try writer.add("models/box.glb", binary, method: .store)
        try writer.add("empty.txt", Data())
        try writer.add("Ünïcode/名前.gdtf", Data("x".utf8))
        let archive = try ZipArchive(data: try writer.finish())
        #expect(archive.entries.map(\.name) == ["GeneralSceneDescription.xml", "models/box.glb", "empty.txt", "Ünïcode/名前.gdtf"])
        #expect(archive.entry(named: "GeneralSceneDescription.xml")?.method == 8)
        #expect(archive.entry(named: "models/box.glb")?.method == 0)
        #expect(try archive.read(named: "GeneralSceneDescription.xml") == xml)
        #expect(try archive.read(named: "MODELS/BOX.GLB") == binary)
        #expect(try archive.read(named: "empty.txt").isEmpty)
        #expect(try archive.read(named: "Ünïcode/名前.gdtf") == Data("x".utf8))
        #expect(throws: ZipArchive.ZipError.missingEntry("nope")) { try archive.read(named: "nope") }
    }

    @Test func readsFromASliceWithANonZeroStartIndex() throws {
        var writer = ZipWriter()
        try writer.add("a.txt", Data("hello hello hello hello".utf8))
        let zip = try writer.finish()
        let padded = Data([1, 2, 3]) + zip
        let slice = padded[3...]
        #expect(try ZipArchive(data: slice).read(named: "a.txt") == Data("hello hello hello hello".utf8))
    }

    @Test func detectsCorruptionAndRejectsNonZips() throws {
        var writer = ZipWriter()
        try writer.add("a.txt", Data("abcdefgh".utf8), method: .store)
        var zip = try writer.finish()
        let archive = try ZipArchive(data: zip)
        let dataOffset = 30 + "a.txt".utf8.count
        zip[dataOffset] ^= 0xFF
        #expect(throws: ZipArchive.ZipError.corrupt("CRC mismatch in a.txt")) { try ZipArchive(data: zip).read(named: "a.txt") }
        #expect(try archive.read(named: "a.txt") == Data("abcdefgh".utf8))

        #expect(throws: ZipArchive.ZipError.notAZip) { try ZipArchive(data: Data("not a zip at all, just text".utf8)) }
        #expect(throws: ZipArchive.ZipError.notAZip) { try ZipArchive(data: Data()) }
        // Truncated: the central directory claims an offset past the data.
        let good = try writer.finish()
        #expect(throws: ZipArchive.ZipError.self) { try ZipArchive(data: good.suffix(40)) }
    }

    @Test func rejectsEncryptionAndUnknownMethods() throws {
        var writer = ZipWriter()
        try writer.add("a.txt", Data("abc".utf8), method: .store)
        let zip = try writer.finish()
        let cd = try #require(Self.centralDirectoryOffset(zip))
        var encrypted = zip
        encrypted[cd + 8] |= 1
        #expect(throws: ZipArchive.ZipError.unsupported("encryption")) { try ZipArchive(data: encrypted) }
        var bzip = zip
        bzip[cd + 10] = 12
        #expect(throws: ZipArchive.ZipError.unsupported("compression method 12 in a.txt")) { try ZipArchive(data: bzip).read(named: "a.txt") }
    }

    @Test func rejectsImpossibleUncompressedSizesBeforeAllocating() throws {
        var writer = ZipWriter()
        try writer.add("a.txt", Data(String(repeating: "abc", count: 100).utf8))
        var zip = try writer.finish()
        let cd = try #require(Self.centralDirectoryOffset(zip))
        #expect(zip[cd + 10] == 8)
        // Claim ~4 GB uncompressed from a few compressed bytes.
        for i in 0..<4 { zip[cd + 24 + i] = 0xFE }
        #expect(throws: ZipArchive.ZipError.self) { try ZipArchive(data: zip).read(named: "a.txt") }
    }

    @Test func detectionSeesWrittenArchivesAsZip() throws {
        var writer = ZipWriter()
        try writer.add("GeneralSceneDescription.xml", Data("<GeneralSceneDescription/>".utf8))
        let matches = FormatRegistry().detect(fileName: "rig.mvr", header: try writer.finish())
        #expect(matches.first?.format == .mvr)
    }

    @Test func crc32KnownValue() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }

    static func centralDirectoryOffset(_ zip: Data) -> Int? {
        let bytes = [UInt8](zip)
        for i in stride(from: bytes.count - 22, through: 0, by: -1)
        where bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
            return Int(bytes[i + 16]) | Int(bytes[i + 17]) << 8 | Int(bytes[i + 18]) << 16 | Int(bytes[i + 19]) << 24
        }
        return nil
    }
}

@Suite("Deterministic IDs")
struct DeterministicIDTests {
    @Test func matchesTheRFCVersion5Algorithm() {
        // uuid5(NAMESPACE_DNS, "python.org") from Python's documentation.
        let dns = UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!
        #expect(DeterministicID.uuid(namespace: dns, name: "python.org") == UUID(uuidString: "886313E1-3B8A-5372-9B90-0C9AEE199E5D")!)
    }

    @Test func stableTypedAndSeparated() {
        let a: NodeID = DeterministicID.make("dxf", "plan.dxf", "handle", "2A3")
        let b: NodeID = DeterministicID.make("dxf", "plan.dxf", "handle", "2A3")
        let c: NodeID = DeterministicID.make("dxf", "plan.dxf", "handle", "2A4")
        #expect(a == b && a != c)
        let joined1: LayerID = DeterministicID.make("a", "bc")
        let joined2: LayerID = DeterministicID.make("ab", "c")
        #expect(joined1 != joined2)
        #expect(a.rawValue.uuidString.dropFirst(14).first == "5")   // version nibble
    }

    @Test func sha1KnownVectors() {
        func hex(_ s: String) -> String { SHA1.hash(Array(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        #expect(hex("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        #expect(hex("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") == "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
    }
}
