import Foundation
import Testing
@testable import VisionStageCore

/// `Packages/VisionStageCore/Tests/Fixtures`. Kept outside the test target's folder, so it needs
/// no resource declaration in Package.swift; found through this file's path.
let fixturesDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures", isDirectory: true)

@Suite("File format fixtures")
struct FileFormatFixtureTests {
    /// The checked-in version-1 package of `SampleDocuments.demoRig()` (with placeholder GDTF files).
    /// It is frozen: never regenerate it once a later format version exists. Created once with
    /// `VSTAGE_WRITE_FIXTURES=1 swift test --filter writeVersion1Fixture`.
    static let version1DemoRig = fixturesDirectory.appendingPathComponent("v1/demo-rig.vstage", isDirectory: true)

    @Test func loadsTheCheckedInVersion1Fixture() throws {
        let result = try VStageReader().read(contentsOf: Self.version1DemoRig)
        #expect(result.originalFormatVersion == 1)
        #expect(result.manifest.appVersion == "fixture")
        #expect(result.problems == [])
        #expect(result.package == (try demoRigPackage()))
        #expect(result.document.fixtures().count == 20)
        #expect(result.document.meshes.sortedByID.first?.triangleCount == 12)
    }

    /// While version 1 is current, today's writer must reproduce the fixture byte for byte. If this
    /// fails after a model change (a new field, a renamed key), the on-disk format has changed:
    /// decide whether that needs a format-version bump and a migration (see `VStageMigrations`)
    /// before touching any fixture.
    @Test func currentWriterReproducesTheFixtureBytes() throws {
        try #require(VStageFormat.currentVersion == 1, "v1 is no longer current; this check now belongs to the newest fixture")
        let onDisk = try VStageReader.loadFiles(at: Self.version1DemoRig)
        let written = try VStageWriter(appVersion: "fixture").fileContents(of: try demoRigPackage())
        #expect(written.sortedPaths == onDisk.sortedPaths)
        for path in written.sortedPaths { #expect(written.files[path] == onDisk.files[path], "\(path) differs") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VSTAGE_WRITE_FIXTURES"] == "1"))
    func writeVersion1Fixture() throws {
        try VStageWriter(appVersion: "fixture").write(try demoRigPackage(), to: Self.version1DemoRig)
    }
}
