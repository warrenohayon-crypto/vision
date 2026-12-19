//
//  PlanRenderer.swift
//  VisionStage
//
//  Draws a plan display list with Metal (card D2-01): every stroke is an instanced, antialiased
//  quad whose width is in screen points whatever the zoom, and fills are plain triangles. The
//  geometry is uploaded once per display list; panning and zooming change only a few uniforms,
//  so a 150,000-line drawing redraws in well under a frame. Segments shorter than a quarter of a
//  pixel are dropped in the vertex shader (level of detail).
//
//  No SwiftUI: `PlanMetalView` hosts it, and AppLogicTests renders it offscreen.
//

import Foundation
import Metal
import simd
import VisionStageCore

/// What the renderer needs to know about the view for one frame.
nonisolated struct PlanFrame {
    /// Page point at the centre of the view, metres.
    var center: SIMD2<Double>
    /// View points per metre.
    var scale: Double
    /// Drawable size in pixels.
    var pixelSize: SIMD2<Double>
    /// Pixels per point.
    var pixelScale: Double
    /// Display-list items drawn highlighted, and items drawn moved by `dragOffset` (page metres).
    var selectedItems: [Int] = []
    var draggedItems: [Int] = []
    var dragOffset: SIMD2<Double> = .zero
}

/// Display colours for a plan, from document colours (linear) to sRGB, keeping strokes visible on
/// the dark plan background (black lines turn light, as CAD programs do with colour 7).
nonisolated enum PlanColors {
    static func display(_ c: StageColor) -> SIMD4<Float> {
        func encode(_ v: Double) -> Float {
            let x = min(max(v, 0), 1)
            return Float(x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055)
        }
        var rgb = SIMD3<Float>(encode(c.red), encode(c.green), encode(c.blue))
        let luminance = simd_dot(rgb, SIMD3(0.2126, 0.7152, 0.0722))
        if luminance < 0.18 { rgb = rgb * 0.3 + SIMD3(repeating: 0.75) }
        return SIMD4(rgb, Float(min(max(c.alpha, 0), 1)))
    }

    /// Pen width in points for a weight in millimetres: 0.25 mm (and thinner) is one point.
    static func points(forWeight mm: Double) -> Float { Float(max(1, mm / 0.25)) }

    static let selection = SIMD4<Float>(0.25, 0.62, 1, 1)
}

@MainActor
final class PlanRenderer {
    let device: any MTLDevice
    let pixelFormat: MTLPixelFormat
    private let strokePipeline: any MTLRenderPipelineState
    private let fillPipeline: any MTLRenderPipelineState

    private var segments: (any MTLBuffer)?
    private var segmentCount = 0
    private var fills: (any MTLBuffer)?
    private var fillCount = 0
    private var styles: (any MTLBuffer)?
    /// One byte per item: bit 0 selected, bit 1 dragged.
    private var flags: (any MTLBuffer)?
    private var itemCount = 0
    private var origin = SIMD2<Double>.zero
    private var flaggedItems: Set<Int> = []

