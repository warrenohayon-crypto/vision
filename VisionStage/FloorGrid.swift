//
//  FloorGrid.swift
//  VisionStage
//

import CoreGraphics
import Foundation
import Metal
import RealityKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - Floor grid

/// The stage floor: one 30×30 m semi-transparent plane whose material draws
/// a 1 m grid from a small generated texture tile, repeated 30 times per side.
enum FloorGrid {
    /// Side length of the floor, in metres. One texture tile covers 1 m.
    static let size: Float = 30
    /// Floor centre (unchanged from the original line-entity floor).
    static let position: SIMD3<Float> = [0, -0.01, -6]

    /// Pixels per 1 m tile.
    static let tilePixels = 512
    /// Line half-width in pixels. Lines straddle the tile edge, so the drawn
    /// line is `2 * lineHalfWidthPixels` wide (6 px of 512 ≈ 1.2 cm, close to
    /// the original 1 cm boxes).
    static let lineHalfWidthPixels = 3

    // The original floor was a plane (white 0.12, alpha 0.45) with lines
    // (white 0.35, alpha 0.5) drawn over it. These are those two layers
    // composited, so the grid looks the same as a single surface.
    static let fillGray: CGFloat = 0.12
    static let fillAlpha: CGFloat = 0.45
    static let lineGray: CGFloat = (0.35 * 0.5 + 0.12 * 0.45 * 0.5) / (0.5 + 0.45 * 0.5) // ≈ 0.279
    static let lineAlpha: CGFloat = 0.5 + 0.45 * 0.5 // 0.725

    static func make() -> Entity {
        let plane = ModelEntity(
            mesh: .generatePlane(width: size, depth: size),
            materials: [makeMaterial()]
        )
        plane.name = "FloorGrid"
        plane.position = position
        return plane
    }

    // MARK: Material

    private static func makeMaterial() -> any Material {
        guard
            let colorImage = gridImage(value: { isLine in isLine ? lineGray : fillGray }),
            let opacityImage = gridImage(value: { isLine in isLine ? lineAlpha : fillAlpha }),
            let colorTexture = try? TextureResource(image: colorImage, options: .init(semantic: .color)),
            let opacityTexture = try? TextureResource(image: opacityImage, options: .init(semantic: .raw))
        else {
            print("FloorGrid: could not build the grid texture; using a plain floor.")
            return SimpleMaterial(color: .init(white: fillGray, alpha: fillAlpha), isMetallic: false)
        }

        let sampler = MaterialParameters.Texture.Sampler(repeatingSampler())
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(colorTexture, sampler: sampler))
        material.roughness = 0.0
        material.metallic = 0.0
        // Opacity comes from a separate grayscale texture (R = G = B = alpha
        // value, the image alpha itself is 1), so any colour channel gives it.
        material.blending = .transparent(opacity: .init(scale: 1, texture: .init(opacityTexture, sampler: sampler)))
        // The plane's UVs run 0…1 across 30 m; scale so one tile = 1 m.
        material.textureCoordinateTransform = .init(scale: [size, size])
        return material
    }

    private static func repeatingSampler() -> MTLSamplerDescriptor {
        let descriptor = MTLSamplerDescriptor()
        descriptor.sAddressMode = .repeat
        descriptor.tAddressMode = .repeat
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.mipFilter = .linear
        descriptor.maxAnisotropy = 8
        return descriptor
    }

    // MARK: Texture tile

    /// One 1 m tile: the grid line runs along all four edges (half on each
    /// side, so repeated tiles form full-width lines), the rest is fill.
    /// Every pixel is opaque gray `value(isLine)`; this is used both for the
    /// colour texture and, with alpha values, for the opacity texture.
    static func gridImage(value: (_ isLine: Bool) -> CGFloat) -> CGImage? {
        let n = tilePixels
        let w = lineHalfWidthPixels
        guard let context = CGContext(
            data: nil,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        let fill = value(false)
        let line = value(true)
        context.setFillColor(red: fill, green: fill, blue: fill, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: n, height: n))

        context.setFillColor(red: line, green: line, blue: line, alpha: 1)
        context.fill([
            CGRect(x: 0, y: 0, width: w, height: n),         // left edge
            CGRect(x: n - w, y: 0, width: w, height: n),     // right edge
            CGRect(x: 0, y: 0, width: n, height: w),         // bottom edge
            CGRect(x: 0, y: n - w, width: n, height: w),     // top edge
        ])
        return context.makeImage()
    }
}
