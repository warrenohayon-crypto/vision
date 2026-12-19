import Foundation

/// Document-level tables (everything outside the node table) that a change touched.
public struct DocumentTables: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let info = DocumentTables(rawValue: 1 << 0)
    public static let units = DocumentTables(rawValue: 1 << 1)
    /// The design layer list (order, visibility, elevation …). Elevation and visibility affect
    /// every node on the layer, so renderers should re-evaluate those nodes.
    public static let layers = DocumentTables(rawValue: 1 << 2)
    /// Classes (visibility, colour, default material) affect every node in the class.
    public static let classes = DocumentTables(rawValue: 1 << 3)
    public static let materials = DocumentTables(rawValue: 1 << 4)
    public static let meshes = DocumentTables(rawValue: 1 << 5)
    public static let recordFormats = DocumentTables(rawValue: 1 << 6)
    public static let hangingPositions = DocumentTables(rawValue: 1 << 7)
    public static let fixtureTypes = DocumentTables(rawValue: 1 << 8)
    public static let foreignData = DocumentTables(rawValue: 1 << 9)
    /// Symbol definitions: added, removed, renamed, or their root list changed.
    public static let symbols = DocumentTables(rawValue: 1 << 10)
    /// The ordered list of scene roots (`StageDocument.sceneRootIDs`).
    public static let sceneRoots = DocumentTables(rawValue: 1 << 11)
    /// Looks and the cue list (`StageDocument.lighting`, card L3-01). Draws nothing by itself.
    public static let lighting = DocumentTables(rawValue: 1 << 12)

    /// Presentation views and options (`StageDocument.presentation`, P3-02). Nothing on screen
    /// depends on it while editing. (A high bit, so cards adding tables in parallel don't collide.)
    public static let presentation = DocumentTables(rawValue: 1 << 20)

    /// Sheets, viewports and title blocks (`StageDocument.sheets`, D3-01). Nothing in the model
    /// views depends on it. (A high bit, away from other cards' tables.)
    public static let sheets = DocumentTables(rawValue: 1 << 24)

    public static let all: DocumentTables = [.info, .units, .layers, .classes, .materials, .meshes, .recordFormats,
                                             .hangingPositions, .fixtureTypes, .foreignData, .symbols, .sceneRoots,
                                             .lighting, .presentation, .sheets]
}

/// What one edit (or one undo step) did to a document, for incremental rendering and UI updates.
///
/// - `added`: nodes that did not exist before and exist now.
/// - `removed`: nodes that existed before and do not exist now.
/// - `changed`: nodes that exist before and after and whose stored value (`StageNode`, including
///   `parent` and `childIDs`) may have changed. It can contain nodes that ended up equal; it never
///   misses one that changed. Descendants of a moved or re-transformed node are **not** listed:
///   their world transform follows from the hierarchy.
/// - `tables`: the document-level tables that may have changed. A change to `layers` or `classes`
///   can change the visibility or elevation of nodes that are not listed in `changed`.
///
/// A node in a symbol definition's content affects every instance of that symbol.
public struct DocumentChange: Sendable, Equatable {
    public var added: Set<NodeID>
    public var removed: Set<NodeID>
    public var changed: Set<NodeID>
    public var tables: DocumentTables

    public init(added: Set<NodeID> = [], removed: Set<NodeID> = [], changed: Set<NodeID> = [], tables: DocumentTables = []) {
        self.added = added; self.removed = removed; self.changed = changed; self.tables = tables
    }

    public static let none = DocumentChange()

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && tables.isEmpty }

    /// Every node ID mentioned by this change.
    public var allNodeIDs: Set<NodeID> { added.union(removed).union(changed) }

    /// The net change of `self` followed by `next`.
    public func then(_ next: DocumentChange) -> DocumentChange {
        var result = self
        result.formThen(next)
        return result
    }

    /// Folds `next` (which happened after `self`) into `self`, keeping the net effect:
    /// added-then-removed cancels out, removed-then-added becomes changed.
    public mutating func formThen(_ next: DocumentChange) {
        for id in next.removed {
            if added.remove(id) != nil {
                changed.remove(id)
            } else {
                changed.remove(id)
                removed.insert(id)
            }
        }
        for id in next.added {
            if removed.remove(id) != nil {
                changed.insert(id)
            } else {
                added.insert(id)
            }
        }
        for id in next.changed where !added.contains(id) { changed.insert(id) }
        tables.formUnion(next.tables)
    }

    // MARK: Building

    mutating func noteChildListChanged(of parent: NodeParent) {
        switch parent {
        case .scene: tables.insert(.sceneRoots)
        case .symbol: tables.insert(.symbols)
        case .node(let id): changed.insert(id)
        }
    }
}
