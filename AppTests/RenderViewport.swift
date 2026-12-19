//
//  RenderViewport.swift
//  VisionStage Mac viewport render check (card F-09). Built and run on the Mac by
//  `scripts/render-viewport.sh`, with every app source except the `@main` app file.
//
//  Renders, offscreen, the same scene the Mac and iPad 3D view shows (`ViewportObjects`: the
//  SpaceRig with the document renderer, the floor, the camera framed on the document and the
//  lights) through `RealityRenderer`, and the plan view's drawing (`PlanDrawing`) through
//  `ImageRenderer`. Writes both as PNGs, checks that the rig covers a fair part of each, and
//  checks that clicking a node in either view selects it.
//

import AppKit
import Metal
import RealityKit
import SwiftUI
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageRender

@main
struct RenderViewport {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        print(condition ? "ok    \(name)" : "FAIL  \(name)")
        if !condition { failures += 1 }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else { print("usage: RenderViewport <output dir> [document.vstage]"); exit(2) }
        let outDir = URL(filePath: args[1])
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let package: VStagePackage
        if args.count >= 3 {
            let result = try StageFileDocument.read(FileWrapper(url: URL(filePath: args[2])))
            check(result.problems.isEmpty, "opened \(URL(filePath: args[2]).lastPathComponent) without problems")
            package = result.package
        } else {
            // The demo rig "New from Demo Rig" opens (DEMO-02), with its LED wall content.
            package = try SampleDocuments.showcaseDemoPackage(createdAt: Date())
        }
        let editor = StageEditor(document: package.document, gdtfFiles: package.gdtfFiles, resources: package.textures)
        let objects = ViewportObjects()
        objects.attach(editor)
        await objects.rig.renderer.waitForPendingWork()

        let width = 1280, height = 800
        let size = CGSize(width: width, height: height)
        objects.frameAll(aspect: Float(width) / Float(height))
        let entityCount = objects.rig.renderer.root.children.count
        check(entityCount > 10, "renderer built the document (\(entityCount) top-level entities)")

        try await render3D(objects, width: width, height: height, to: outDir.appending(path: "viewport-3d.png"))

        // Clicking the middle of a node in the 3D view selects it, or something in front of it.
        let visible = editor.document.visibleSceneNodeIDs()
        var direct = 0, occluded = 0, wrong = 0
        for id in visible {
            // Aim at the node's largest hit box (structures you stand under, like the roof, are
            // hollow: only their legs and beams take clicks).
            guard let entity = objects.rig.renderer.entity(for: id), let shape = objects.rig.renderer.hitShape(for: id),
                  shape.kind == .boxes,
                  let b = shape.boxes.max(by: { simd_reduce_add($0.extents) < simd_reduce_add($1.extents) }),
                  b.extents.x > 0.3, b.extents.y > 0.3 else { continue }
            let centre = entity.convert(position: b.center, to: objects.rig.stageRoot)
            guard let point = project(centre, camera: objects.camera, size: size) else { continue }
            let related = { (hit: NodeID) in
                hit == id || editor.document.ancestorIDs(of: hit).contains(id) || editor.document.ancestorIDs(of: id).contains(hit)
            }
            func name(_ n: NodeID) -> String { editor.document.node(n).map { "\($0.name) (\($0.kind.tag))" } ?? "?" }
            guard let hit = objects.hit(at: point, viewSize: size) else {
                print("      no hit for \(name(id))")
                wrong += 1
                continue
            }
            if related(hit.id) {
                direct += 1
            } else if hit.distance < simd_distance(objects.camera.position, centre) {
                occluded += 1   // a nearer object is in front of the target's centre
            } else {
                print("      \(name(id)) at \(simd_distance(objects.camera.position, centre)) m: hit \(name(hit.id)) at \(hit.distance) m")
                wrong += 1
            }
            if direct + occluded + wrong == 20 { break }
        }
        check(direct > 0 && wrong == 0,
              "3D click picks the node under the pointer (\(direct) direct, \(occluded) behind a nearer object, \(wrong) wrong)")

        // Plan view.
        // The plan's object outlines (D2-01: convex hulls of each object's corners).
        let footprints = objects.objectCorners().compactMap { PlanGeometry.footprint(id: $0.key, corners: $0.value) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        check(footprints.count > 10, "plan has the visible objects (\(footprints.count) outlines)")
        guard let bounds = PlanGeometry.bounds(of: footprints) else { finish() }
        let transform = PlanViewTransform.fitting(min: bounds.min, max: bounds.max, in: size)
        let sized = footprints.filter { !$0.isPoint }
        let target = sized.min { $0.area < $1.area } ?? footprints[0]
        let tap = transform.viewPoint(target.center, in: size)
        editor.selectedID = PlanGeometry.pick(footprints, at: transform.modelPoint(tap, in: size), tolerance: 12 / transform.scale)
        check(editor.selectedID == target.id, "plan tap selects the object under it in the shared editor")
        try renderPlan(document: editor.document, footprints: footprints, selected: editor.selectedID, transform: transform,
                       size: size, to: outDir.appending(path: "viewport-plan.png"))
        finish()
    }

