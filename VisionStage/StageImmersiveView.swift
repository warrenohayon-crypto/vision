//
//  StageImmersiveView.swift
//  VisionStage
//

import SwiftUI
import RealityKit
import UIKit

// MARK: - 3D Immersive View

struct StageImmersiveView: View {
    @EnvironmentObject var model: StageViewModel
    @State private var scene = SceneCache()

    var body: some View {
        RealityView { content in
            content.add(scene.root)
            scene.root.addChild(FloorGrid.make())
            scene.sync(with: model.elements)
        } update: { _ in
            scene.sync(with: model.elements)
        }
        // Tap an element to select it in the control panel.
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
            if let id = scene.elementID(for: value.entity) {
                model.selectedElement = model.elements.first { $0.id == id }
            }
        })
        // Drag an element across the floor to move it.
        .gesture(DragGesture().targetedToAnyEntity().onChanged { value in
            guard let id = scene.elementID(for: value.entity),
                  var element = model.elements.first(where: { $0.id == id }) else { return }
            let p = value.convert(value.location3D, from: .local, to: scene.root)
            element.position.x = (p.x * 10).rounded() / 10
            element.position.z = (p.z * 10).rounded() / 10
            model.updateElement(element)
            if model.selectedElement?.id == id { model.selectedElement = element }
        })
    }
}
