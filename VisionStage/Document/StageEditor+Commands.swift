//
//  StageEditor+Commands.swift
//  VisionStage
//
//  The edits the control panel and the 3D view make, each one a VisionStageCore command (card
//  F-08). Action names are the French Undo/Redo menu titles. Foundation and VisionStageCore
//  only, so it can be checked on a Mac.
//

import Foundation
import simd
import VisionStageCore

extension StageEditor {
    // MARK: Node properties

    func rename(_ id: NodeID, to name: String) {
        guard document.node(id)?.name != name else { return }
        perform(SetNodeValuesCommand(.name, name, of: [id], actionName: String(localized: "Rename")))
    }

    func setVisible(_ id: NodeID, _ visible: Bool) {
        perform(SetNodeValuesCommand(.isVisible, visible, of: [id], actionName: visible ? String(localized: "Activate") : String(localized: "Deactivate")))
    }

    func setLocked(_ id: NodeID, _ locked: Bool) {
        perform(SetNodeValuesCommand(.isLocked, locked, of: [id], actionName: locked ? String(localized: "Lock") : String(localized: "Unlock")))
    }

    func setLayer(_ id: NodeID, _ layerID: LayerID) {
        perform(SetLayerCommand(layerID, of: [id], actionName: String(localized: "Change Layer")))
    }

    func setClass(_ id: NodeID, _ classID: ClassID) {
        perform(SetNodeValuesCommand.setClass(classID, of: [id], actionName: String(localized: "Change Class")))
    }

    func setTransform(_ id: NodeID, _ transform: StageTransform, actionName: String = String(localized: "Move")) {
        guard document.node(id)?.transform != transform else { return }
        perform(SetTransformsCommand.setTransform(transform, of: id, actionName: actionName))
    }

    func setParameter(_ id: NodeID, _ key: String, _ value: PropertyValue?, actionName: String) {
        perform(SetNodeValuesCommand.setParameter(key, to: value, of: [id], actionName: actionName))
    }

    /// Edits a fixture's data (patch, fixture ID …) as one step. Ignored for other kinds.
    func editFixture(_ id: NodeID, actionName: String = String(localized: "Edit Patch"), _ body: @escaping @Sendable (inout FixtureData) -> Void) {
        guard document.node(id)?.kind.fixture != nil else { return }
        perform(EditNodeCommand(id, actionName: actionName) { node in
            guard case .fixture(var f) = node.kind else { return }
            body(&f)
            node.kind = .fixture(f)
        })
    }

    func delete(_ id: NodeID) {
        perform(DeleteNodesCommand([id], actionName: String(localized: "Delete")))
    }

    // MARK: Mounting (hung or standing)

    enum Mounting: String, CaseIterable, Identifiable {
        case hung, standing
        var id: String { rawValue }

        /// User-facing name, localized (P3-01).
        var displayName: String {
            switch self {
            case .hung: return String(localized: "Flown", comment: "Mounting: hung from truss or a rigging point.")
            case .standing: return String(localized: "Ground-Supported", comment: "Mounting: standing on the floor or a deck.")
            }
        }
    }

    /// How the node is mounted, for the nodes where it can change: a hangable light fixture
    /// (turned upside down when standing, F-07) or a parametric product (its `hung` parameter).
    func mounting(of id: NodeID) -> Mounting? {
        guard let node = document.node(id) else { return nil }
        switch node.kind {
        case .fixture(let f):
            let shape = f.catalogProductID.flatMap { ProductCatalog.bundled.product(id: $0) }?.shape
            guard shape.map({ CatalogProduct.hangableFixtureShapes.contains($0) }) ?? true else { return nil }
            return TransformEditing.isUpsideDown(node.transform) ? .standing : .hung
        case .parametric(let p):
            return (p.parameters["hung"]?.boolValue ?? false) ? .hung : .standing
        default:
            return nil
        }
    }

    func setMounting(_ id: NodeID, _ mounting: Mounting) {
        guard let node = document.node(id), self.mounting(of: id) != mounting else { return }
        switch node.kind {
        case .fixture:
            setTransform(id, TransformEditing.withUpsideDown(node.transform, mounting == .standing), actionName: String(localized: "Mounting"))
        case .parametric:
            setParameter(id, "hung", mounting == .hung ? .bool(true) : nil, actionName: String(localized: "Mounting"))
        default:
            break
        }
    }

    // MARK: Locking (3D drags)

    /// Locked nodes can be selected but not dragged (P0-06/P0-09): the node, one of its
    /// ancestors, or the layer of any of them is locked. The renderer ignores locks, so the app
    /// checks this before a drag. Reads the live document (`store.document`).
    func isMoveLocked(_ id: NodeID) -> Bool {
        let doc = store.document
        for nid in [id] + doc.ancestorIDs(of: id) {
            guard let node = doc.node(nid) else { continue }
            if node.isLocked { return true }
            if let layerID = node.layerID, doc.layer(layerID)?.isLocked == true { return true }
        }
        return false
    }

    // MARK: Layers and classes

    func setLayerVisible(_ id: LayerID, _ visible: Bool) {
        guard let command = try? SetDocumentTablesCommand.editLayer(id, in: document, actionName: visible ? String(localized: "Show Layer") : String(localized: "Hide Layer"), { $0.isVisible = visible }) else { return }
        perform(command)
    }

