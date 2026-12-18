import Testing
@testable import VisionStageCore

@Suite("Package")
struct PackageTests {
    @Test func packageVersionIsSet() {
        #expect(!VisionStageCore.version.isEmpty)
    }
}
