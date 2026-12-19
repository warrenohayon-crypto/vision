// swift-tools-version: 6.2
// VisionStageCore: the platform-neutral core of VisionStage (document model,
// file format, commands, units, geometry). It must not import RealityKit,
// SwiftUI or UIKit: Foundation, simd and Spatial only, so it builds and tests
// on the Mac with `swift build && swift test`.

import PackageDescription

let package = Package(
    name: "VisionStageCore",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageCore", targets: ["VisionStageCore"]),
    ],
    targets: [
        .target(
            name: "VisionStageCore",
            resources: [
                .copy("Resources/ProductCatalog.json"),
                .copy("Resources/ShowcaseLEDTestPattern.png"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VisionStageCoreTests",
            dependencies: ["VisionStageCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
