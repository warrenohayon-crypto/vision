import Foundation
import simd
import VisionStageCore

/// Places an imported fragment into a document as **one undoable command**.
///
/// It plans against the document it is applied to and runs the plan as a `CompositeCommand` of
/// the core's primitive commands, so it is atomic (a failure rolls everything back) and its
/// inverse is exact by construction. Anything random (the new layer's ID) is chosen when the
/// command is created, so redo recreates the same thing.
///
/// **Re-import (R-01):** a fragment node whose ID already exists in the document updates that
/// node in place (properties replaced, moved if its parent changed); it is never duplicated.
/// Layers, classes, symbols, materials, meshes, record formats, hanging positions and fixture
/// types are matched by ID the same way. Rules:
/// - With ``LayerPlacement/sourceLayers`` the file decides each node's layer; with the other
///   placements, updated nodes keep the layer they are on and only new nodes go to the target.
/// - With ``ImportOptions/preserveUserState``, updated nodes, layers and classes keep their
///   visibility and lock flags.
/// - Nodes the document has but the fragment does not (deleted in the source, or added by the
///   user) are left alone. Children of updated nodes keep their order; new nodes are appended.
/// - The fragment's `info` and `units` are ignored.
///
/// Before applying, ``plan(for:)`` gives a preview (``MergeSummary``) for the import dialog. If
/// ``ImportMergePlan/isNoOp`` (re-importing an unchanged file) the app can skip applying it.
public struct ImportMergeCommand: DocumentCommand {
    public var fragment: StageDocument
    public var options: ImportOptions
    /// The file name; names the fallback layer and the undo action.
    public var sourceName: String
    public var actionName: String
    /// The ID of a layer this import creates (for ``LayerPlacement/newLayer(name:)`` or for nodes
    /// without a usable layer). Fixed at creation so redo is identical.
    public var newLayerID: LayerID

    public init(fragment: StageDocument, options: ImportOptions = ImportOptions(), sourceName: String,
                actionName: String? = nil, newLayerID: LayerID = LayerID()) {
        self.fragment = fragment; self.options = options; self.sourceName = sourceName
        self.actionName = actionName ?? "Import \(sourceName)"; self.newLayerID = newLayerID
    }

    public init(_ result: ImportResult, options: ImportOptions = ImportOptions(), sourceName: String? = nil,
                newLayerID: LayerID = LayerID()) {
        self.init(fragment: result.fragment, options: options, sourceName: sourceName ?? result.report.sourceName,
                  newLayerID: newLayerID)
    }

    public func plan(for document: StageDocument) throws -> ImportMergePlan {
        var planner = MergePlanner(command: self, document: document)
        return try planner.run()
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        let plan = try plan(for: document)
        return try CompositeCommand(actionName, plan.commands).apply(to: &document)
    }
}

/// The primitive commands a merge will run, and what they will do.
public struct ImportMergePlan: Sendable {
    public var commands: [any DocumentCommand]
    public var summary: MergeSummary
    /// Nothing would change (re-importing an unchanged file).
    public var isNoOp: Bool { commands.isEmpty }
}

/// What a merge does, for the import dialog and the report.
public struct MergeSummary: Sendable, Equatable {
    public var addedNodes: [NodeID] = []
    /// Nodes that existed and whose properties or parent change.
    public var updatedNodes: [NodeID] = []
    /// Subset of ``updatedNodes`` that move to another parent.
    public var movedNodes: [NodeID] = []
    /// Nodes that existed and stay exactly as they are.
    public var unchangedNodes: [NodeID] = []
    public var addedLayers: [LayerID] = []
    public var updatedLayers: [LayerID] = []
    public var addedClasses: [ClassID] = []
    public var updatedClasses: [ClassID] = []
    public var addedSymbols: [SymbolID] = []
    public var updatedSymbols: [SymbolID] = []
    /// Materials, meshes, record formats, hanging positions and fixture types.
    public var addedTableEntries = 0
    public var updatedTableEntries = 0
    /// Fragment layers and classes mapped onto document ones with the same name.
    public var layerMapping: [LayerID: LayerID] = [:]
    public var classMapping: [ClassID: ClassID] = [:]
    /// Nodes whose class was unknown and became the None class.
    public var nodesMovedToNoneClass = 0
    /// The translation applied by ``ImportOptions/originAlignment`` (metres).
    public var originOffset: SIMD3<Double> = .zero

