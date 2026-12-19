import Foundation
import simd

/// Triangle-mesh data, stored once per document in ``StageDocument/meshes`` and referenced by
/// nodes, so large meshes can be written outside the JSON (F-03) and instanced by the renderer.
///
/// Vertex data is single precision in the mesh's own local frame (metres, Z up). Importers
/// should recentre large meshes and put the offset into the node transform, which is double.
public struct StageMesh: Identifiable, Sendable, Equatable, Codable {
    /// A run of triangles drawn with one material slot.
    public struct Part: Sendable, Equatable, Codable {
        public var materialSlot: Int
        /// Triangle list, three indices per triangle, into the mesh's vertex arrays.
        public var indices: [UInt32]

        public init(materialSlot: Int = 0, indices: [UInt32]) {
            self.materialSlot = materialSlot; self.indices = indices
        }
    }

    /// Where the mesh came from (for import reports and re-import matching).
    public struct Source: Sendable, Equatable, Codable {
        public var fileName: String
        public var contentHash: String?

        public init(fileName: String, contentHash: String? = nil) {
            self.fileName = fileName; self.contentHash = contentHash
        }
    }

    public var id: MeshID
    public var name: String
    public var positions: [SIMD3<Float>]
    /// Empty, or one per position.
    public var normals: [SIMD3<Float>]
    /// Empty, or one per position.
    public var uvs: [SIMD2<Float>]
    public var parts: [Part]
    public var source: Source?

    public init(id: MeshID = MeshID(), name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [],
                parts: [Part], source: Source? = nil) {
        self.id = id; self.name = name; self.positions = positions; self.normals = normals
        self.uvs = uvs; self.parts = parts; self.source = source
    }

    public var materialSlotCount: Int { (parts.map(\.materialSlot).max() ?? -1) + 1 }
    public var triangleCount: Int { parts.reduce(0) { $0 + $1.indices.count / 3 } }

    /// Axis-aligned bounds of the positions, or nil for an empty mesh.
    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard var lo = positions.first else { return nil }
        var hi = lo
        for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (lo, hi)
    }

    /// Problems with the mesh data itself (index range, attribute counts).
    public var dataIssues: [String] {
        var issues: [String] = []
        if !normals.isEmpty && normals.count != positions.count { issues.append("normals count \(normals.count) != positions \(positions.count)") }
        if !uvs.isEmpty && uvs.count != positions.count { issues.append("uvs count \(uvs.count) != positions \(positions.count)") }
        for (i, part) in parts.enumerated() {
            if part.indices.count % 3 != 0 { issues.append("part \(i): index count not a multiple of 3") }
            if part.materialSlot < 0 { issues.append("part \(i): negative material slot") }
            if let bad = part.indices.first(where: { Int($0) >= positions.count }) { issues.append("part \(i): index \(bad) out of range") }
        }
        return issues
    }
}

/// A use of a mesh, assigning materials to its slots (index = slot; nil = class/default material).
public struct MeshReference: Sendable, Equatable, Codable {
    public var meshID: MeshID
    public var materials: [MaterialID?]

    public init(meshID: MeshID, materials: [MaterialID?] = []) {
        self.meshID = meshID; self.materials = materials
    }
}

/// One inline piece of geometry inside a node, with its own transform relative to the node.
///
/// This mirrors an MVR `Geometries` block (several `Geometry3D` / `Symbol` items, each with a
/// matrix and no UUID of its own). Keeping them inline, instead of as child nodes with invented
/// IDs, means a re-import does not duplicate them.
public struct GeometryItem: Sendable, Equatable, Codable {
    public enum Source: Sendable, Equatable, Codable {
        case mesh(MeshReference)
        case symbol(SymbolID)

