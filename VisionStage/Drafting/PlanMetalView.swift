//
//  PlanMetalView.swift
//  VisionStage
//
//  Hosts `PlanRenderer` in an MTKView on Mac and iPad (card D2-01). The view is transparent, so
//  the grid behind it and the text and tool overlay in front of it are plain SwiftUI canvases,
//  and it draws only when SwiftUI updates it (pan, zoom, a new display list, selection).
//

#if !os(visionOS)
import MetalKit
import SwiftUI
import VisionStageCore

struct PlanMetalView {
    let renderer: PlanRenderer
    /// Where the list comes from (read when uploading, so the view holds no copy of it).
    let scene: PlanSceneModel
    /// Changes whenever the scene's list changes (so it is uploaded once).
    let listVersion: Int
    var center: SIMD2<Double>
    var scale: Double
    var selectedItems: [Int]
    var draggedItems: [Int]
    var dragOffset: SIMD2<Double>

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        let renderer: PlanRenderer
        let queue: (any MTLCommandQueue)?
        var uploadedVersion = -1
        var frame = PlanFrame(center: .zero, scale: 1, pixelSize: SIMD2(1, 1), pixelScale: 1)

        init(renderer: PlanRenderer) {
            self.renderer = renderer
            self.queue = renderer.device.makeCommandQueue()
        }

        nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        nonisolated func draw(in view: MTKView) {
            MainActor.assumeIsolated { render(view) }
        }

        private func render(_ view: MTKView) {
            guard let queue, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = queue.makeCommandBuffer() else { return }
            let points = view.bounds.size
            frame.pixelSize = SIMD2(Double(view.drawableSize.width), Double(view.drawableSize.height))
            frame.pixelScale = points.width > 0 ? Double(view.drawableSize.width / points.width) : 1
            renderer.encode(frame, into: buffer, pass: pass)
            buffer.present(drawable)
            buffer.commit()
        }

        func configure(_ view: MTKView) {
            view.device = renderer.device
            view.colorPixelFormat = renderer.pixelFormat
            view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            view.framebufferOnly = true
            view.delegate = self
            #if os(macOS)
            view.layer?.isOpaque = false
            #else
            view.isOpaque = false
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            #endif
        }

        func update(_ view: MTKView, with spec: PlanMetalView) {
            if uploadedVersion != spec.scene.version {
                // PERF-02: after in-place edits copy only what changed.
                if uploadedVersion >= 0, let delta = spec.scene.delta(since: uploadedVersion) {
                    renderer.update(spec.scene.list, delta: delta)
                } else {
                    renderer.setDisplayList(spec.scene.list)
                }
                uploadedVersion = spec.scene.version
            }
            frame.center = spec.center
            frame.scale = spec.scale
            frame.selectedItems = spec.selectedItems
            frame.draggedItems = spec.draggedItems
            frame.dragOffset = spec.dragOffset
            #if os(macOS)
            view.needsDisplay = true
            #else
            view.setNeedsDisplay()
            #endif
        }
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(renderer: renderer) }
}

#if os(macOS)
/// An MTKView that lets clicks through to the SwiftUI gestures around it.
final class PassThroughMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension PlanMetalView: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView {
        let view = PassThroughMTKView(frame: .zero, device: renderer.device)
        context.coordinator.configure(view)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) { context.coordinator.update(view, with: self) }
}
#else
extension PlanMetalView: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        context.coordinator.configure(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) { context.coordinator.update(view, with: self) }
}
#endif
#endif
