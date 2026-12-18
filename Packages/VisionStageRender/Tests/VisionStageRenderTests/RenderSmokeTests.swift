import CoreGraphics
import Foundation
import ImageIO
import Metal
import RealityKit
import simd
import Testing
import UniformTypeIdentifiers
import VisionStageCore
@testable import VisionStageRender

/// Renders the demo rig offscreen with `RealityRenderer` (macOS) and writes a PNG.
/// Set `VISIONSTAGE_RENDER_OUT` to choose the folder (default: the temporary directory).
@MainActor
@Suite("Document renderer: offscreen render")
struct RenderSmokeTests {
    @Test func demoRigRendersToPNG() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }   // no GPU: nothing to check
        let doc = try SampleDocuments.demoRig()
        let renderer = DocumentRenderer()
        renderer.load(doc)
        await renderer.prepareBeamMaterials()
        renderer.setSelection([doc.id(named: "Main deck")])

        let size = 1600, height = 1000
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: td))

        let rr = try RealityRenderer()
        rr.cameraSettings.colorBackground = .color(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
        let camera = Entity()
        camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 200, fieldOfViewInDegrees: 50))
        // Model space: front of house, inside the hall, looking at the stage (model (0, 4, 3)).
        // The root's −90° X rotation maps model (x, y, z) to RealityKit (x, z, −y).
        camera.look(at: [0, 3.5, -4], from: [8, 5, 7], relativeTo: nil)
        let key = Entity()
        key.components.set(DirectionalLightComponent(color: .white, intensity: 4000))
        key.look(at: .zero, from: [6, 12, 10], relativeTo: nil)
        let fill = Entity()
        fill.components.set(DirectionalLightComponent(color: .white, intensity: 1500))
        fill.look(at: .zero, from: [-8, 6, -4], relativeTo: nil)
        rr.entities.append(contentsOf: [camera, key, fill, renderer.root])
        rr.activeCamera = camera

        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        for _ in 0..<3 {   // a few frames so materials and meshes are uploaded
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                do { try rr.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in k.resume() }) } catch { k.resume() }
            }
        }

        var bytes = [UInt8](repeating: 0, count: size * height * 4)
        texture.getBytes(&bytes, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, height), mipmapLevel: 0)
        // Not a blank frame: a good share of pixels differ from the background corner.
        let bg = Array(bytes[0..<3])
        var different = 0
        for i in stride(from: 0, to: bytes.count, by: 4) where abs(Int(bytes[i]) - Int(bg[0])) + abs(Int(bytes[i + 1]) - Int(bg[1])) + abs(Int(bytes[i + 2]) - Int(bg[2])) > 24 {
            different += 1
        }
        let share = Double(different) / Double(size * height)
        #expect(share > 0.05, "only \(share * 100)% of the frame differs from the background")

        let folder = ProcessInfo.processInfo.environment["VISIONSTAGE_RENDER_OUT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("demo-rig.png")
        try writePNG(&bytes, width: size, height: height, to: url)
        print("Rendered demo rig to \(url.path) (\(Int(share * 100))% non-background)")
    }

    private func writePNG(_ bytes: inout [UInt8], width: Int, height: Int, to url: URL) throws {
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image: CGImage = try bytes.withUnsafeMutableBytes { raw in
            let ctx = try #require(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: cs,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            return try #require(ctx.makeImage())
        }
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }
}
