import Foundation
import simd

// Free-form solids (card D4-01): the recipe of a solid built by the modeling tools. A solid node is
// an ordinary `.geometry` node whose `FreeGeometry.solid` holds the recipe and whose `items` hold
// one mesh item with the evaluated result (a normal `StageMesh` in `StageDocument.meshes`). So the
// renderer, the plan view and every exporter draw and write solids as meshes without knowing about
// them, and the recipe stays editable: the modeling commands (package VisionStageGeometry, which
// evaluates recipes with the Manifold kernel) regenerate the mesh whenever the recipe changes.
// "Flatten" drops the recipe and keeps the mesh.

/// How a solid is made: a profile extruded along its plane normal, or a boolean of other solids.
///
/// Encoded as `{"type": "extrusion" | "boolean", "value": {...}}`.
public indirect enum SolidDefinition: Sendable, Equatable, Codable {
    case extrusion(Extrusion)
    case boolean(SolidBoolean)

    public var extrusion: Extrusion? { if case .extrusion(let e) = self { e } else { nil } }
    public var boolean: SolidBoolean? { if case .boolean(let b) = self { b } else { nil } }

    /// Every document mesh this recipe reads (mesh operands, at any depth). The result mesh of the
    /// solid node itself is not part of the recipe.
    public var meshReferences: [MeshReference] {
        switch self {
        case .extrusion: return []
        case .boolean(let b):
            return b.operands.flatMap { operand -> [MeshReference] in
                switch operand.source {
                case .mesh(let ref): [ref]
                case .solid(let def): def.meshReferences
                }
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "extrusion": self = .extrusion(try c.decode(Extrusion.self, forKey: .value))
        case "boolean": self = .boolean(try c.decode(SolidBoolean.self, forKey: .value))
        case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown solid type \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .extrusion(let e): try c.encode("extrusion", forKey: .type); try c.encode(e, forKey: .value)
        case .boolean(let b): try c.encode("boolean", forKey: .type); try c.encode(b, forKey: .value)
        }
    }
}

/// A closed profile in the node's local XY plane, extruded along local +Z (or −Z for a negative
/// height). Loops inside loops are holes (by nesting depth, whatever their direction); several
/// separate outer loops give several pieces.
public struct Extrusion: Sendable, Equatable, Codable {
    /// The profile's curves (closed curves, or open curves joined end to start), metres.
    public var profile: [Curve2D]
    /// Metres along local Z; negative extrudes downward. Never 0.
    public var height: Double
    /// Taper: the top profile's size relative to the bottom, scaled about each piece's centroid
    /// (1 = straight walls, 0.5 = half size at the top, 1.2 = flared). Greater than 0.
    public var topScale: Double
    /// Whether the bottom (z = 0) and top faces are closed. A solid with an open end is drawn and
    /// exported but cannot take part in booleans.
    public var capStart: Bool
    public var capEnd: Bool
    /// Chord tolerance for arcs, circles and Béziers, metres; nil = ``defaultTolerance``.
    public var tolerance: Double?

    public static let defaultTolerance = 0.002

    public init(profile: [Curve2D], height: Double, topScale: Double = 1, capStart: Bool = true, capEnd: Bool = true,
                tolerance: Double? = nil) {
        self.profile = profile; self.height = height; self.topScale = topScale
        self.capStart = capStart; self.capEnd = capEnd; self.tolerance = tolerance
    }

    /// True when both ends are capped (a closed solid that booleans accept).
    public var isClosed: Bool { capStart && capEnd }
}

/// A boolean of two or more operands, kept with its operands so they stay editable.
public struct SolidBoolean: Sendable, Equatable, Codable {
    public enum Operation: String, Sendable, Codable, CaseIterable {
        /// Everything inside any operand.
        case union
        /// The first operand minus all the others.
        case subtract
        /// What is inside every operand.
        case intersect
    }

    public var operation: Operation
    public var operands: [SolidOperand]

    public init(operation: Operation, operands: [SolidOperand]) {
        self.operation = operation; self.operands = operands
    }
}

/// One input of a boolean: a nested recipe or a closed document mesh, placed in the boolean node's
/// local frame. The name, layer, class and node ID of the node it came from are kept so "Release
/// Operands" can put it back as a node of its own.
public struct SolidOperand: Sendable, Equatable, Codable {
    public enum Source: Sendable, Equatable, Codable {
        case solid(SolidDefinition)
        /// A closed (watertight) mesh, for example an imported one.
        case mesh(MeshReference)

        private enum CodingKeys: String, CodingKey { case type, solid, mesh }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "solid": self = .solid(try c.decode(SolidDefinition.self, forKey: .solid))
            case "mesh": self = .mesh(try c.decode(MeshReference.self, forKey: .mesh))
            case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown operand source \(other)")
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .solid(let s): try c.encode("solid", forKey: .type); try c.encode(s, forKey: .solid)
            case .mesh(let m): try c.encode("mesh", forKey: .type); try c.encode(m, forKey: .mesh)
            }
        }
    }

    public var source: Source
    /// From the operand's frame to the boolean node's local frame.
    public var transform: StageTransform
    public var name: String
    public var layerID: LayerID?
    public var classID: ClassID
    /// The node the operand was made from, reused by "Release Operands" when it is free.
    public var sourceNodeID: NodeID?

    public init(source: Source, transform: StageTransform = .identity, name: String, layerID: LayerID? = nil,
                classID: ClassID = StageClass.noneID, sourceNodeID: NodeID? = nil) {
        self.source = source; self.transform = transform; self.name = name; self.layerID = layerID
        self.classID = classID; self.sourceNodeID = sourceNodeID
    }
}

extension NodeKind {
    /// The solid recipe of a modeled node (D4-01), nil for anything else.
    public var solid: SolidDefinition? { geometry?.solid }
}
