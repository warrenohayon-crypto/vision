//
//  ReimportImpact.swift
//  VisionStage
//
//  What a re-import would lose (card I-08b). Importing an MVR back into the document it came from
//  replaces each node with what the file carries. Since PERF-02 an MVR that VisionStage exported
//  carries the parameters of its parametric objects (decks, stairs, trusses, supports, screens …)
//  in VisionStage's own UserData block, and the importer restores them, so those objects no longer
//  count as lost. They still do when the file has no such block (written by another application or
//  an older VisionStage) or another application changed the object's geometry: decks and stairs
//  then come back as free geometry, trusses, supports and screens without their parameters.
//  Catalog fixtures still come back relinked to placeholder GDTF types (Interchange README, "MVR
//  export (I-03)", scope limits). This finds those nodes, so the review sheet can say so, and can
//  keep the existing objects of a kind as they are. UI-free; checked on the Mac by AppLogicTests.
//

import Foundation
import VisionStageCore
import VisionStageInterchange

nonisolated struct ReimportImpact: Sendable, Equatable {
    /// A kind of loss. Each one can be skipped: the existing nodes of that kind keep what they are.
    enum Kind: String, Sendable, Hashable, CaseIterable, Identifiable {
        /// A parametric object (deck, stairs, catalog product …) that comes back as free geometry.
        case parametricToGeometry
        /// A parametric object (truss, support, video screen, projector) that keeps its kind but
        /// loses its parameters or catalog product.
        case parametricParameters
        /// A fixture linked to another GDTF type (a placeholder when the file had no GDTF bytes).
        case fixtureRelinked
        /// Any other node whose kind changes (a light or annotation turned into geometry …).
        case kindChanged

        var id: String { rawValue }
    }

    /// The existing nodes the import would change that way, by kind, sorted by ID.
    var nodes: [Kind: [NodeID]] = [:]

    var isEmpty: Bool { nodes.values.allSatisfy(\.isEmpty) }

    func count(_ kind: Kind) -> Int { nodes[kind]?.count ?? 0 }

    /// The kinds with at least one node, in a fixed order.
    var kinds: [Kind] { Kind.allCases.filter { count($0) > 0 } }

    /// Compares every fragment node that already exists in `document` with the document's node.
    init(document: StageDocument, fragment: StageDocument) {
        for incoming in fragment.nodes.sortedByID {
            guard let existing = document.node(incoming.id), let kind = Self.loss(from: existing.kind, to: incoming.kind) else {
                continue
            }
            nodes[kind, default: []].append(incoming.id)
        }
    }

    init() {}

    static func loss(from old: NodeKind, to new: NodeKind) -> Kind? {
        switch (old, new) {
        case let (.parametric(p), .parametric(q)):
            // A loss is a parameter or catalog product the file does not carry. Parameters the file
            // does carry (restored from VisionStage's UserData, PERF-02) but with other values are an
            // ordinary update from the file, like a moved object.
            let missing = p.parameters.keys.contains { q.parameters[$0] == nil }
            let catalogLost = p.catalogProductID != nil && q.catalogProductID == nil
            return missing || catalogLost || p.typeID != q.typeID ? .parametricParameters : nil
        case (.parametric, .geometry):
            return .parametricToGeometry
        case let (.fixture(f), .fixture(g)):
            return f.gdtf != g.gdtf ? .fixtureRelinked : nil
        default:
            return old.tag == new.tag ? nil : .kindChanged
        }
    }

    /// Gives the fragment's nodes of the `skipped` kinds back what the document has, so the merge
    /// does not lose it (it still applies the file's name, position and layer):
    /// - parametric objects and changed kinds get the document's kind back, parameters included;
    /// - fixtures keep the file's patch, mode, IDs and focus, and only get their GDTF type (and
    ///   catalog product) back.
    /// Fixture types, meshes and materials the fragment then no longer uses, and that the document
    /// does not have, are dropped (the fixture types with their GDTF files): the box meshes and
    /// placeholder types an MVR export made for the objects kept do not pile up in the document.
    func keepExisting(_ skipped: Set<Kind>, in fragment: inout StageDocument, gdtfFiles: inout [String: Data],
                      document: StageDocument) throws {
        guard skipped.contains(where: { count($0) > 0 }) else { return }
        for kind in skipped {
            for id in nodes[kind] ?? [] {
                guard let existing = document.node(id) else { continue }
                try fragment.updateNode(id) { node in
                    if kind == .fixtureRelinked, case .fixture(let old) = existing.kind, case .fixture(var new) = node.kind {
                        new.gdtf = old.gdtf
                        if old.catalogProductID != nil { new.catalogProductID = old.catalogProductID }
                        node.kind = .fixture(new)
                    } else {
                        node.kind = existing.kind
                    }
                }
            }
        }
        var used = Set<FixtureTypeID>()
        for node in fragment.nodes.values {
            switch node.kind {
            case .fixture(let f): if let id = f.gdtf?.fixtureTypeID { used.insert(id) }
            case .parametric(let p): if let id = p.gdtf?.fixtureTypeID { used.insert(id) }
            default: break
            }
        }
        for type in fragment.fixtureTypes.sortedByID where !used.contains(type.id) && document.fixtureTypes[type.id] == nil {
            fragment.fixtureTypes.remove(type.id)
            if !fragment.fixtureTypes.values.contains(where: { $0.fileName == type.fileName }) {
                gdtfFiles[type.fileName] = nil
            }
        }
        let (meshes, materials) = Self.meshAndMaterialReferences(of: fragment)
        for mesh in fragment.meshes.sortedByID where !meshes.contains(mesh.id) && document.meshes[mesh.id] == nil {
            fragment.meshes.remove(mesh.id)
        }
        for material in fragment.materials.sortedByID where !materials.contains(material.id) && document.materials[material.id] == nil {
            fragment.materials.remove(material.id)
        }
    }

    /// The meshes and materials `document`'s nodes (symbol content included), classes and fixture
    /// type models refer to.
    static func meshAndMaterialReferences(of document: StageDocument) -> (meshes: Set<MeshID>, materials: Set<MaterialID>) {
        var meshes = Set<MeshID>(), materials = Set<MaterialID>()
        func visit(_ items: [GeometryItem]) {
            for item in items {
                guard case .mesh(let ref) = item.source else { continue }
                meshes.insert(ref.meshID)
                materials.formUnion(ref.materials.compactMap { $0 })
            }
        }
        for node in document.nodes.values {
            switch node.kind {
            case .geometry(let g): visit(g.items)
            case .parametric(let p): visit(p.importedGeometry)
            case .fixture(let f): visit(f.geometry)
            default: break
            }
        }
        for type in document.fixtureTypes.values {
            for model in type.details?.models ?? [] { if let id = model.meshID { meshes.insert(id) } }
        }
        for c in document.classes.values { if let id = c.materialID { materials.insert(id) } }
        return (meshes, materials)
    }
}

