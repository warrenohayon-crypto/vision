#!/usr/bin/env swift
// Placeholder app icons for VisionStage (card C1-01). Draws a stage glyph (a truss on two towers,
// a deck and two light beams) on a dark gradient with CoreGraphics, and writes every PNG the
// asset catalog needs, plus its Contents.json files:
//
//   AppIcon.solidimagestack   visionOS: three 1024×1024 layers. Back = gradient (opaque),
//                             Middle = light beams, Front = truss and deck (both transparent).
//   AppIconFlat.appiconset    iPad: one 1024×1024, opaque (App Store rejects alpha).
//                             Mac: 16 to 1024 px, a rounded square with the standard margin.
//
// Usage (from the repo root):  swift scripts/make-app-icons.swift [VisionStage/Assets.xcassets]
// Replace the art later by overwriting the PNGs (same names and sizes) or by changing this script.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let assets = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "VisionStage/Assets.xcassets")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

enum Layer { case back, middle, front }

/// Draws `layers` into a unit square of side `s` (origin bottom-left, as in CoreGraphics).
func draw(_ ctx: CGContext, side s: CGFloat, layers: Set<Layer>) {
    if layers.contains(.back) {
        let gradient = CGGradient(colorsSpace: space,
                                  colors: [color(0.16, 0.10, 0.32), color(0.04, 0.05, 0.12)] as CFArray,
                                  locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: s * 0.5, y: s), end: CGPoint(x: s * 0.5, y: 0), options: [])
        // A faint floor glow under the deck.
        let glow = CGGradient(colorsSpace: space,
                              colors: [color(0.55, 0.35, 0.95, 0.35), color(0.55, 0.35, 0.95, 0)] as CFArray,
                              locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.5, y: s * 0.22), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.5, y: s * 0.22), endRadius: s * 0.45, options: [])
    }
    let trussY = s * 0.70, trussH = s * 0.075
    let left = s * 0.18, right = s * 0.82, towerW = s * 0.055
    let deckTop = s * 0.30
    if layers.contains(.middle) {
        // Two warm beams from the truss to the deck.
        for x in [s * 0.38, s * 0.62] {
            let beam = CGMutablePath()
            beam.move(to: CGPoint(x: x - s * 0.02, y: trussY))
            beam.addLine(to: CGPoint(x: x + s * 0.02, y: trussY))
            beam.addLine(to: CGPoint(x: x + s * 0.11, y: deckTop))
            beam.addLine(to: CGPoint(x: x - s * 0.11, y: deckTop))
            beam.closeSubpath()
            ctx.saveGState()
            ctx.addPath(beam)
            ctx.clip()
            let g = CGGradient(colorsSpace: space,
                               colors: [color(1.0, 0.86, 0.45, 0.85), color(1.0, 0.75, 0.30, 0.10)] as CFArray,
                               locations: [0, 1])!
            ctx.drawLinearGradient(g, start: CGPoint(x: x, y: trussY), end: CGPoint(x: x, y: deckTop), options: [])
            ctx.restoreGState()
        }
    }
    if layers.contains(.front) {
        let metal = color(0.88, 0.90, 0.96)
        ctx.setStrokeColor(metal)
        ctx.setFillColor(metal)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Box truss: two chords with zigzag lacing.
        let chord = s * 0.014
        ctx.setLineWidth(chord)
        ctx.strokeLineSegments(between: [CGPoint(x: left, y: trussY), CGPoint(x: right, y: trussY),
                                         CGPoint(x: left, y: trussY + trussH), CGPoint(x: right, y: trussY + trussH)])
        ctx.setLineWidth(chord * 0.6)
        let bays = 9
        let bay = (right - left) / CGFloat(bays)
        let lacing = CGMutablePath()
        lacing.move(to: CGPoint(x: left, y: trussY))
        for i in 1...bays {
            lacing.addLine(to: CGPoint(x: left + bay * CGFloat(i), y: i % 2 == 1 ? trussY + trussH : trussY))
        }
        ctx.addPath(lacing)
        ctx.strokePath()
        // Towers.
        for x in [left, right - towerW] {
            ctx.setLineWidth(chord * 0.8)
            ctx.stroke(CGRect(x: x, y: deckTop, width: towerW, height: trussY + trussH - deckTop))
        }
        // Two fixtures hanging under the truss.
        for x in [s * 0.38, s * 0.62] {
            ctx.fillEllipse(in: CGRect(x: x - s * 0.03, y: trussY - s * 0.05, width: s * 0.06, height: s * 0.06))
        }
        // The deck.
        let deck = CGPath(roundedRect: CGRect(x: s * 0.12, y: deckTop - s * 0.07, width: s * 0.76, height: s * 0.07),
                          cornerWidth: s * 0.012, cornerHeight: s * 0.012, transform: nil)
        ctx.addPath(deck)
        ctx.fillPath()
    }
}

/// Renders a square PNG of `pixels` px. `macMargin` insets the art into a rounded square (macOS icon grid).
func png(_ pixels: Int, layers: Set<Layer>, opaque: Bool, macMargin: Bool = false, to url: URL) throws {
    let info: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: info.rawValue)!
    ctx.interpolationQuality = .high
    let side = CGFloat(pixels)
    if opaque {
        ctx.setFillColor(color(0.04, 0.05, 0.12))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    }
    if macMargin {
        // Apple's macOS grid: an 824/1024 body centred, corner radius about 185/1024.
        let inset = side * 100 / 1024, body = side - 2 * inset
        ctx.addPath(CGPath(roundedRect: CGRect(x: inset, y: inset, width: body, height: body),
                           cornerWidth: body * 0.2247, cornerHeight: body * 0.2247, transform: nil))
        ctx.clip()
        ctx.translateBy(x: inset, y: inset)
        draw(ctx, side: body, layers: layers)
    } else {
        draw(ctx, side: side, layers: layers)
    }
    let image = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}

func writeJSON(_ object: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

let xcodeInfo: [String: Any] = ["author": "xcode", "version": 1]

// visionOS layered icon.
let stack = assets.appendingPathComponent("AppIcon.solidimagestack")
for (name, layer, opaque) in [("Front", Layer.front, false), ("Middle", .middle, false), ("Back", .back, true)] {
    let set = stack.appendingPathComponent("\(name).solidimagestacklayer/Content.imageset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    let file = "\(name.lowercased()).png"
    try png(1024, layers: [layer], opaque: opaque, to: set.appendingPathComponent(file))
    try writeJSON(["images": [["filename": file, "idiom": "vision", "scale": "2x"]], "info": xcodeInfo],
                  to: set.appendingPathComponent("Contents.json"))
}

// iPad (single size) and Mac.
let flat = assets.appendingPathComponent("AppIconFlat.appiconset")
try FileManager.default.createDirectory(at: flat, withIntermediateDirectories: true)
var images: [[String: Any]] = []
try png(1024, layers: [.back, .middle, .front], opaque: true, to: flat.appendingPathComponent("ios-1024.png"))
images.append(["filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "mac-\(points)@\(scale)x.png"
        try png(points * scale, layers: [.back, .middle, .front], opaque: false, macMargin: true,
                to: flat.appendingPathComponent(file))
        images.append(["filename": file, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
try writeJSON(["images": images, "info": xcodeInfo], to: flat.appendingPathComponent("Contents.json"))
print("wrote icons in \(assets.path)")