    /// Nil when Metal is unavailable.
    init?(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice(), pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device else { return nil }
        self.device = device
        self.pixelFormat = pixelFormat
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            func pipeline(_ vertex: String) throws -> any MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: "planFragment")
                let a = d.colorAttachments[0]!
                a.pixelFormat = pixelFormat
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .sourceAlpha
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.sourceAlphaBlendFactor = .one
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: d)
            }
            strokePipeline = try pipeline("strokeVertex")
            fillPipeline = try pipeline("fillVertex")
        } catch {
            return nil
        }
    }

    var isEmpty: Bool { segmentCount == 0 && fillCount == 0 }

    /// Uploads a display list (replacing the previous one).
    func setDisplayList(_ list: PlanDisplayList) {
        origin = list.origin
        segmentCount = list.segments.count
        fillCount = list.fillVertices.count
        itemCount = list.items.count
        segments = list.segments.withUnsafeBytes { raw in
            raw.count > 0 ? device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) : nil
        }
        fills = list.fillVertices.withUnsafeBytes { raw in
            raw.count > 0 ? device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared) : nil
        }
        var styleData: [SIMD4<Float>] = []
        styleData.reserveCapacity(max(list.styles.count, 1) * 2)
        for s in list.styles { styleData += [PlanColors.display(s.color), SIMD4(PlanColors.points(forWeight: s.weight), 0, 0, 0)] }
        if styleData.isEmpty { styleData = [.one, .zero] }
        styles = device.makeBuffer(bytes: styleData, length: styleData.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        flags = device.makeBuffer(length: max(itemCount, 1), options: .storageModeShared)
        flaggedItems = []
    }

    private func updateFlags(_ frame: PlanFrame) {
        guard let flags else { return }
        let p = flags.contents().bindMemory(to: UInt8.self, capacity: max(itemCount, 1))
        for i in flaggedItems where i < itemCount { p[i] = 0 }
        flaggedItems = []
        for i in frame.selectedItems where i >= 0 && i < itemCount { p[i] |= 1; flaggedItems.insert(i) }
        for i in frame.draggedItems where i >= 0 && i < itemCount { p[i] |= 2; flaggedItems.insert(i) }
    }

    /// Encodes the drawing into `pass` (whose colour attachment the caller cleared or loaded).
    func encode(_ frame: PlanFrame, into commandBuffer: any MTLCommandBuffer, pass: MTLRenderPassDescriptor) {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        guard !isEmpty, let styles, let flags else { return }
        updateFlags(frame)
        // Page → pixels around the centre, relative to the list's origin (single precision is fine there).
        let pixelsPerMetre = frame.scale * frame.pixelScale
        var u = Uniforms(center: SIMD2<Float>(frame.center - origin), pixelsPerMetre: Float(pixelsPerMetre),
                         pixelScale: Float(frame.pixelScale), viewSize: SIMD2<Float>(frame.pixelSize),
                         dragOffset: SIMD2<Float>(frame.dragOffset), selection: PlanColors.selection)
        encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setVertexBuffer(styles, offset: 0, index: 2)
        encoder.setVertexBuffer(flags, offset: 0, index: 3)
        if let fills, fillCount > 0 {
            encoder.setRenderPipelineState(fillPipeline)
            encoder.setVertexBuffer(fills, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: fillCount)
        }
        if let segments, segmentCount > 0 {
            encoder.setRenderPipelineState(strokePipeline)
            encoder.setVertexBuffer(segments, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: segmentCount)
        }
    }

    private struct Uniforms {
        var center: SIMD2<Float>
        var pixelsPerMetre: Float
        var pixelScale: Float
        var viewSize: SIMD2<Float>
        var dragOffset: SIMD2<Float>
        var selection: SIMD4<Float>
    }

    // Layouts match PlanDisplayList.Segment (24 bytes), FillVertex (16 bytes) and Uniforms above.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Segment { float2 a; float2 b; uint style; uint item; };
    struct FillVertex { float2 p; uint style; uint item; };
    struct Uniforms { float2 center; float pixelsPerMetre; float pixelScale; float2 viewSize; float2 dragOffset; float4 selection; };
    struct Out { float4 position [[position]]; float4 color; float across; float halfWidth; };

    static float2 toPixels(float2 p, constant Uniforms &u) { return (p - u.center) * u.pixelsPerMetre; }
    static float4 toClip(float2 px, constant Uniforms &u) { return float4(px / (u.viewSize * 0.5), 0, 1); }

    vertex Out strokeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device Segment *segments [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                            const device float4 *styles [[buffer(2)]], const device uchar *flags [[buffer(3)]]) {
        Segment s = segments[iid];
        uchar f = flags[s.item];
        float2 offset = (f & 2) ? u.dragOffset : float2(0);
        float2 a = toPixels(s.a + offset, u), b = toPixels(s.b + offset, u);
        float4 color = styles[s.style * 2];
        float width = styles[s.style * 2 + 1].x * u.pixelScale;
        if (f & 1) { color = u.selection; width += u.pixelScale; }
        float2 d = b - a;
        float len = length(d);
        Out o;
        o.color = color;
        o.halfWidth = width * 0.5;
        // Level of detail: drop strokes shorter than a quarter pixel (degenerate quad, no fragments).
        if (len < 0.25) { o.position = float4(0, 0, 2, 1); o.across = 0; return o; }
        float2 dir = d / len, n = float2(-dir.y, dir.x);
        float along = (vid & 1) ? len + 0.5 : -0.5;
        float side = (vid & 2) ? 1.0 : -1.0;
        float reach = o.halfWidth + 1.0;
        o.position = toClip(a + dir * along + n * side * reach, u);
        o.across = side * reach;
        return o;
    }

    vertex Out fillVertex(uint vid [[vertex_id]], const device FillVertex *vertices [[buffer(0)]],
                          constant Uniforms &u [[buffer(1)]], const device float4 *styles [[buffer(2)]],
                          const device uchar *flags [[buffer(3)]]) {
        FillVertex v = vertices[vid];
        uchar f = flags[v.item];
        float2 offset = (f & 2) ? u.dragOffset : float2(0);
        Out o;
        o.position = toClip(toPixels(v.p + offset, u), u);
        float4 c = styles[v.style * 2];
        if (f & 1) { c = float4(mix(c.rgb, u.selection.rgb, 0.5), max(c.a, 0.3)); }
        o.color = c;
        o.across = 0;
        o.halfWidth = 1e6;
        return o;
    }

    fragment float4 planFragment(Out in [[stage_in]]) {
        float coverage = clamp(in.halfWidth + 0.5 - abs(in.across), 0.0, 1.0);
        return float4(in.color.rgb, in.color.a * coverage);
    }
    """
}
