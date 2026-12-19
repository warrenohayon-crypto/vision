// swift-tools-version: 6.2
// VisionStageRenderJob (card X1-01): photoreal still renders of a document.
//
// - Platform-neutral part (all platforms, so an iPad or Vision Pro can build a job to send to a
//   Mac later): `RenderSceneBuilder` turns a `StageDocument`, a camera and `RenderSettings` into the
//   renderer's input: a GLB of the geometry (the I-07 glTF writer with the renderer's product
//   models) plus a `RenderSceneDescription` (camera, lights, principled materials, haze, settings)
//   as JSON. `RenderProgressParser` reads the helper's progress lines.
// - macOS part (`#if os(macOS)`): `BlenderLocator` finds a user-installed Blender, and
//   `BlenderRenderJob` runs it headless (Cycles) as a separate process with the bundled driver
//   script `Resources/visionstage_cycles_render.py`, reports progress, supports cancel and returns
//   the PNG. Blender is GPL: it is never linked or bundled; see docs/RENDER.md.

import PackageDescription

let package = Package(
    name: "VisionStageRenderJob",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageRenderJob", targets: ["VisionStageRenderJob"]),
    ],
    dependencies: [
        .package(path: "../VisionStageCore"),
        .package(path: "../VisionStageInterchange"),
        .package(path: "../VisionStageRender"),
        .package(path: "../VisionStageMeshImport"),
    ],
    targets: [
        .target(
            name: "VisionStageRenderJob",
            dependencies: [
                .product(name: "VisionStageCore", package: "VisionStageCore"),
                .product(name: "VisionStageInterchange", package: "VisionStageInterchange"),
                .product(name: "VisionStageRender", package: "VisionStageRender"),
                .product(name: "VisionStageMeshImport", package: "VisionStageMeshImport"),
            ],
            resources: [.copy("Resources/visionstage_cycles_render.py")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "VisionStageRenderJobTests",
            dependencies: ["VisionStageRenderJob"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