// MARK: - Text (localized, P3-01)

nonisolated extension ReimportImpact.Kind {
    /// What will happen to `n` existing objects, in plain words (plural variations in the catalog).
    func warning(_ n: Int) -> String {
        switch self {
        case .parametricToGeometry:
            String(localized: "\(n) parametric objects (decks, stairs, catalog products…) will become free geometry: their parameters will be lost.")
        case .parametricParameters:
            String(localized: "\(n) trusses, supports, video screens or projectors will lose their parameters (dimensions, loads, catalog product).")
        case .fixtureRelinked:
            String(localized: "\(n) fixtures will be linked to another GDTF type, often a placeholder type the export created in place of the catalog product.")
        case .kindChanged:
            String(localized: "\(n) objects will change kind (for example a light or an annotation replaced by geometry).")
        }
    }

    /// The label of the option that keeps those objects as they are.
    var skipLabel: String {
        switch self {
        case .parametricToGeometry: String(localized: "Don’t change existing parametric objects")
        case .parametricParameters: String(localized: "Don’t change existing trusses, supports and screens")
        case .fixtureRelinked: String(localized: "Keep the current GDTF type of existing fixtures")
        case .kindChanged: String(localized: "Don’t change the kind of other existing objects")
        }
    }
}

// MARK: - Stored centring offset

/// The offset a centring option applied, stored in the document (`foreignData`) per file, format
/// and option (card I-08b). Re-importing a changed file with the same option reuses it, so the
/// objects land where the first import put them instead of being re-centred on the new bounds.
/// The key goes into the fragment's document-level `foreignData`, so the merge writes it in the
/// same undo step as the import.
nonisolated enum ImportOriginMemory {
    static let prefix = "visionstage.import.originOffset."

    static func key(origin: ImportSettings.Origin, formatID: String, fileName: String) -> String {
        "\(prefix)\(origin.rawValue).\(formatID).\(fileName)"
    }

    /// Exact text: Swift prints the shortest decimal that reads back as the same `Double`.
    static func encode(_ offset: SIMD3<Double>) -> String {
        "\(offset.x) \(offset.y) \(offset.z)"
    }

    static func decode(_ text: String?) -> SIMD3<Double>? {
        guard let parts = text?.split(separator: " "), parts.count == 3 else { return nil }
        let values = parts.compactMap { Double($0) }
        guard values.count == 3, values.allSatisfy(\.isFinite) else { return nil }
        return SIMD3(values[0], values[1], values[2])
    }

    /// The offset stored in `document` for this file and option, if any.
    static func stored(in document: StageDocument, origin: ImportSettings.Origin, formatID: String, fileName: String) -> SIMD3<Double>? {
        decode(document.foreignData[key(origin: origin, formatID: formatID, fileName: fileName)])
    }

    /// What ``OriginAlignment/centreOnOrigin`` and ``OriginAlignment/centreOnFloor`` would move
    /// `fragment` by (the same rule as the merge).
    static func centringOffset(of fragment: StageDocument, onFloor: Bool) -> SIMD3<Double> {
        guard let b = DocumentBounds.sceneBounds(of: fragment) else { return .zero }
        let c = b.centre
        return onFloor ? SIMD3(-c.x, -c.y, -b.min.z) : SIMD3(-c.x, -c.y, 0)
    }
}
