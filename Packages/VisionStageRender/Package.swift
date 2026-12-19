// swift-tools-version: 6.2
// VisionStageRender: builds a RealityKit entity tree from a VisionStageCore `StageDocument` and keeps
// it in step with `DocumentStore` changes (card F-07). RealityKit only (no SwiftUI, UIKit or AppKit
// in the sources), so it builds for visionOS, macOS and iOS and tests on the Mac with `swift test`.

import PackageDescription

let package = Package(
    name: "VisionStageRender",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageRender", targets: ["VisionStageRender"]),
    ],
    dependencies: [
        .package(path: "../VisionStageCore"),
    ],
    targets: [
        .target(
            name: "VisionStageRender",
            dependencies: [.product(name: "VisionStageCore", package: "VisionStageCore")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        // F-10 benchmark: `swift run -c release VisionStageBench` (macOS only; see docs/PERF.md).
        .executableTarget(
            name: "VisionStageBench",
            dependencies: ["VisionStageRender", .product(name: "VisionStageCore", package: "VisionStageCore")],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VisionStageRenderTests",
            dependencies: ["VisionStageRender"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
