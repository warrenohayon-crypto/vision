import Foundation
import simd
import VisionStageCore
@testable import VisionStageInterchange

/// Fixtures live in `Tests/Fixtures/DXF` (outside the test target, so `Package.swift` needs no
/// resources). `make_fixtures.py` there regenerates them and their ezdxf ground truth.
enum DXFFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/DXF", isDirectory: true)

    static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
    static func data(_ name: String) throws -> Data { try Data(contentsOf: url(name)) }

    static func truth(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url(name + ".truth.json"))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    static func importFixture(_ name: String, options: ImportOptions = ImportOptions()) throws -> ImportResult {
        try DXFImporter.importData(data(name), fileName: name, options: options)
    }
}

/// Builds DXF text for tests: `dxf(header: ["$INSUNITS": "6"], entities: [...])`.
enum DXFBuilder {
    static func file(version: String = "AC1015", header: [(String, Int, String)] = [], tables: String = "", blocks: String = "",
                     entities: String) -> String {
        var s = "  0\nSECTION\n  2\nHEADER\n  9\n$ACADVER\n  1\n\(version)\n"
        for (name, code, value) in header { s += "  9\n\(name)\n\(code)\n\(value)\n" }
        s += "  0\nENDSEC\n"
        if !tables.isEmpty { s += "  0\nSECTION\n  2\nTABLES\n  0\nTABLE\n  2\nLAYER\n\(tables)  0\nENDTAB\n  0\nENDSEC\n" }
        if !blocks.isEmpty { s += "  0\nSECTION\n  2\nBLOCKS\n\(blocks)  0\nENDSEC\n" }
        s += "  0\nSECTION\n  2\nENTITIES\n\(entities)  0\nENDSEC\n  0\nEOF\n"
        return s
    }

    /// One record from (code, value) pairs.
    static func record(_ type: String, _ pairs: [(Int, Any)]) -> String {
        var s = "  0\n\(type)\n"
        for (code, value) in pairs { s += "\(code)\n\(value)\n" }
        return s
    }

    static func layer(_ name: String, colour: Int = 7, flags: Int = 0) -> String {
        record("LAYER", [(2, name), (70, flags), (62, colour)])
    }

    static func importText(_ text: String, fileName: String = "test.dxf", options: ImportOptions = ImportOptions()) throws -> ImportResult {
        try DXFImporter.importData(Data(text.utf8), fileName: fileName, options: options)
    }
}

/// World-space geometry of a fragment with symbols expanded, for comparing with ezdxf.
struct FlatGeometry {
    struct Polyline {
        var points: [SIMD3<Double>]
        var layer: LayerID?
        /// The DXF handle of the scene entity this came from (the top-level node's).
        var handle: String?
        /// The node's own handle.
        var ownHandle: String?
        var isLine: Bool
        var underDimension: Bool
        var nodeName: String
    }

    var polylines: [Polyline] = []
    var meshTriangles: [String: Int] = [:]

    init(_ doc: StageDocument) {
        let world = doc.worldTransforms()
        for root in doc.sceneRootIDs {
            visit(root, doc: doc, parent: .identity, worldOverride: world[root], inheritedLayer: nil, topHandle: nil, underDimension: false)
        }
    }

    private mutating func visit(_ id: NodeID, doc: StageDocument, parent: StageTransform, worldOverride: StageTransform?,
                                inheritedLayer: LayerID?, topHandle: String?, underDimension: Bool) {
        guard let node = doc.node(id) else { return }
        let w = worldOverride ?? parent * node.transform
        let layer = node.layerID ?? inheritedLayer
        let handle = topHandle ?? node.foreignData["dxf.handle"]
        let dim = underDimension || node.name == "Dimension"
        switch node.kind {
        case .geometry(let g):
            for curve in g.curves?.curves ?? [] {
                let pts = FlatGeometry.sample(curve).map { w.apply(toPoint: SIMD3($0, 0)) }
                var isLine = false
                if case .line = curve { isLine = true }
                polylines.append(Polyline(points: pts, layer: layer, handle: handle, ownHandle: node.foreignData["dxf.handle"],
                                          isLine: isLine, underDimension: dim, nodeName: node.name))
            }
            for item in g.items {
                if case .mesh(let ref) = item.source, let mesh = doc.meshes[ref.meshID], let h = handle {
                    meshTriangles[h, default: 0] += mesh.triangleCount
                }
            }
        case .symbolInstance(let s):
            if let symbol = doc.symbol(s.symbolID) {
                for r in symbol.rootNodeIDs {
                    visit(r, doc: doc, parent: w, worldOverride: nil, inheritedLayer: layer, topHandle: handle, underDimension: dim)
                }
            }
        default: break
        }
        for child in node.childIDs {
            visit(child, doc: doc, parent: w, worldOverride: nil, inheritedLayer: layer, topHandle: handle, underDimension: dim)
        }
    }

    static func sample(_ curve: Curve2D) -> [SIMD2<Double>] {
        switch curve {
        case let .line(a, b): return [a, b]
        case let .circle(c, r):
            return (0...128).map { i in let t = Double(i) / 128 * 2 * .pi; return c + r * SIMD2(cos(t), sin(t)) }
        case let .arc(c, r, start, end):
            var sweep = (end - start).truncatingRemainder(dividingBy: 360)
            if sweep <= 0 { sweep += 360 }
            return (0...128).map { i in let t = (start + sweep * Double(i) / 128) * .pi / 180; return c + r * SIMD2(cos(t), sin(t)) }
        case let .polyline(pts, closed): return closed && !pts.isEmpty ? pts + [pts[0]] : pts
        case let .cubicBezier(pts, _):
            var out: [SIMD2<Double>] = pts.isEmpty ? [] : [pts[0]]
            var i = 0
            while i + 3 < pts.count {
                for k in 1...32 {
                    let t = Double(k) / 32, u = 1 - t
                    let b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t
                    let p: SIMD2<Double> = pts[i] * b0 + pts[i + 1] * b1
                    out.append(p + pts[i + 2] * b2 + pts[i + 3] * b3)
                }
                i += 3
            }
            return out
        }
    }

    static func distance(_ p: SIMD3<Double>, toSegment a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = b - a
        let l = simd_length_squared(d)
        guard l > 0 else { return simd_distance(p, a) }
        let t = min(max(simd_dot(p - a, d) / l, 0), 1)
        return simd_distance(p, a + d * t)
    }

    static func distance(_ p: SIMD3<Double>, to polylines: [[SIMD3<Double>]]) -> Double {
        var best = Double.infinity
        for pl in polylines {
            if pl.count == 1 { best = min(best, simd_distance(p, pl[0])) }
            for i in 0..<max(0, pl.count - 1) { best = min(best, distance(p, toSegment: pl[i], pl[i + 1])) }
        }
        return best
    }
}

extension Array where Element == Any {
    var vector: SIMD3<Double> { SIMD3((self[0] as! NSNumber).doubleValue, (self[1] as! NSNumber).doubleValue, (self[2] as! NSNumber).doubleValue) }
}
