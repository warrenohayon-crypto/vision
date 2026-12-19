import Foundation

/// New values for some of the document-level tables; nil fields are left alone.
public struct DocumentTablesEdit: Sendable, Equatable {
    public var info: DocumentInfo?
    public var units: DocumentUnits?
    public var layers: [DesignLayer]?
    public var classes: IDTable<StageClass>?
    public var materials: IDTable<StageMaterial>?
    public var meshes: IDTable<StageMesh>?
    public var recordFormats: IDTable<RecordFormat>?
    public var hangingPositions: IDTable<HangingPosition>?
    public var fixtureTypes: IDTable<GDTFFixtureType>?
    public var foreignData: [String: String]?
    /// Looks and cue list: `.some(nil)` removes them, nil leaves them alone.
    public var lighting: LightingProgram??
    /// The presentation views and options (P3-02). An empty setup is stored as nil.
    public var presentation: PresentationSetup?
    /// The sheets (D3-01). An empty set is stored as nil.
    public var sheets: SheetSet?

    public init(info: DocumentInfo? = nil, units: DocumentUnits? = nil, layers: [DesignLayer]? = nil,
                classes: IDTable<StageClass>? = nil, materials: IDTable<StageMaterial>? = nil, meshes: IDTable<StageMesh>? = nil,
                recordFormats: IDTable<RecordFormat>? = nil, hangingPositions: IDTable<HangingPosition>? = nil,
                fixtureTypes: IDTable<GDTFFixtureType>? = nil, foreignData: [String: String]? = nil,
                lighting: LightingProgram?? = nil,
                presentation: PresentationSetup? = nil, sheets: SheetSet? = nil) {
        self.info = info; self.units = units; self.layers = layers; self.classes = classes; self.materials = materials
        self.meshes = meshes; self.recordFormats = recordFormats; self.hangingPositions = hangingPositions
        self.fixtureTypes = fixtureTypes; self.foreignData = foreignData; self.lighting = lighting
        self.presentation = presentation
        self.sheets = sheets
    }

    /// Which tables this edit sets.
    public var tables: DocumentTables {
        var t: DocumentTables = []
        if info != nil { t.insert(.info) }
        if units != nil { t.insert(.units) }
        if layers != nil { t.insert(.layers) }
        if classes != nil { t.insert(.classes) }
        if materials != nil { t.insert(.materials) }
        if meshes != nil { t.insert(.meshes) }
        if recordFormats != nil { t.insert(.recordFormats) }
        if hangingPositions != nil { t.insert(.hangingPositions) }
        if fixtureTypes != nil { t.insert(.fixtureTypes) }
        if foreignData != nil { t.insert(.foreignData) }
        if lighting != nil { t.insert(.lighting) }
        if presentation != nil { t.insert(.presentation) }
        if sheets != nil { t.insert(.sheets) }
        return t
    }

    /// This edit followed by `next` (fields set by `next` win).
    public func then(_ next: DocumentTablesEdit) -> DocumentTablesEdit {
        DocumentTablesEdit(info: next.info ?? info, units: next.units ?? units, layers: next.layers ?? layers,
                           classes: next.classes ?? classes, materials: next.materials ?? materials, meshes: next.meshes ?? meshes,
                           recordFormats: next.recordFormats ?? recordFormats,
                           hangingPositions: next.hangingPositions ?? hangingPositions,
                           fixtureTypes: next.fixtureTypes ?? fixtureTypes, foreignData: next.foreignData ?? foreignData,
                           lighting: next.lighting ?? lighting,
                           presentation: next.presentation ?? presentation,
                           sheets: next.sheets ?? sheets)
    }
}

/// Replaces document-level tables (layers, classes, materials, info …). The inverse holds the old
/// values of exactly the tables that were set. References from nodes are not touched: removing a
/// layer or class that nodes use leaves them dangling, which `validate()` reports, so the UI
/// should move those nodes first (in the same ``CompositeCommand``).
public struct SetDocumentTablesCommand: CoalescibleCommand {
    public var edit: DocumentTablesEdit
    public var actionName: String