    public init() {}
}

// MARK: - Planner

private struct MergePlanner {
    let command: ImportMergeCommand
    let document: StageDocument
    var options: ImportOptions { command.options }

    var fragment: StageDocument
    var commands: [any DocumentCommand] = []
    var summary = MergeSummary()

    // Resolved tables (the document's after the table edit).
    var layers: [DesignLayer] = []
    var classes: IDTable<StageClass> = IDTable()
    /// Where nodes go that the placement sends to "the target": the existing layer, a document
    /// layer with the new layer's name (so a re-import reuses it), or ``ImportMergeCommand/newLayerID``.
    var targetLayerID: LayerID
    /// Layer lookups by ID (the per-node checks would otherwise scan the layer lists).
    let fragmentLayers: [LayerID: DesignLayer]
    let documentLayerIDs: Set<LayerID>
    /// Elevations of ``layers`` once they are resolved.
    var resolvedElevations: [LayerID: Double] = [:]

    init(command: ImportMergeCommand, document: StageDocument) {
        self.command = command; self.document = document; self.fragment = command.fragment
        self.targetLayerID = command.newLayerID
        self.fragmentLayers = Dictionary(command.fragment.layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.documentLayerIDs = Set(document.layers.map(\.id))
    }

    mutating func run() throws -> ImportMergePlan {
        if case .existingLayer(let id) = options.layerPlacement, document.layer(id) == nil {
            throw CommandError.unknownLayer(id)
        }
        try alignOrigin()
        matchByName()
        try planTables()
        try planSymbols()
        for root in fragment.sceneRootIDs { try planSubtree(root, parent: .scene, inSymbol: false) }
        return ImportMergePlan(commands: commands, summary: summary)
    }

    // MARK: Origin

    mutating func alignOrigin() throws {
        let offset: SIMD3<Double>
        switch options.originAlignment {
        case .keep: offset = .zero
        case .translate(let t): offset = t
        case .centreOnOrigin, .centreOnFloor:
            guard let b = DocumentBounds.sceneBounds(of: fragment) else { offset = .zero; break }
            let c = b.centre
            offset = options.originAlignment == .centreOnFloor ? SIMD3(-c.x, -c.y, -b.min.z) : SIMD3(-c.x, -c.y, 0)
        }
        summary.originOffset = offset
        guard offset != .zero else { return }
        let shift = StageTransform(translation: offset)
        for root in fragment.sceneRootIDs {
            try fragment.updateNode(root) { $0.transform = shift * $0.transform }
        }
    }

    // MARK: Names

    mutating func matchByName() {
        guard options.matchByName else { return }
        let docClasses = document.classes.sortedByID
        for c in fragment.classes.sortedByID where document.classes[c.id] == nil {
            if let match = docClasses.first(where: { $0.name == c.name }) { summary.classMapping[c.id] = match.id }
        }
        if case .sourceLayers = options.layerPlacement {
            for l in fragment.layers where document.layer(l.id) == nil {
                if let match = document.layers.first(where: { $0.name == l.name }) { summary.layerMapping[l.id] = match.id }
            }
        }
    }

    // MARK: Tables

    mutating func planTables() throws {
        var edit = DocumentTablesEdit()

        // Layers.
        layers = document.layers
        if case .sourceLayers = options.layerPlacement {
            for l in fragment.layers where summary.layerMapping[l.id] == nil {
                if let i = layers.firstIndex(where: { $0.id == l.id }) {
                    var updated = l
                    if options.preserveUserState { updated.isVisible = layers[i].isVisible; updated.isLocked = layers[i].isLocked }
                    if updated != layers[i] { layers[i] = updated; summary.updatedLayers.append(l.id) }
                } else {
                    layers.append(l)
                    summary.addedLayers.append(l.id)
                }
            }
        }
        // The target layer: given, or found by name, or created if some scene node lands on it.
        switch options.layerPlacement {
        case .existingLayer(let id):
            targetLayerID = id
        case .sourceLayers, .newLayer:
            let name: String
            if case .newLayer(let n) = options.layerPlacement { name = n } else { name = command.sourceName }
            if options.matchByName, let match = layers.first(where: { $0.name == name }) {
                targetLayerID = match.id
            } else if fragment.sceneNodeIDs().contains(where: { id in
                fragment.node(id).map { sceneLayer(for: $0, existing: document.node(id)) == nil } ?? false
            }) {
                layers.append(DesignLayer(id: command.newLayerID, name: name))
                summary.addedLayers.append(command.newLayerID)
            }
        }
        if layers != document.layers { edit.layers = layers }
        resolvedElevations = Dictionary(layers.map { ($0.id, $0.elevation) }, uniquingKeysWith: { first, _ in first })

        // Classes (never the built-in None class).
        classes = document.classes
        for c in fragment.classes.sortedByID where summary.classMapping[c.id] == nil && c.id != StageClass.noneID {
            if let old = classes[c.id] {
                var updated = c
                if options.preserveUserState { updated.isVisible = old.isVisible }
                if updated != old { classes.upsert(updated); summary.updatedClasses.append(c.id) }
            } else {
                classes.upsert(c)
                summary.addedClasses.append(c.id)
            }
        }
        if summary.addedClasses.count + summary.updatedClasses.count > 0 { edit.classes = classes }

        // Plain ID tables: upsert.
        func merge<T: Identifiable & Sendable & Equatable>(_ current: IDTable<T>, _ incoming: IDTable<T>,
                                                            _ summary: inout MergeSummary) -> IDTable<T>? where T.ID: Comparable {
            var table = current
            var changed = false
            for element in incoming.sortedByID {
                if let old = table[element.id] {
                    if old != element { table.upsert(element); summary.updatedTableEntries += 1; changed = true }
                } else {
                    table.upsert(element); summary.addedTableEntries += 1; changed = true
                }
            }
            return changed ? table : nil
        }
        edit.materials = merge(document.materials, fragment.materials, &summary)
        edit.meshes = merge(document.meshes, fragment.meshes, &summary)
        edit.recordFormats = merge(document.recordFormats, fragment.recordFormats, &summary)
        edit.hangingPositions = merge(document.hangingPositions, fragment.hangingPositions, &summary)
        edit.fixtureTypes = merge(document.fixtureTypes, fragment.fixtureTypes, &summary)

        let foreign = document.foreignData.merging(fragment.foreignData) { _, new in new }
        if foreign != document.foreignData { edit.foreignData = foreign }

        if !edit.tables.isEmpty {
            commands.append(SetDocumentTablesCommand(edit, actionName: command.actionName))
        }
    }

    /// The layer a fragment scene node ends up on, or nil for the target layer.
    /// - `.sourceLayers`: the file's layer (after name mapping); if it has none, an updated node
    ///   keeps its current layer and a new one goes to the target.
    /// - `.newLayer` / `.existingLayer`: an updated node keeps its layer; a new one goes to the target.
    func sceneLayer(for source: StageNode, existing: StageNode?) -> LayerID? {
        if case .sourceLayers = options.layerPlacement, let resolved = resolvedSourceLayer(source.layerID) { return resolved }
        return existing?.layerID
    }

    /// For ``LayerPlacement/sourceLayers``: the document layer a fragment layer ID ends up as,
    /// or nil if there is none (the node then goes to the new layer).
    func resolvedSourceLayer(_ id: LayerID?) -> LayerID? {
        guard let id else { return nil }
        if let mapped = summary.layerMapping[id] { return mapped }
        if fragmentLayers[id] != nil || documentLayerIDs.contains(id) { return id }
        return nil
    }

    func elevation(of id: LayerID?) -> Double {
        guard let id else { return 0 }
        return resolvedElevations[id] ?? 0
    }

    // MARK: Symbols

    mutating func planSymbols() throws {
        let symbols = fragment.symbols.sortedByID
        for s in symbols {
            if let old = document.symbol(s.id) {
                if old.name != s.name || old.foreignData != s.foreignData {
                    commands.append(EditSymbolCommand(s.id, name: s.name, foreignData: s.foreignData, actionName: command.actionName))
                    summary.updatedSymbols.append(s.id)
                }
            } else {
                commands.append(AddSymbolCommand(SymbolDefinition(id: s.id, name: s.name, foreignData: s.foreignData),
                                                 actionName: command.actionName))
                summary.addedSymbols.append(s.id)
            }
        }
        for s in symbols {
            for root in s.rootNodeIDs { try planSubtree(root, parent: .symbol(s.id), inSymbol: true) }
        }
    }

    // MARK: Nodes

    /// `inSymbol`: the subtree is symbol content (passed down rather than looked up per node).
    mutating func planSubtree(_ id: NodeID, parent: NodeParent, inSymbol: Bool) throws {
        guard let source = fragment.node(id) else { return }
        let existing = document.node(id)

        var node = source
        // Class.
        node.classID = summary.classMapping[node.classID] ?? node.classID
        if classes[node.classID] == nil {
            node.classID = StageClass.noneID
            summary.nodesMovedToNoneClass += 1
        }
        // Layer.
        if inSymbol {
            // Symbol content takes the instance's layer; keep a valid reference or none.
            let l = resolvedSourceLayerForContent(node.layerID)
            node.layerID = l
        } else {
            node.layerID = sceneLayer(for: source, existing: existing) ?? targetLayerID
        }
        // A scene root keeps its world height when it changes layer (elevation differs).
        if parent == .scene {
            let sourceElevation = source.layerID.flatMap { fragmentLayers[$0]?.elevation } ?? 0
            let delta = sourceElevation - elevation(of: node.layerID)
            if delta != 0 { node.transform = StageTransform(translation: SIMD3(0, 0, delta)) * node.transform }
        }

        if let existing {
            if options.preserveUserState { node.isVisible = existing.isVisible; node.isLocked = existing.isLocked }
            let moves = existing.parent != parent
            let edits = !Self.sameOwnProperties(existing, node)
            if moves {
                commands.append(MoveNodeCommand(id, to: parent, actionName: command.actionName))
                summary.movedNodes.append(id)
            }
            if edits { commands.append(ReplaceNodeCommand(node, actionName: command.actionName)) }
            if moves || edits { summary.updatedNodes.append(id) } else { summary.unchangedNodes.append(id) }
        } else {
            commands.append(InsertNodeCommand(node, into: parent, actionName: command.actionName))
            summary.addedNodes.append(id)
        }

        for child in source.childIDs { try planSubtree(child, parent: .node(id), inSymbol: inSymbol) }
    }

    func resolvedSourceLayerForContent(_ id: LayerID?) -> LayerID? {
        guard case .sourceLayers = options.layerPlacement else { return nil }
        guard let id else { return nil }
        if let mapped = summary.layerMapping[id] { return mapped }
        return resolvedElevations[id] != nil ? id : nil
    }

    static func sameOwnProperties(_ a: StageNode, _ b: StageNode) -> Bool {
        a.name == b.name && a.kind == b.kind && a.transform == b.transform && a.layerID == b.layerID
            && a.classID == b.classID && a.isVisible == b.isVisible && a.isLocked == b.isLocked
            && a.attachmentPoint == b.attachmentPoint && a.records == b.records && a.foreignData == b.foreignData
    }
}
