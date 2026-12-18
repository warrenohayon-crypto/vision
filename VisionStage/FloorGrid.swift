//
//  FloorGrid.swift
//  VisionStage
//

import RealityKit
import UIKit

// MARK: - Floor grid

enum FloorGrid {
    static func make() -> Entity {
        let floor = Entity()
        let plane = ModelEntity(
            mesh: .generatePlane(width: 30, depth: 30),
            materials: [SimpleMaterial(color: .init(white: 0.12, alpha: 0.45), isMetallic: false)]
        )
        plane.position = [0, -0.01, -6]
        floor.addChild(plane)
        let lineMat = SimpleMaterial(color: .init(white: 0.35, alpha: 0.5), isMetallic: false)
        for i in stride(from: -15, through: 15, by: 1) {
            let a = ModelEntity(mesh: .generateBox(width: 0.01, height: 0.001, depth: 30), materials: [lineMat])
            a.position = [Float(i), 0, -6]
            floor.addChild(a)
            let b = ModelEntity(mesh: .generateBox(width: 30, height: 0.001, depth: 0.01), materials: [lineMat])
            b.position = [0, 0, Float(i) - 6]
            floor.addChild(b)
        }
        return floor
    }
}
