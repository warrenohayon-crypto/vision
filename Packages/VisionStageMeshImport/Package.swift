// swift-tools-version: 6.2
// VisionStageMeshImport (I-06): the mesh loaders for generic 3D import, on top of
// VisionStageInterchange. Since I-07 it also registers the generic 3D exporters (glTF, USDZ, OBJ,
// STL) with the renderer's product geometry, which is why it depends on VisionStageRender. They need things the interchange package must not depend on:
// - Model I/O (system framework, always available): USD, USDA, USDC, USDZ, OBJ, STL, PLY.
// - GLTFKit2 0.5.15 (MIT, prebuilt XCFramework): glTF, GLB.
//   `scripts/fetch-gltfkit2.sh` downloads it, checks its sha256 and puts it in `Vendor/`.
// - Assimp 6.0.6 (BSD-3, trimmed static XCFramework): FBX, 3DS, COLLADA.
//   `scripts/build-assimp.sh` downloads the tag, checks its sha256 and builds it into `Vendor/`.
//
// `Vendor/` is git-ignored (Assimp's five slices are 35 MB). Each binary is optional: without
// it the package still builds, its loader is compiled out (`VS_HAS_GLTFKIT2`, `VS_HAS_ASSIMP`)
// and `MeshImportLoaders.all` lists what is there. (A `url:` binary target for GLTFKit2 would be
// the usual choice, but SwiftPM's download hung in our build environment; the script is
// reproducible and lets `scripts/typecheck-app.sh` find the framework.)
//
// The loaders produce `ImportedScene`s; `MeshSceneBuilder` and `MeshSceneImporter` (in the
// interchange package) turn those into document fragments.

import Foundation
import PackageDescription

func vendored(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: Context.packageDirectory + "/Vendor/\(name).xcframework")
}
let hasGLTFKit2 = vendored("GLTFKit2")
let hasAssimp = vendored("Assimp")

var loaderDependencies: [Target.Dependency] = [
    .product(name: "VisionStageInterchange", package: "VisionStageInterchange"),
    // I-07: the generic 3D exporters take the renderer's procedural product models
    // (`ProductGeometry`, plain arrays; no RealityKit objects are created).
    .product(name: "VisionStageRender", package: "VisionStageRender"),
]
var defines: [SwiftSetting] = []
var targets: [Target] = []
if hasGLTFKit2 {
    targets.append(.binaryTarget(name: "GLTFKit2", path: "Vendor/GLTFKit2.xcframework"))
    loaderDependencies.append("GLTFKit2")
    defines.append(.define("VS_HAS_GLTFKIT2"))
}
if hasAssimp {
    targets.append(.binaryTarget(name: "CAssimp", path: "Vendor/Assimp.xcframework"))
    loaderDependencies.append("CAssimp")
    defines.append(.define("VS_HAS_ASSIMP"))
}
targets += [
    .target(
        name: "VisionStageMeshImport",
        dependencies: loaderDependencies,
        swiftSettings: [.swiftLanguageMode(.v6)] + defines,
        linkerSettings: hasAssimp ? [.linkedLibrary("c++"), .linkedLibrary("z")] : []
    ),
    .testTarget(
        name: "VisionStageMeshImportTests",
        dependencies: ["VisionStageMeshImport"],
        resources: [.copy("Fixtures")],
        swiftSettings: [.swiftLanguageMode(.v6)] + defines
    ),
]

let package = Package(
    name: "VisionStageMeshImport",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageMeshImport", targets: ["VisionStageMeshImport"]),
    ],
    dependencies: [
        .package(path: "../VisionStageInterchange"),
        .package(path: "../VisionStageRender"),
    ],
    targets: targets
)