    public init(_ edit: DocumentTablesEdit, actionName: String) {
        self.edit = edit; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        var old = DocumentTablesEdit()
        if let v = edit.info { old.info = document.info; document.info = v }
        if let v = edit.units { old.units = document.units; document.units = v }
        if let v = edit.layers { old.layers = document.layers; document.layers = v }
        if let v = edit.classes { old.classes = document.classes; document.classes = v }
        if let v = edit.materials { old.materials = document.materials; document.materials = v }
        if let v = edit.meshes { old.meshes = document.meshes; document.meshes = v }
        if let v = edit.recordFormats { old.recordFormats = document.recordFormats; document.recordFormats = v }
        if let v = edit.hangingPositions { old.hangingPositions = document.hangingPositions; document.hangingPositions = v }
        if let v = edit.fixtureTypes { old.fixtureTypes = document.fixtureTypes; document.fixtureTypes = v }
        if let v = edit.foreignData { old.foreignData = document.foreignData; document.foreignData = v }
        if let v = edit.lighting { old.lighting = .some(document.lighting); document.lighting = v }
        if let v = edit.presentation {
            old.presentation = document.presentationSetup
            document.presentation = v.isEmpty ? nil : v
        }
        if let v = edit.sheets {
            old.sheets = document.sheetSet
            document.sheets = v.isEmpty ? nil : v
        }
        return AppliedCommand(inverse: SetDocumentTablesCommand(old, actionName: actionName), change: DocumentChange(tables: edit.tables))
    }

    public func coalesced(with next: any DocumentCommand) -> (any DocumentCommand)? {
        guard let next = next as? SetDocumentTablesCommand else { return nil }
        return SetDocumentTablesCommand(edit.then(next.edit), actionName: actionName)
    }
}

extension SetDocumentTablesCommand {
    /// Edits one layer in place (rename, visibility, elevation …). Throws if the layer is unknown.
    public static func editLayer(_ id: LayerID, in document: StageDocument, actionName: String = "Edit Layer",
                                 _ body: (inout DesignLayer) -> Void) throws -> Self {
        var layers = document.layers
        guard let i = layers.firstIndex(where: { $0.id == id }) else { throw CommandError.unknownLayer(id) }
        body(&layers[i])
        layers[i].id = id
        return Self(DocumentTablesEdit(layers: layers), actionName: actionName)
    }

    /// Edits one class in place. Throws if the class is unknown.
    public static func editClass(_ id: ClassID, in document: StageDocument, actionName: String = "Edit Class",
                                 _ body: (inout StageClass) -> Void) throws -> Self {
        guard var cls = document.classes[id] else { throw CommandError.unknownClass(id) }
        body(&cls)
        cls.id = id
        var classes = document.classes
        classes.upsert(cls)
        return Self(DocumentTablesEdit(classes: classes), actionName: actionName)
    }
}

// MARK: - Symbols

/// Adds an empty symbol definition; add its content with ``InsertNodeCommand`` into `.symbol(id)`.
public struct AddSymbolCommand: DocumentCommand {
    public var definition: SymbolDefinition
    public var actionName: String

    public init(_ definition: SymbolDefinition, actionName: String = "Add Symbol") {
        self.definition = definition; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        try document.addSymbol(definition)
        return AppliedCommand(inverse: RemoveSymbolCommand(definition.id, actionName: actionName), change: DocumentChange(tables: .symbols))
    }
}

/// Removes a symbol definition and its content. Fails while anything else still places it.
public struct RemoveSymbolCommand: DocumentCommand {
    public var symbolID: SymbolID
    public var actionName: String

    public init(_ symbolID: SymbolID, actionName: String = "Delete Symbol") {
        self.symbolID = symbolID; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        let removed = try document.removeSymbol(symbolID)
        let ids = Set(removed.content.flatMap { $0.nodes.map(\.id) })
        return AppliedCommand(inverse: RestoreSymbolCommand(removed, actionName: actionName),
                              change: DocumentChange(removed: ids, tables: .symbols))
    }
}

/// Puts back a symbol returned by `StageDocument.removeSymbol`.
public struct RestoreSymbolCommand: DocumentCommand {
    public var removed: RemovedSymbol
    public var actionName: String

    public init(_ removed: RemovedSymbol, actionName: String = "Add Symbol") {
        self.removed = removed; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        try document.restoreSymbol(removed)
        let ids = Set(removed.content.flatMap { $0.nodes.map(\.id) })
        return AppliedCommand(inverse: RemoveSymbolCommand(removed.definition.id, actionName: actionName),
                              change: DocumentChange(added: ids, tables: .symbols))
    }
}

/// Renames a symbol or edits its foreign data.
public struct EditSymbolCommand: DocumentCommand {
    public var symbolID: SymbolID
    public var name: String
    public var foreignData: [String: String]
    public var actionName: String

    public init(_ symbolID: SymbolID, name: String, foreignData: [String: String], actionName: String = "Edit Symbol") {
        self.symbolID = symbolID; self.name = name; self.foreignData = foreignData; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard let old = document.symbol(symbolID) else { throw DocumentError.unknownSymbol(symbolID) }
        try document.updateSymbol(symbolID) { $0.name = name; $0.foreignData = foreignData }
        return AppliedCommand(inverse: EditSymbolCommand(symbolID, name: old.name, foreignData: old.foreignData, actionName: actionName),
                              change: DocumentChange(tables: .symbols))
    }
}
