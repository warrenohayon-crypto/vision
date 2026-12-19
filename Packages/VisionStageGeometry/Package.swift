// swift-tools-version: 6.2
// VisionStageGeometry (card D4-01): free-form modeling on top of VisionStageCore: extruding closed
// 2D profiles into solids and booleans (union / subtract / intersect) between solids, through the
// Manifold geometry kernel (R-04).
//
// - `CManifold`: Manifold v4.0.0 (Apache-2.0, tag v4.0.0, commit 2800e3b), vendored as source in
//   `Sources/CManifold/manifold` and compiled by SwiftPM through its C API. No binaries, no cmake,
//   no dependencies; serial build (MANIFOLD_PAR -1, no TBB). `wrappers/` holds one tiny translation
//   unit per Manifold source file that sets Manifold's compiler options with pragmas, so this
//   package needs no unsafeFlags and can be a dependency of the app and of other packages.
// - `VisionStageGeometry`: the Swift side: profile regions, extrusion tessellation, solid
//   evaluation, and the commands that store a solid's recipe and its evaluated mesh in a document.
//   VisionStageCore keeps the data model only (`SolidDefinition`), so the core stays free of C++.
//
// Foundation, simd and VisionStageCore only (no RealityKit or SwiftUI): builds for visionOS, iOS
// and macOS and tests on the Mac with `swift test`.

import PackageDescription

let package = Package(
    name: "VisionStageGeometry",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageGeometry", targets: ["VisionStageGeometry"]),
    ],
    dependencies: [
        .package(path: "../VisionStageCore"),
    ],
    targets: [
        .target(
            name: "CManifold",
            path: "Sources/CManifold",
            sources: ["wrappers"],
            publicHeadersPath: "manifold/bindings/c/include",
            cxxSettings: [
                .headerSearchPath("manifold/include"),
                .headerSearchPath("manifold/src"),
                .headerSearchPath("manifold/bindings/c"),
                .headerSearchPath("generated"),
                .define("MANIFOLD_PAR", to: "-1"),
                .define("MANIFOLD_NO_IOSTREAM"),
            ]
        ),
        .target(
            name: "VisionStageGeometry",
            dependencies: [
                "CManifold",
                .product(name: "VisionStageCore", package: "VisionStageCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "VisionStageGeometryTests",
            dependencies: ["VisionStageGeometry"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
