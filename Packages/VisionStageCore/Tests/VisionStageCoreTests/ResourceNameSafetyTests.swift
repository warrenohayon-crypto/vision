import Foundation
import Testing
@testable import VisionStageCore

/// FIX-B (#3): a GDTF whose `fileName` (the MVR `GDTFSpec`) is not a safe file name must not make
/// the document unsaveable, and must come back under its original name.
@Suite("Resource name safety")
struct ResourceNameSafetyTests {
    let writer = VStageWriter(appVersion: "test")
    let reader = VStageReader()

    func package(gdtfNames: [String]) -> VStagePackage {
        var doc = StageDocument()
        var gdtf: [String: Data] = [:]
        for (i, name) in gdtfNames.enumerated() {
            doc.fixtureTypes.upsert(GDTFFixtureType(name: "Type \(i)", manufacturer: "Maker", fileName: name))
            gdtf[name] = Data("GDTF bytes \(i) for \(name)".utf8)
        }
        return VStagePackage(document: doc, gdtfFiles: gdtf)
    }

    @Test func safeNamesAreUnchanged() {
        for name in ["Robin MegaPointe.gdtf", "Generic@Generic_Spot@1.0.gdtf", "a:b.gdtf", "ünï.gdtf"] {
            #expect(VStageFormat.gdtfResourceName(forFileName: name) == name)
        }
    }

    @Test func unsafeNamesBecomeDistinctStorableNames() {
        let names = ["fixtures/Robin MegaPointe.gdtf", "a/x.gdtf", "b/x.gdtf", "a\\x.gdtf", ".hidden.gdtf", "..", "", "\0.gdtf",
                     "../../etc/passwd", String(repeating: "é", count: 300) + ".gdtf", "fixtures_Robin MegaPointe.gdtf"]
        var seen = Set<String>()
        for name in names {
            let stored = VStageFormat.gdtfResourceName(forFileName: name)
            #expect(VStageFormat.isStorableResourceName(stored), "\(name) → \(stored)")
            #expect(seen.insert(stored).inserted, "\(name) collides as \(stored)")
            #expect(VStageFormat.gdtfResourceName(forFileName: name) == stored)   // deterministic
        }
        #expect(VStageFormat.gdtfResourceName(forFileName: "fixtures/Robin MegaPointe.gdtf").hasPrefix("fixtures_Robin MegaPointe~"))
    }

    @Test func gdtfInAFolderSavesAndReopensUnderItsSpec() throws {
        let names = ["fixtures/Robin MegaPointe.gdtf", "a/x.gdtf", "b/x.gdtf", "Plain.gdtf", "..\\up.gdtf",
                     String(repeating: "x", count: 400) + ".gdtf"]
        let original = package(gdtfNames: names)
        let contents = try writer.fileContents(of: original)
        #expect(contents.skippedResources.isEmpty)
        for path in contents.files.keys {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            #expect(parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }, "\(path)")
        }
        #expect(contents.files["gdtf/Plain.gdtf"] != nil)

        let read = try reader.read(contents)
        #expect(read.problems.isEmpty, "\(read.problems)")
        #expect(read.package == original)

        // And through the file system.
        let dir = try TempDirectory()
        let url = dir.url.appendingPathComponent("Show.vstage")
        try writer.write(original, to: url)
        let reopened = try reader.read(contentsOf: url)
        #expect(reopened.problems.isEmpty, "\(reopened.problems)")
        #expect(reopened.package.gdtfFiles == original.gdtfFiles)
    }

    /// A package value that is already poisoned (written by an app before this fix, or any other
    /// way) still saves: what cannot be stored is skipped and listed, the rest is written.
    @Test func unstorableResourcesAreSkippedNotThrown() throws {
        var poisoned = package(gdtfNames: ["Good.gdtf"])
        poisoned.textures = ["../evil.png": Data([1]), "ok.png": Data([2]), String(repeating: "t", count: 300): Data([3])]
        let contents = try writer.fileContents(of: poisoned)
        #expect(contents.skippedResources == ["textures/../evil.png", "textures/" + String(repeating: "t", count: 300)])
        #expect(contents.files["textures/ok.png"] == Data([2]))
        #expect(contents.files["gdtf/Good.gdtf"] != nil)
        let read = try reader.read(contents)
        #expect(read.package.textures == ["ok.png": Data([2])])
        #expect(read.package.gdtfFiles == poisoned.gdtfFiles)
    }

    /// A GDTF nobody names keeps its stored name on read (and is not duplicated).
    @Test func unreferencedGDTFKeepsItsStoredName() throws {
        var p = package(gdtfNames: ["a/x.gdtf"])
        p.document.fixtureTypes = IDTable()
        let read = try reader.read(try writer.fileContents(of: p))
        #expect(read.package.gdtfFiles.keys.sorted() == [VStageFormat.gdtfResourceName(forFileName: "a/x.gdtf")])
    }
}

/// FIX-B (#5): DMX addresses from hand-edited files never overflow.
@Suite("DMX address bounds")
struct DMXAddressBoundsTests {
    @Test func universeIsBoundedAndAbsoluteSaturates() {
        #expect(DMXAddress(universe: DMXAddress.maximumUniverse, address: 512).isValid)
        #expect(DMXAddress(universe: DMXAddress.maximumUniverse, address: 512).absolute == DMXAddress.maximumAbsolute)
        #expect(!DMXAddress(universe: DMXAddress.maximumUniverse + 1, address: 1).isValid)
        for u in [Int.max, Int.min, Int.max / 512 + 2, 18_014_398_509_481_985, -5] {
            let a = DMXAddress(universe: u, address: 1)
            #expect(!a.isValid)
            _ = a.absolute   // must not trap
            #expect(a.advanced(by: 3) == nil)
        }
        #expect(DMXAddress(universe: Int.max, address: Int.max).absolute == .max)
        #expect(DMXAddress(universe: Int.min, address: Int.min).absolute == .min)
        #expect(DMXAddress(absolute: Int.max) == nil)
        #expect(DMXAddress(absolute: DMXAddress.maximumAbsolute + 1) == nil)
        #expect(DMXAddress(absolute: DMXAddress.maximumAbsolute)?.universe == DMXAddress.maximumUniverse)
        let a = DMXAddress(universe: 1, address: 510)
        #expect(a.advanced(by: 4) == DMXAddress(universe: 2, address: 2))
        #expect(a.advanced(by: Int.max) == nil)
        #expect(a.advanced(by: -600) == nil)
    }
}
