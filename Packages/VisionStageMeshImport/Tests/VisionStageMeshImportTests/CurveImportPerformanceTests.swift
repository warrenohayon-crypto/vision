import CoreGraphics
import Foundation
import Metal
import RealityKit
import Testing
import VisionStageCore
import VisionStageInterchange
import VisionStageRender

/// PERF-02: a big 2D drawing from DXF bytes to the first 3D frame, through the app's path: import,
/// finisher, `ImportMergeCommand` applied to a `DocumentStore` the renderer follows, then offscreen
/// `RealityRenderer` frames. Timing only (no assertion on time). Run from Packages/VisionStageMeshImport:
///
///     CURVE_PERF=1 swift test -c release --filter CurveImportPerformance
///     CURVE_PERF=1 CURVE_PERF_LINES=50000 swift test -c release --filter CurveImportPerformance
///
/// The drawing is the DXF performance test's: LINEs on a 500-column grid (100 mm steps, 0.5 × 0.3 m
/// each) on 20 layers, in millimetres.
@Suite("Curves: import to first frame (PERF-02)", .enabled(if: ProcessInfo.processInfo.environment["CURVE_PERF"] != nil))
@MainActor
struct CurveImportPerformanceTests {
    static var lineCount: Int { Int(ProcessInfo.processInfo.environment["CURVE_PERF_LINES"] ?? "") ?? 150_000 }

    static func dxf(lines: Int) -> Data {
        var text = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1032\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
        text.reserveCapacity(lines * 120)
        var h = 0x100
        for i in 0..<lines {
            h += 1
            let x = Double(i % 500) * 100, y = Double(i / 500) * 100
            text += "0\nLINE\n5\n\(String(h, radix: 16))\n8\nL\(i % 20)\n10\n\(x)\n20\n\(y)\n30\n0.0\n11\n\(x + 500)\n21\n\(y + 300)\n31\n0.0\n"
        }
        text += "0\nENDSEC\n0\nEOF\n"
        return Data(text.utf8)
    }

    static func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

    @Test func importToFirstFrame() async throws {
        let n = Self.lineCount
        let clock = ContinuousClock()
        let data = Self.dxf(lines: n)

        var t0 = clock.now
        var result = try DXFImporter.importData(data, fileName: "perf.dxf")
        try ImportFinisher.finish(&result, options: ImportOptions())
        let importTime = clock.now - t0

        let store = DocumentStore()
        let renderer = DocumentRenderer()
        renderer.attach(to: store)
        t0 = clock.now
        _ = try store.apply(ImportMergeCommand(result, options: ImportOptions()))
        let mergeTime = clock.now - t0
        #expect(store.document.nodeCount >= n)

        // Offscreen frames: the first includes uploading every mesh.
        let device = try #require(MTLCreateSystemDefaultDevice())
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1920, height: 1080, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        let texture = try #require(device.makeTexture(descriptor: td))
        let rr = try RealityRenderer()
        rr.cameraSettings.colorBackground = .color(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
        let camera = Entity()
        camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 500, fieldOfViewInDegrees: 60))
        // Above the drawing (50 m wide), looking down. Model (x, y, z) shows at (x, z, −y).
        let depth = Float(n / 500) * 0.1
        camera.look(at: [25, 0, -depth / 2], from: [25, 60, -depth / 2 + 30], relativeTo: nil)
        rr.entities.append(contentsOf: [camera, renderer.root])
        rr.activeCamera = camera
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        func frame() async -> Duration {
            let a = clock.now
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                do { try rr.updateAndRender(deltaTime: 1 / 90, cameraOutput: output, onComplete: { _ in k.resume() }) } catch { k.resume() }
            }
            return clock.now - a
        }
        let first = await frame()
        var steady: [Double] = []
        for _ in 0..<20 { steady.append(Self.seconds(await frame()) * 1000) }
        steady.sort()

        // One edit: move a line.
        let target = try #require(store.document.sceneRootIDs.lazy.compactMap { store.document.node($0) }
            .first { if case .geometry = $0.kind { true } else { false } })
        let edits = 20
        t0 = clock.now
        for k in 0..<edits {
            var t = target.transform
            t.translation.x += 0.01 * Double(k + 1)
            _ = try store.apply(SetTransformsCommand.setTransforms([target.id: t]))
        }
        let editTime = (clock.now - t0) / edits
        let stats = renderer.statistics

        var entities = 0
        func count(_ e: Entity) { entities += 1; for c in e.children { count(c) } }
        count(renderer.root)
        print("Curve perf (\(n) lines): \(renderer.batchedCurveCount) curves merged into \(renderer.curveChunkCount) chunks, \(renderer.statistics.nodeEntities) node entities")
        print(String(format: "Curve perf (%d lines): import+finish %.3f s, merge+render build %.3f s, first frame %.3f s, frame median %.1f ms; single move %.2f ms (content builds %d); %d entities",
                     n, Self.seconds(importTime), Self.seconds(mergeTime), Self.seconds(first), steady[steady.count / 2],
                     Self.seconds(editTime) * 1000, stats.lastUpdateContentBuilds, entities))
        print(String(format: "Curve perf (%d lines): import to first frame %.3f s", n, Self.seconds(importTime + mergeTime + first)))
        rr.entities.removeAll()
    }
}
