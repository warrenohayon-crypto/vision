import Foundation
@testable import VisionStageCore

func approx(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tol: Double = 1e-9) -> Bool { (a - b).abs().max() <= tol }

extension SIMD3 where Scalar == Double {
    func abs() -> SIMD3<Double> { SIMD3(Swift.abs(x), Swift.abs(y), Swift.abs(z)) }
}

func jsonRoundTrip<T: Codable>(_ value: T) throws -> T {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try JSONDecoder().decode(T.self, from: encoder.encode(value))
}

func jsonString<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

/// A document with one layer, ready for tree tests.
func makeEmptyDoc() -> (StageDocument, LayerID) {
    var doc = StageDocument()
    let layer = DesignLayer(name: "Layer 1")
    doc.layers = [layer]
    return (doc, layer.id)
}

func group(_ name: String, layer: LayerID?, at t: SIMD3<Double> = .zero, id: NodeID = NodeID()) -> StageNode {
    StageNode(id: id, name: name, kind: .group, transform: StageTransform(translation: t), layerID: layer)
}