    func setClassVisible(_ id: ClassID, _ visible: Bool) {
        guard let command = try? SetDocumentTablesCommand.editClass(id, in: document, actionName: visible ? String(localized: "Show Class") : String(localized: "Hide Class"), { $0.isVisible = visible }) else { return }
        perform(command)
    }

    // MARK: Adding

    /// Adds a catalog product at a sensible default spot for its category (the Phase 0
    /// `addProduct` positions), on the first layer, and selects it.
    func addProduct(_ product: CatalogProduct, quantity: Int? = nil) {
        let doc = document
        let sameKind = doc.sceneNodeIDs().filter { id in
            doc.node(id).flatMap(StageTotals.productID(of:)).flatMap { ProductCatalog.bundled.product(id: $0) }?.category == product.category
        }.count
        let p = Self.defaultPosition(for: product, sameKindCount: sameKind)
        insertOnFirstLayer(actionName: String(localized: "Add \(product.model)")) { layerID in
            product.makePlacedNode(position: p, quantity: quantity ?? (product.shape == .lineArrayBox ? 8 : 1), layerID: layerID)
        }
    }

    /// Adds a generic element (a box without a product), as the Phase 0 "custom element" did.
    func addCustomElement(named name: String) {
        insertOnFirstLayer(actionName: String(localized: "Add \(name)")) { layerID in
            StageNode(name: name, kind: .parametric(ParametricObject(typeID: .product)),
                      transform: StageTransform(translation: SIMD3(0, 3, 0)), layerID: layerID)
        }
    }

    private func insertOnFirstLayer(actionName: String, _ makeNode: (LayerID) -> StageNode) {
        var commands: [any DocumentCommand] = []
        let layerID: LayerID
        if let first = document.layers.first {
            layerID = first.id
        } else {
            let layer = DesignLayer(name: Self.defaultLayerName)
            layerID = layer.id
            commands.append(SetDocumentTablesCommand(DocumentTablesEdit(layers: [layer]), actionName: actionName))
        }
        let node = makeNode(layerID)
        commands.append(InsertNodeCommand(node, actionName: actionName))
        if perform(commands.count == 1 ? commands[0] : CompositeCommand(actionName, commands)) {
            selectedID = node.id
        }
    }

    /// The name of a new document's first layer, in the UI language (written into the document).
    nonisolated static var defaultLayerName: String { String(localized: "Layer 1") }

    /// The Phase 0 default spot per category (x right, y up, −z upstage), in model space (Z up).
    static func defaultPosition(for product: CatalogProduct, sameKindCount: Int) -> SIMD3<Double> {
        let spread = Double(sameKindCount % 7 - 3)            // −3 … 3 m, so new items don't overlap
        let p: SIMD3<Double>
        switch product.category {
        case .staging:  p = [0, 0, -8]
        case .truss:    p = [.roofSystem, .mobileStage, .trussTower, .basePlate].contains(product.shape) ? [0, 0, -8] : [0, 7, -6]
        case .lighting: p = product.shape == .followspot || product.shape == .hazer ? [spread, 0, 6] : [spread * 1.5, 7, -6]
        case .audio:
            switch product.shape {
            case .lineArrayBox: p = [spread < 0 ? -7.8 : 7.8, 8.4, -2.6]
            case .subwoofer:    p = [0, 0, -2.4]
            default:            p = [spread, 0, -3]
            }
        case .video:    p = product.shape == .ledPanel || product.shape == .projectionScreen ? [0, 0, -12] : [spread, 0, 5]
        case .rigging:  p = [spread, 7.5, -6]
        case .control:  p = [spread, 0, 7]
        default:        p = [spread, 0, -4]
        }
        return SIMD3(p.x, -p.z, p.y)
    }
}

// MARK: - Event information

/// The overview's event details (P0 "Infos événement"). The title and notes are the document's
/// `info`; venue, date and capacity have no field in `StageDocument` yet, so they are kept in the
/// document's `foreignData` under `visionstage.event.*` keys.
nonisolated struct EventInfo: Equatable {
    var name: String
    var date: Date?
    var venue: String
    var capacity: Int
    var notes: String

    static let venueKey = "visionstage.event.venue"
    static let dateKey = "visionstage.event.date"
    static let capacityKey = "visionstage.event.capacity"

    init(document doc: StageDocument) {
        name = doc.info.title
        notes = doc.info.notes
        venue = doc.foreignData[Self.venueKey] ?? ""
        capacity = doc.foreignData[Self.capacityKey].flatMap(Int.init) ?? 0
        date = doc.foreignData[Self.dateKey].flatMap { try? Date($0, strategy: .iso8601) }
    }

    /// The table edit that stores this event in `doc`.
    func edit(of doc: StageDocument) -> DocumentTablesEdit {
        var info = doc.info
        info.title = name
        info.notes = notes
        var foreign = doc.foreignData
        foreign[Self.venueKey] = venue.isEmpty ? nil : venue
        foreign[Self.capacityKey] = capacity > 0 ? String(capacity) : nil
        foreign[Self.dateKey] = date.map { $0.formatted(.iso8601) }
        return DocumentTablesEdit(info: info, foreignData: foreign)
    }
}

extension StageEditor {
    func setEventInfo(_ event: EventInfo) {
        guard event != EventInfo(document: document) else { return }
        perform(SetDocumentTablesCommand(event.edit(of: document), actionName: String(localized: "Event Info")))
    }
}
