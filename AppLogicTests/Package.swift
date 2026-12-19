// swift-tools-version: 6.2
// Tests for the app's UI-free logic, on the Mac (the app itself only type-checks here; see
// scripts/typecheck-app.sh). `Sources/AppLogic` holds symlinks to app files, compiled with the
// app's settings (Swift 5 mode, MainActor by default, approachable concurrency). The SwiftUI
// files are compiled too, as a check that they are platform-neutral.
//
//     cd AppLogicTests && swift test
//
// Opt-in real files: VISIONSTAGE_MVR_SAMPLES=<folder with basic_gdtf.mvr> swift test
// After adding or removing Packages/VisionStageMeshImport/Vendor, run `rm -rf .build` here and
// test once with `swift test --manifest-cache none`: SwiftPM caches the manifest that decides
// whether GLTFKit2 and Assimp are linked, and touching it is not always enough.
import PackageDescription

let appSettings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .swiftLanguageMode(.v5),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "AppLogicTests",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../Packages/VisionStageCore"),
        .package(path: "../Packages/VisionStageInterchange"),
        .package(path: "../Packages/VisionStageMeshImport"),
        .package(path: "../Packages/VisionStageGeometry"),
    ],
    targets: [
        .target(
            name: "AppLogic",
            dependencies: [
                .product(name: "VisionStageCore", package: "VisionStageCore"),
                .product(name: "VisionStageInterchange", package: "VisionStageInterchange"),
                .product(name: "VisionStageMeshImport", package: "VisionStageMeshImport"),
                .product(name: "VisionStageGeometry", package: "VisionStageGeometry"),
            ],
            swiftSettings: appSettings
        ),
        .testTarget(
            name: "AppLogicTests",
            dependencies: [
                "AppLogic",
                .product(name: "VisionStageCore", package: "VisionStageCore"),
                .product(name: "VisionStageInterchange", package: "VisionStageInterchange"),
                .product(name: "VisionStageMeshImport", package: "VisionStageMeshImport"),
                .product(name: "VisionStageGeometry", package: "VisionStageGeometry"),
            ],
            swiftSettings: appSettings
        ),
    ]
)
