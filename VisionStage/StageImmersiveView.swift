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
            scene.sync(with: model.elements, selectedID: model.selectedID)
        } update: { _ in
            scene.sync(with: model.elements, selectedID: model.selectedID)
        }
        // Tap an element to select it in the control panel.
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
            if let id = scene.elementID(for: value.entity) {
                model.selectedID = id
            }
        })
        // Drag an element across the floor. The entity follows the pinch by
        // the X/Z offset from where the pinch started (so an off-center grab
        // doesn't jump), and the model is written once, on release.
        .gesture(DragGesture().targetedToAnyEntity()
            .onChanged { value in
                guard let id = scene.elementID(for: value.entity) else { return }
                let start = value.convert(value.startLocation3D, from: .local, to: scene.root)
                if !scene.isDragging(id, startPinch: start) {
                    // Locked elements (roofs, decks, tents) can be selected but not moved.
                    guard let element = model.elements.first(where: { $0.id == id }),
                          !element.isLocked else { scene.cancelDrag(); return }
                    scene.beginDrag(id, from: element.position, startPinch: start)
                }
                scene.updateDrag(pinch: value.convert(value.location3D, from: .local, to: scene.root))
            }
            .onEnded { _ in
                guard let drag = scene.endDrag(),
                      var element = model.elements.first(where: { $0.id == drag.id }) else { return }
                element.position.x = drag.position.x
                element.position.z = drag.position.z
                model.updateElement(element)
            })
    }
}
