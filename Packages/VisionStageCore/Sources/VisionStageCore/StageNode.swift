import Foundation

/// Where a node sits: at the top of the scene, at the top of a symbol definition, or under another node.
public enum NodeParent: Sendable, Hashable, Codable {
    case scene
    case symbol(SymbolID)
    case node(NodeID)

    private enum CodingKeys: String, CodingKey { case type, id }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "scene": self = .scene
        case "symbol": self = .symbol(try c.decode(SymbolID.self, forKey: .id))
        case "node": self = .node(try c.decode(NodeID.self, forKey: .id))
        case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown node parent \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .scene: try c.encode("scene", forKey: .type)
        case .symbol(let id): try c.encode("symbol", forKey: .type); try c.encode(id, forKey: .id)
        case .node(let id): try c.encode("node", forKey: .type); try c.encode(id, forKey: .id)
        }
    }

    public var nodeID: NodeID? { if case .node(let id) = self { id } else { nil } }
}

/// A node of the scene graph (or of a symbol definition's content).
///
/// Nodes live in a flat table in ``StageDocument`` keyed by ``id``; the tree is expressed by
/// ``parent`` and the ordered ``childIDs``. Those two are maintained by the document's structural
/// methods (`insert`, `removeNode`, `moveNode` …) and cannot be set from outside the package.
public struct StageNode: Identifiable, Sendable, Equatable, Codable {
    /// Stable identity. Imported nodes keep their source UUID (e.g. MVR `uuid`).
    public var id: NodeID
    public var name: String
    public var kind: NodeKind
    /// Local transform relative to the parent (or to the layer / symbol origin for roots).
    public var transform: StageTransform
    /// Design layer. Required for scene nodes; nil inside symbol definitions (the instance's layer applies).
    /// A child may be on a different layer from its parent (the structural methods never change layers,
    /// so moves stay exactly invertible). It is shown only when its own and all ancestors' layers are
    /// visible; layer elevation comes from the scene root's layer. MVR export writes children in their
    /// root's layer.
    public var layerID: LayerID?
    public var classID: ClassID
    public var isVisible: Bool
    public var isLocked: Bool
    /// For a child of a fixture: the GDTF geometry it is attached to, e.g. `Base.Yoke.Head`
    /// (MVR `ChildPosition`). The transform is then relative to that geometry.
    public var attachmentPoint: String?
    /// Record-field metadata, one entry per record format.
    public var records: [RecordInstance]
    /// Opaque data from other formats kept for round trip, keyed by namespaced key
    /// (e.g. `mvr.UserData`, `mvr.Connections`). Never interpreted.
    public var foreignData: [String: String]

    public internal(set) var parent: NodeParent
    public internal(set) var childIDs: [NodeID]

    public init(id: NodeID = NodeID(), name: String, kind: NodeKind, transform: StageTransform = .identity,
                layerID: LayerID? = nil, classID: ClassID = StageClass.noneID, isVisible: Bool = true, isLocked: Bool = false,
                attachmentPoint: String? = nil, records: [RecordInstance] = [], foreignData: [String: String] = [:]) {
        self.id = id; self.name = name; self.kind = kind; self.transform = transform
        self.layerID = layerID; self.classID = classID; self.isVisible = isVisible; self.isLocked = isLocked
        self.attachmentPoint = attachmentPoint; self.records = records; self.foreignData = foreignData
        self.parent = .scene; self.childIDs = []
    }

    // MARK: Records

    public func record(_ formatID: RecordFormatID) -> RecordInstance? { records.first { $0.formatID == formatID } }

    /// The stored value only (format defaults are resolved by ``StageDocument/recordValue(of:format:field:)``).
    public func recordValue(format formatID: RecordFormatID, field: String) -> PropertyValue? {
        record(formatID)?.values[field]
    }

    public mutating func setRecordValue(_ value: PropertyValue?, format formatID: RecordFormatID, field: String) {
        if let i = records.firstIndex(where: { $0.formatID == formatID }) {
            records[i].values[field] = value
        } else if let value {
            records.append(RecordInstance(formatID: formatID, values: [field: value]))
        }
    }
}

/// A symbol definition (Vectorworks symbol, MVR `Symdef`): reusable content placed by
/// ``NodeKind/symbolInstance(_:)`` nodes and ``GeometryItem/Source/symbol(_:)`` items.
///
/// Its content nodes live in the document's node table with parent `.symbol(id)` at the top,
/// and are excluded from scene traversal. Symbols may nest but not recursively.
public struct SymbolDefinition: Identifiable, Sendable, Equatable, Codable {
    public var id: SymbolID
    public var name: String
    public var foreignData: [String: String]
    public internal(set) var rootNodeIDs: [NodeID]

    public init(id: SymbolID = SymbolID(), name: String, foreignData: [String: String] = [:]) {
        self.id = id; self.name = name; self.foreignData = foreignData; self.rootNodeIDs = []
    }
}

/// A removed subtree, returned by ``StageDocument/removeNode(_:)`` so it can be put back exactly
/// (the inverse needed by undo, F-04).
public struct NodeSubtree: Sendable, Equatable {
    public var rootID: NodeID
    public var parent: NodeParent
    public var index: Int
    /// All nodes of the subtree in pre-order, with their tree links as they were.
    public var nodes: [StageNode]
}

/// A removed symbol definition with its content, returned by ``StageDocument/removeSymbol(_:)``.
public struct RemovedSymbol: Sendable, Equatable {
    public var definition: SymbolDefinition
    public var content: [NodeSubtree]
}

public enum DocumentError: Error, Equatable, Sendable {
    case duplicateNodeID(NodeID)
    case unknownNode(NodeID)
    case unknownParent(NodeParent)
    case indexOutOfRange(Int)
    /// Moving a node under itself or one of its descendants.
    case wouldCreateCycle(NodeID)
    /// A symbol would (directly or through nesting) contain an instance of itself.
    case symbolCycle(SymbolID)
    case duplicateSymbolID(SymbolID)
    case unknownSymbol(SymbolID)
    case symbolInUse(SymbolID)
    case cannotChangeNodeID(NodeID)
}

/// Title and bookkeeping for a document.
public struct DocumentInfo: Sendable, Equatable, Codable {
    public var title: String
    public var notes: String
    public var createdAt: Date?
    public var modifiedAt: Date?

    public init(title: String = "Untitled", notes: String = "", createdAt: Date? = nil, modifiedAt: Date? = nil) {
        self.title = title; self.notes = notes; self.createdAt = createdAt; self.modifiedAt = modifiedAt
    }
}
