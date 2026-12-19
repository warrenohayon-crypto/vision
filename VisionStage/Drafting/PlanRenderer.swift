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
//  PERF-02: after an in-place edit of the list, `update(_:delta:)` copies only the ranges that
//  changed into buffers allocated with room to grow; holes left by the edit are degenerate
//  strokes and zero-area triangles, which draw nothing.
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
    private var segmentCapacity = 0
    private var fills: (any MTLBuffer)?
    private var fillCount = 0
    private var fillCapacity = 0
    private var styles: (any MTLBuffer)?
    /// One byte per item: bit 0 selected, bit 1 dragged.
    private var flags: (any MTLBuffer)?
    private var itemCount = 0
    private var flagCapacity = 0
    /// Bytes copied to the GPU by the last `setDisplayList` or `update` (work counter).
    private(set) var lastUploadBytes = 0
    /// Full uploads so far.
    private(set) var fullUploads = 0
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
        // Room for edits to append without a new buffer.
        func room(_ n: Int) -> Int { n + max(n / 4, 1024) }
        segmentCapacity = room(segmentCount)
        fillCapacity = room(fillCount)
        segments = Self.buffer(device, list.segments, capacity: segmentCapacity)
        fills = Self.buffer(device, list.fillVertices, capacity: fillCapacity)
        lastUploadBytes = list.segments.count * MemoryLayout<PlanDisplayList.Segment>.stride
            + list.fillVertices.count * MemoryLayout<PlanDisplayList.FillVertex>.stride
        fullUploads += 1
        uploadStyles(list)
        flagCapacity = room(itemCount)
        flags = device.makeBuffer(length: flagCapacity, options: .storageModeShared)
        if let flags { memset(flags.contents(), 0, flags.length) }
        flaggedItems = []
    }

    /// Applies an in-place edit of the list uploaded last (`delta` = the ranges written since);
    /// falls back to a full upload when the list outgrew its buffers or moved its origin.
    func update(_ list: PlanDisplayList, delta: PlanDisplayList.Delta) {
        guard list.origin == origin, list.segments.count <= segmentCapacity, list.fillVertices.count <= fillCapacity,
              list.items.count <= flagCapacity, segments != nil, fills != nil, flags != nil else {
            setDisplayList(list)
            return
        }
        var bytes = 0
        if let segments { bytes += Self.copy(list.segments, ranges: delta.segments, into: segments) }
        if let fills { bytes += Self.copy(list.fillVertices, ranges: delta.fills, into: fills) }
        segmentCount = list.segments.count
        fillCount = list.fillVertices.count
        itemCount = list.items.count
        if delta.stylesChanged { uploadStyles(list) }
        lastUploadBytes = bytes
    }

    private static func buffer<T>(_ device: any MTLDevice, _ items: [T], capacity: Int) -> (any MTLBuffer)? {
        let buffer = device.makeBuffer(length: max(capacity, 1) * MemoryLayout<T>.stride, options: .storageModeShared)
        if let buffer { _ = copy(items, ranges: [0..<items.count], into: buffer) }
        return buffer
    }

    private static func copy<T>(_ items: [T], ranges: [Range<Int>], into buffer: any MTLBuffer) -> Int {
        let stride = MemoryLayout<T>.stride
        var bytes = 0
        items.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for r in ranges where !r.isEmpty && r.upperBound <= items.count && r.upperBound * stride <= buffer.length {
                (buffer.contents() + r.lowerBound * stride).copyMemory(from: base + r.lowerBound * stride, byteCount: r.count * stride)
                bytes += r.count * stride
            }
        }
        return bytes
    }

    private func uploadStyles(_ list: PlanDisplayList) {
        var styleData: [SIMD4<Float>] = []
        styleData.reserveCapacity(max(list.styles.count, 1) * 2)
        for s in list.styles { styleData += [PlanColors.display(s.color), SIMD4(PlanColors.points(forWeight: s.weight), 0, 0, 0)] }
        if styleData.isEmpty { styleData = [.one, .zero] }
        styles = device.makeBuffer(bytes: styleData, length: styleData.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
    }

    private func updateFlags(_ frame: PlanFrame) {
        guard let flags else { return }
        let p = flags.contents().bindMemory(to: UInt8.self, capacity: max(flagCapacity, 1))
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
