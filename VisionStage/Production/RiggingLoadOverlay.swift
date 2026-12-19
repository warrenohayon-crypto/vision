//
//  RiggingLoadOverlay.swift
//  VisionStage
//
//  The 3D overlay of rigging-point loads (card P1-02): a sphere on every rigging point, green
//  when the estimate is within the working load limit with complete data, amber near the limit
//  or with missing data or rating, red when overloaded, lifting or unsupported. A billboard label
//  above the rig says it is an estimate, so the overlay is never seen without the warning.
//  Lives in model space under the renderer's root (like the D5-01 snap guide), so it survives
//  rebuilds; no collision, so it never takes taps from the objects.
//

import CoreText
import Foundation
import RealityKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import VisionStageCore

@MainActor
final class RiggingLoadOverlay {
    private let root: Entity = {
        let e = Entity()
        e.name = "rigging load overlay"
        return e
    }()
    private var spheres: [NodeID: ModelEntity] = [:]
    private var label: ModelEntity?
    private var markers: [RiggingMarker] = []
    private var displayScale: Float = 1
    private weak var controller: ProductionController?

    /// Marker radius in real-world metres (the same size at 1:50 and 1:1), and the smallest in model metres.
    private static let realRadius: Float = 0.006
    private static let minimumModelRadius: Float = 0.08

    /// Starts drawing `controller`'s markers under `parent` (the renderer's root).
    func attach(to parent: Entity, controller: ProductionController) {
        detach()
        parent.addChild(root)
        self.controller = controller
        controller.addOverlayListener(self) { [weak self] markers in self?.show(markers) }
    }

    func detach() {
        controller?.removeOverlayListener(self)
        controller = nil
        show([])
        root.removeFromParent()
    }

    func setDisplayScale(_ scale: Float) {
        displayScale = max(scale, 1e-6)
        layout()
    }

    private func show(_ markers: [RiggingMarker]) {
        self.markers = markers
        let ids = Set(markers.map(\.id))
        for (id, e) in spheres where !ids.contains(id) { e.removeFromParent(); spheres[id] = nil }
        for m in markers {
            let sphere = spheres[m.id] ?? {
                let e = ModelEntity(mesh: .generateSphere(radius: 1))
                root.addChild(e)
                spheres[m.id] = e
                return e
            }()
            sphere.model?.materials = [Self.material(m.severity)]
            sphere.position = SIMD3<Float>(m.position)
        }
        root.isEnabled = !markers.isEmpty
        layout()
    }

    private func layout() {
        let r = max(Self.minimumModelRadius, Self.realRadius / displayScale)
        for e in spheres.values { e.scale = SIMD3(repeating: r) }
        guard !markers.isEmpty else { label?.isEnabled = false; return }
        let label = self.label ?? makeLabel()
        // Above the rig's centre, clear of the highest point.
        let positions = markers.map { SIMD3<Float>($0.position) }
        let centre = positions.reduce(SIMD3<Float>.zero, +) / Float(positions.count)
        let top = positions.map(\.z).max() ?? 0
        label.position = SIMD3(centre.x, centre.y, top + 6 * r)
        label.scale = SIMD3(repeating: 25 * r)
        label.isEnabled = true
    }

    private func makeLabel() -> ModelEntity {
        let text = String(localized: "Estimate — not a structural calculation; must be verified by a qualified rigger/engineer.")
        let mesh = MeshResource.generateText(text, extrusionDepth: 0.001, font: .systemFont(ofSize: 0.1, weight: .semibold),
                                             alignment: .center)
        let e = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: .white)])
        // Centre the text on its anchor, then face the viewer.
        let b = mesh.bounds
        let holder = ModelEntity()
        e.position = -b.center
        holder.addChild(e)
        holder.components.set(BillboardComponent())
        root.addChild(holder)
        label = holder
        return holder
    }

    private static func material(_ severity: RiggingAnalysis.Severity) -> UnlitMaterial {
        switch severity {
        case .green: UnlitMaterial(color: .init(red: 0.2, green: 0.8, blue: 0.3, alpha: 1))
        case .amber: UnlitMaterial(color: .init(red: 1.0, green: 0.7, blue: 0.1, alpha: 1))
        case .red: UnlitMaterial(color: .init(red: 0.95, green: 0.2, blue: 0.15, alpha: 1))
        }
    }
}
