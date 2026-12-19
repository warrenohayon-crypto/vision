import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageGeometry

func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, clockwise: Bool = false) -> Curve2D {
    let pts: [SIMD2<Double>] = [[x0, y0], [x1, y0], [x1, y1], [x0, y1]]
    return .polyline(points: clockwise ? pts.reversed() : pts, isClosed: true)
}

/// Area of the polygon a circle flattens to (what an extrusion of it encloses exactly).
func flattenedCircleArea(_ r: Double, tolerance: Double = Extrusion.defaultTolerance) -> Double {
    abs(CurveMath.signedArea(Array(Curve2D.circle(center: .zero, radius: r).flattened(tolerance: tolerance).dropLast())))
}

func box(_ x0: Double, _ y0: Double, _ z0: Double, size: SIMD3<Double>) -> (Extrusion, StageTransform) {
    (Extrusion(profile: [rect(0, 0, size.x, size.y)], height: size.z), StageTransform(translation: SIMD3(x0, y0, z0)))
}

/// Every triangle's stored normals point to the same side as its geometric normal.
func normalsFaceOutward(_ m: SolidMesh, minDot: Double = 0) -> Bool {
    for t in stride(from: 0, to: m.indices.count, by: 3) {
        let i = (0..<3).map { Int(m.indices[t + $0]) }
        let g = simd_cross(m.positions[i[1]] - m.positions[i[0]], m.positions[i[2]] - m.positions[i[0]])
        guard simd_length(g) > 1e-12 else { continue }
        let n = simd_normalize(g)
        for k in i where simd_dot(m.normals[k], n) <= minDot { return false }
    }
    return true
}

/// A document with one layer and the given nodes at the scene root.
func document(_ nodes: [StageNode], meshes: [StageMesh] = []) throws -> StageDocument {
    var doc = StageDocument()
    let layer = DesignLayer(name: "Layer 1")
    doc.layers = [layer]
    for var n in nodes {
        n.layerID = layer.id
        try doc.insert(n)
    }
    for m in meshes { doc.meshes.upsert(m) }
    return doc
}

func curveNode(_ curves: [Curve2D], name: String = "Profile", transform: StageTransform = .identity, id: NodeID = NodeID()) -> StageNode {
    StageNode(id: id, name: name, kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves))), transform: transform)
}

/// The evaluated mesh of a solid node, from the document's mesh table.
func resultMesh(_ doc: StageDocument, _ id: NodeID) -> SolidMesh? {
    guard case .geometry(let g)? = doc.node(id)?.kind, case .mesh(let ref)? = g.items.first?.source,
          let mesh = doc.meshes[ref.meshID] else { return nil }
    return SolidMesh(mesh)
}

/// A unit-ish cube as a document mesh with split vertices (24) and normals, like an import.
func cubeMesh(size: Double = 1, id: MeshID = MeshID()) -> StageMesh {
    let e = try! ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, size, size)], height: size))
    return e.stageMesh(id: id, name: "Cube")
}
