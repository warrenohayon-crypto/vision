#if os(macOS)
import Foundation
import ImageIO
import Testing
import VisionStageCore
@testable import VisionStageRenderJob

/// Opt-in end-to-end renders through a real Blender (it takes from seconds to minutes, and minutes
/// on the first run while Cycles compiles its Metal kernels):
///
///     VISIONSTAGE_BLENDER_E2E=1 swift test --filter BlenderEndToEnd
///
/// `VISIONSTAGE_BLENDER=/path/to/Blender.app` picks a Blender; `VISIONSTAGE_RENDER_OUT=<folder>`
/// keeps the PNG and Blender's log there; `VISIONSTAGE_RENDER_SIZE=1920x1080` and
/// `VISIONSTAGE_RENDER_SAMPLES=128` change the still; `VISIONSTAGE_RENDER_CAMERA=px,py,pz,tx,ty,tz`
/// sets the camera (model space).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VISIONSTAGE_BLENDER_E2E"] == "1"), .serialized)
struct BlenderEndToEndTests {
    let env = ProcessInfo.processInfo.environment

    var blender: BlenderInstallation? {
        BlenderLocator.find(preferred: env["VISIONSTAGE_BLENDER"].map { URL(fileURLWithPath: $0) })
    }

    func festivalInput(width: Int, height: Int, samples: Int) throws -> RenderJobInput {
        let doc = try SampleDocuments.festivalDemo()
        let builder = RenderSceneBuilder()
        let bounds = try #require(try builder.bounds(of: doc))
        let settings = RenderSettings(width: width, height: height, samples: samples)
        var camera = RenderCamera.framing(min: bounds.min, max: bounds.max, aspect: settings.aspect)
        // VISIONSTAGE_RENDER_CAMERA="px,py,pz,tx,ty,tz" (model space) overrides the framing.
        let c = (env["VISIONSTAGE_RENDER_CAMERA"] ?? "").split(separator: ",").compactMap { Double($0) }
        if c.count == 6 { camera = RenderCamera(position: [c[0], c[1], c[2]], lookingAt: [c[3], c[4], c[5]]) }
        return try builder.build(document: doc, camera: camera, settings: settings)
    }

    @Test func rendersTheFestivalDemo() async throws {
        let blender = try #require(blender, "No Blender found: install it in /Applications or set VISIONSTAGE_BLENDER")
        let size = (env["VISIONSTAGE_RENDER_SIZE"] ?? "640x360").split(separator: "x").compactMap { Int($0) }
        let samples = Int(env["VISIONSTAGE_RENDER_SAMPLES"] ?? "") ?? 32
        let input = try festivalInput(width: size[0], height: size[1], samples: samples)

        let phases = Phases()
        let result = try await BlenderRenderJob(installation: blender).run(input) { phases.add($0) }
        defer { result.cleanUp() }
        print("X1-01 e2e: Blender \(blender.version ?? "?"), \(size[0])×\(size[1]), \(samples) spp, "
              + String(format: "%.1f s", result.seconds) + ", phases \(phases.names)")

        #expect(result.width == size[0] && result.height == size[1])
        #expect(phases.names.contains(RenderProgress.Phase.rendering.rawValue))
        #expect(phases.maxFraction == 1)
        // Not black, not blown out: the set is lit.
        let mean = try #require(Self.meanLuminance(result.imageURL))
        print("X1-01 e2e: mean luminance \(mean)")
        #expect(mean > 0.03 && mean < 0.9)

        // The fixtures really light the set: with the work lights and LED walls off, the render
        // with fixtures is clearly brighter than without. (Emitters inside the fixture bodies, the
        // first version's bug, make the two look the same.)
        var fixturesOnly = input
        fixturesOnly.description.lights.removeAll { $0.role == .studio }
        for i in fixturesOnly.description.materials.indices { fixturesOnly.description.materials[i].emissionStrength = 0 }
        var dark = fixturesOnly
        dark.description.lights.removeAll { $0.role == .fixture }
        var means: [Double] = []
        for variant in [fixturesOnly, dark] {
            let r = try await BlenderRenderJob(installation: blender).run(variant)
            defer { r.cleanUp() }
            means.append(try #require(Self.meanLuminance(r.imageURL)))
        }
        print("X1-01 e2e: fixtures only \(means[0]), no light \(means[1])")
        // Measured: 0.031 vs 0.019 (AgX lifts the black background; the pools and beams are a small part of the frame).
        #expect(means[0] > means[1] * 1.3)

        if let out = env["VISIONSTAGE_RENDER_OUT"] {
            let folder = URL(fileURLWithPath: out, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = folder.appendingPathComponent("festival-demo-\(size[0])x\(size[1])-\(samples)spp.png")
            try? FileManager.default.removeItem(at: png)
            try FileManager.default.copyItem(at: result.imageURL, to: png)
            try result.log.write(to: folder.appendingPathComponent("blender.log"), atomically: true, encoding: .utf8)
        }
    }

    @Test func cancellingStopsBlender() async throws {
        let blender = try #require(blender)
        let input = try festivalInput(width: 1280, height: 720, samples: 4096)
        let pid = PIDBox()
        let task = Task {
            try await BlenderRenderJob(installation: blender).run(input) { p in
                if p.phase == .rendering { pid.markRendering() }
            }
        }
        // Cancel once sampling has started (or after 3 minutes, a cold kernel compile).
        for _ in 0..<1800 where !pid.isRendering { try await Task.sleep(for: .milliseconds(100)) }
        let cancelledAt = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let stopSeconds = Date().timeIntervalSince(cancelledAt)
        print("X1-01 e2e: cancel returned after \(String(format: "%.2f", stopSeconds)) s (rendering started: \(pid.isRendering))")
        #expect(stopSeconds < 10)
    }

    static func meanLuminance(_ url: URL) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = 64, h = 36
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255
        }
        return sum / Double(w * h)
    }
}

private final class Phases: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    private var fraction = 0.0
    func add(_ p: RenderProgress) {
        lock.withLock {
            if seen.last != p.phase.rawValue { seen.append(p.phase.rawValue) }
            fraction = max(fraction, p.fraction)
        }
    }
    var names: [String] { lock.withLock { seen } }
    var maxFraction: Double { lock.withLock { fraction } }
}

private final class PIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var rendering = false
    func markRendering() { lock.withLock { rendering = true } }
    var isRendering: Bool { lock.withLock { rendering } }
}
#endif
