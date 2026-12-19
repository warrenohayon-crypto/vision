// swift-tools-version: 6.2
// VisionStageInterchange: importers and exporters for other apps' files (MVR, GDTF, DXF, glTF,
// USD, OBJ …) on top of VisionStageCore. Like the core it is platform-neutral: Foundation, simd
// and Compression, plus Core Graphics, Core Text and ImageIO for the PDF sheet plots (`Sheets/`,
// D3-01; all available on every Apple platform). No RealityKit, SwiftUI or UIKit, so it builds
// and tests on the Mac with `swift build && swift test`.
//
// Layout: `Framework/`, `Normalization/`, `Merge/` and `Shared/` are the shared framework (I-01).
// Each format gets its own folder next to them (`MVR/`, `DXF/`, `Mesh/` …), owned by its card.

import PackageDescription

let package = Package(
    name: "VisionStageInterchange",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageInterchange", targets: ["VisionStageInterchange"]),
    ],
    dependencies: [
        .package(path: "../VisionStageCore"),
    ],
    targets: [
        .target(
            name: "VisionStageInterchange",
            dependencies: [
                .product(name: "VisionStageCore", package: "VisionStageCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VisionStageInterchangeTests",
            dependencies: ["VisionStageInterchange"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