    static func finish() -> Never {
        print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }

    /// The view point (origin top-left) where the stage-space `p` appears.
    static func project(_ p: SIMD3<Float>, camera: OrbitCamera, size: CGSize) -> CGPoint? {
        let local = camera.orientation.inverse.act(p - camera.position)
        guard local.z < -0.01 else { return nil }
        let tanHalf = tan(OrbitCamera.fieldOfView * .pi / 360)
        let aspect = Float(size.width / size.height)
        let ndc = SIMD2(local.x / (-local.z * tanHalf * aspect), local.y / (-local.z * tanHalf))
        guard abs(ndc.x) < 0.95, abs(ndc.y) < 0.95 else { return nil }
        return CGPoint(x: CGFloat(ndc.x + 1) / 2 * size.width, y: CGFloat(1 - ndc.y) / 2 * size.height)
    }

    // MARK: 3D

    static func render3D(_ objects: ViewportObjects, width: Int, height: Int, to url: URL) async throws {
        let renderer = try RealityRenderer()
        renderer.entities.append(objects.scene)
        renderer.activeCamera = objects.scene.findEntity(named: "camera")
        let background = CGColor(gray: 0.09, alpha: 1)
        renderer.cameraSettings.colorBackground = .color(background)

        guard let device = MTLCreateSystemDefaultDevice() else { return check(false, "Metal device") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return check(false, "render texture") }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        // A few frames, so meshes and materials are uploaded.
        for _ in 0..<6 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    print("render error: \(error)")
                    done.resume()
                }
            }
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // Background is ~0.09 grey (about 23/255; the floor grid is darker grey). Count pixels that
        // are clearly brighter or coloured: the rig.
        var lit = 0, minX = width, maxX = 0, minY = height, maxY = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let b = Int(pixels[i]), g = Int(pixels[i + 1]), r = Int(pixels[i + 2])
                if max(r, g, b) > 70 || max(r, g, b) - min(r, g, b) > 30 {
                    lit += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        let share = Double(lit) / Double(width * height)
        check(share > 0.03, String(format: "3D view shows the rig (%.1f%% of pixels lit)", share * 100))
        if lit > 0 {
            let spanX = Double(maxX - minX) / Double(width), spanY = Double(maxY - minY) / Double(height)
            check(spanX > 0.4 || spanY > 0.4, String(format: "framing fills the view (%.0f%% × %.0f%%)", spanX * 100, spanY * 100))
        }
        try writePNG(bgra: pixels, width: width, height: height, to: url)
        print("wrote \(url.path())")
    }

    // MARK: Plan

    static func renderPlan(document: StageDocument, footprints: [PlanFootprint], selected: NodeID?, transform: PlanViewTransform,
                           size: CGSize, to url: URL) throws {
        // The app's plan is a Metal view (D2-01), which does not render offscreen here: draw the
        // same outlines with a Canvas, the selection in orange.
        let view = Canvas { context, canvasSize in
            for f in footprints where f.outline.count >= 2 {
                var path = Path()
                for (i, p) in f.outline.enumerated() {
                    let v = transform.viewPoint(p, in: canvasSize)
                    if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
                }
                path.closeSubpath()
                context.stroke(path, with: .color(f.id == selected ? .orange : Color(white: 0.85)), lineWidth: f.id == selected ? 2 : 1)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.09))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else { return check(false, "plan view renders") }
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:])?.write(to: url)
        // Count drawn (non-background, non-grid) pixels.
        var drawn = 0
        for y in stride(from: 0, to: image.height, by: 2) {
            for x in stride(from: 0, to: image.width, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(NSColorSpace.deviceRGB) else { continue }
                if max(c.redComponent, c.greenComponent, c.blueComponent) > 0.3 { drawn += 1 }
            }
        }
        let sampled: Int = (image.width / 2) * (image.height / 2)
        let share: Double = Double(drawn) / Double(sampled)
        // One-pixel outlines only (no fills), so a lower share than the pre-D2-01 drawing.
        check(share > 0.004, String(format: "plan view draws the outlines (%.1f%% of pixels)", share * 100))
        print("wrote \(url.path())")
    }

    static func writePNG(bgra: [UInt8], width: Int, height: Int, to url: URL) throws {
        var data = bgra
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: info.rawValue),
              let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
