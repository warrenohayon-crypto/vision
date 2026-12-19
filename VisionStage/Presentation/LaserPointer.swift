//
//  LaserPointer.swift
//  VisionStage
//
//  The presentation's laser-pointer highlight (card P3-02): a bright red dot with a soft halo
//  where the presenter taps, which fades out after a moment. It never selects anything. One
//  entity, reused; its parent must be unscaled (the Mac/iPad scene, or the immersive space's
//  content), so `radius` is real metres.
//

import Foundation
import RealityKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@MainActor
final class LaserPointer {
    let root = Entity()
    private var fade: Task<Void, Never>?

    /// How long the dot stays fully lit, then how long it fades (seconds).
    static let holdDuration: Double = 1.6
    static let fadeDuration: Double = 0.6

    init() {
        root.name = "laser pointer"
        let dot = ModelEntity(mesh: .generateSphere(radius: 1),
                              materials: [UnlitMaterial(color: Material.Color(red: 1, green: 0.1, blue: 0.08, alpha: 1))])
        var haloMaterial = UnlitMaterial(color: Material.Color(red: 1, green: 0.2, blue: 0.15, alpha: 1))
        haloMaterial.blending = .transparent(opacity: 0.3)
        haloMaterial.writesDepth = false
        let halo = ModelEntity(mesh: .generateSphere(radius: 2.6), materials: [haloMaterial])
        root.addChild(dot)
        root.addChild(halo)
        root.isEnabled = false
    }

    /// Lights the dot at `position` (its parent's coordinates) with a core of `radius` metres.
    func show(at position: SIMD3<Float>, radius: Float) {
        fade?.cancel()
        root.position = position
        root.scale = SIMD3(repeating: max(radius, 0.001))
        root.components.set(OpacityComponent(opacity: 1))
        root.isEnabled = true
        fade = Task { @MainActor [root] in
            try? await Task.sleep(for: .seconds(Self.holdDuration))
            let steps = 20
            for i in 1...steps {
                guard !Task.isCancelled else { return }
                root.components.set(OpacityComponent(opacity: 1 - Float(i) / Float(steps)))
                try? await Task.sleep(for: .seconds(Self.fadeDuration / Double(steps)))
            }
            guard !Task.isCancelled else { return }
            root.isEnabled = false
        }
    }

    func hide() {
        fade?.cancel()
        fade = nil
        root.isEnabled = false
    }
}