        private enum CodingKeys: String, CodingKey { case type, mesh, symbol }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "mesh": self = .mesh(try c.decode(MeshReference.self, forKey: .mesh))
            case "symbol": self = .symbol(try c.decode(SymbolID.self, forKey: .symbol))
            case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown geometry source \(other)")
            }
        }
        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .mesh(let m): try c.encode("mesh", forKey: .type); try c.encode(m, forKey: .mesh)
            case .symbol(let s): try c.encode("symbol", forKey: .type); try c.encode(s, forKey: .symbol)
            }
        }
    }

    public var source: Source
    public var transform: StageTransform
    /// The item's own UUID in the source file, if it had one (MVR `<Symbol uuid>`; `Geometry3D` has none).
    /// Written back on export so the round trip keeps identities.
    public var sourceID: UUID?

    public init(_ source: Source, transform: StageTransform = .identity, sourceID: UUID? = nil) {
        self.source = source; self.transform = transform; self.sourceID = sourceID
    }

    public static func mesh(_ ref: MeshReference, transform: StageTransform = .identity, sourceID: UUID? = nil) -> GeometryItem {
        GeometryItem(.mesh(ref), transform: transform, sourceID: sourceID)
    }
    public static func symbol(_ id: SymbolID, transform: StageTransform = .identity, sourceID: UUID? = nil) -> GeometryItem {
        GeometryItem(.symbol(id), transform: transform, sourceID: sourceID)
    }
}

/// A 2D curve in the node's local XY plane (metres). F-05 and the drafting tools (Phase 3)
/// add snapping and editing on top.
public enum Curve2D: Sendable, Equatable, Codable {
    case line(start: SIMD2<Double>, end: SIMD2<Double>)
    /// Counter-clockwise from `startAngle` to `endAngle`, degrees.
    case arc(center: SIMD2<Double>, radius: Double, startAngle: Double, endAngle: Double)
    case circle(center: SIMD2<Double>, radius: Double)
    case polyline(points: [SIMD2<Double>], isClosed: Bool)
    /// Piecewise cubic Bézier: points are p0, c1, c2, p1, c1, c2, p2, … (3n + 1 points).
    case cubicBezier(points: [SIMD2<Double>], isClosed: Bool)

    private enum CodingKeys: String, CodingKey { case type, start, end, center, radius, startAngle, endAngle, points, isClosed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "line":
            self = .line(start: try c.decode(SIMD2<Double>.self, forKey: .start), end: try c.decode(SIMD2<Double>.self, forKey: .end))
        case "arc":
            self = .arc(center: try c.decode(SIMD2<Double>.self, forKey: .center), radius: try c.decode(Double.self, forKey: .radius),
                        startAngle: try c.decode(Double.self, forKey: .startAngle), endAngle: try c.decode(Double.self, forKey: .endAngle))
        case "circle":
            self = .circle(center: try c.decode(SIMD2<Double>.self, forKey: .center), radius: try c.decode(Double.self, forKey: .radius))
        case "polyline":
            self = .polyline(points: try c.decode([SIMD2<Double>].self, forKey: .points), isClosed: try c.decode(Bool.self, forKey: .isClosed))
        case "cubicBezier":
            self = .cubicBezier(points: try c.decode([SIMD2<Double>].self, forKey: .points), isClosed: try c.decode(Bool.self, forKey: .isClosed))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown curve type \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .line(start, end):
            try c.encode("line", forKey: .type); try c.encode(start, forKey: .start); try c.encode(end, forKey: .end)
        case let .arc(center, radius, startAngle, endAngle):
            try c.encode("arc", forKey: .type); try c.encode(center, forKey: .center); try c.encode(radius, forKey: .radius)
            try c.encode(startAngle, forKey: .startAngle); try c.encode(endAngle, forKey: .endAngle)
        case let .circle(center, radius):
            try c.encode("circle", forKey: .type); try c.encode(center, forKey: .center); try c.encode(radius, forKey: .radius)
        case let .polyline(points, isClosed):
            try c.encode("polyline", forKey: .type); try c.encode(points, forKey: .points); try c.encode(isClosed, forKey: .isClosed)
        case let .cubicBezier(points, isClosed):
            try c.encode("cubicBezier", forKey: .type); try c.encode(points, forKey: .points); try c.encode(isClosed, forKey: .isClosed)
        }
    }
}

/// A set of 2D curves drawn in the node's local XY plane.
public struct CurveSet: Sendable, Equatable, Codable {
    public var curves: [Curve2D]
    public var strokeColor: StageColor?
    public var fillColor: StageColor?
    /// Pen width in millimetres on paper (DXF lineweight / 100: 0.25, 0.5 …); nil = the class's,
    /// else the thinnest. Optional so documents without it encode as before (D2-01).
    public var lineWeight: Double?

    public init(curves: [Curve2D], strokeColor: StageColor? = nil, fillColor: StageColor? = nil, lineWeight: Double? = nil) {
        self.curves = curves; self.strokeColor = strokeColor; self.fillColor = fillColor; self.lineWeight = lineWeight
    }
}
