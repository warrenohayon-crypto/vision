// swift-tools-version: 6.2
// VisionStageDMX (card L2-01): live DMX input for previz. sACN (ANSI E1.31) and Art-Net 4 receive,
// merge per universe, and the mapping from DMX levels to fixture states through the patch and the
// fixtures' GDTF channel functions. Foundation, Darwin sockets, Synchronization and VisionStageCore
// only (no RealityKit or SwiftUI), so it builds for visionOS, iOS and macOS and tests on the Mac.
//
// Layout (see README.md):
// - `Protocol/`  pure packet parsers and builders (sACN data packets, ArtDmx, ArtPoll, ArtPollReply).
// - `Merge/`     `UniverseStore`: per-source buffers, priority + HTP merge, timeouts, a thread-safe
//                snapshot read once per rendered frame.
// - `Transport/` the thin BSD-socket layer (`DMXReceiver`), interface listing.
// - `Live/`      `LiveFixtureMap` (patch + GDTF modes → bindings) and `FixtureEvaluator` (levels →
//                `FixtureLiveState`), plus default profiles for catalog fixtures with a channel count.
// - `dmx-send`   a small sACN / Art-Net test sender for this Mac (`swift run dmx-send --help`).

import PackageDescription

let package = Package(
    name: "VisionStageDMX",
    platforms: [
        .visionOS(.v26),
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "VisionStageDMX", targets: ["VisionStageDMX"]),
        .executable(name: "dmx-send", targets: ["dmx-send"]),
    ],
    dependencies: [
        .package(path: "../VisionStageCore"),
    ],
    targets: [
        .target(
            name: "VisionStageDMX",
            dependencies: [.product(name: "VisionStageCore", package: "VisionStageCore")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "dmx-send",
            dependencies: ["VisionStageDMX"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "VisionStageDMXTests",
            dependencies: ["VisionStageDMX"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
