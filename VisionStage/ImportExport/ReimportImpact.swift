//
//  ReimportImpact.swift
//  VisionStage
//
//  What a re-import would lose (card I-08b). Importing an MVR that VisionStage exported back into
//  the document it came from replaces each node with what MVR could carry: decks and stairs come
//  back as free geometry, trusses, supports and screens without their parameters, catalog
//  fixtures relinked to placeholder GDTF types (Interchange README, "MVR export (I-03)", scope
//  limits). This finds those nodes, so the review sheet can say so, and can keep the existing
//  objects of a kind as they are. UI-free; checked on the Mac by AppLogicTests.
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
            return p.parameters != q.parameters || p.catalogProductID != q.catalogProductID ? .parametricParameters : nil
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

// MARK: - French text

nonisolated extension ReimportImpact.Kind {
    /// What will happen to `n` existing objects, in plain French.
    func warning(_ n: Int) -> String {
        let many = n > 1
        switch self {
        case .parametricToGeometry:
            return many
                ? "\(n) objets paramétriques (praticables, escaliers, produits du catalogue…) deviendront de la géométrie libre : leurs paramètres seront perdus."
                : "1 objet paramétrique (praticable, escalier, produit du catalogue…) deviendra de la géométrie libre : ses paramètres seront perdus."
        case .parametricParameters:
            return many
                ? "\(n) structures, supports, écrans ou projecteurs vidéo perdront leurs paramètres (dimensions, charges, produit du catalogue)."
                : "1 structure, support, écran ou projecteur vidéo perdra ses paramètres (dimensions, charges, produit du catalogue)."
        case .fixtureRelinked:
            return many
                ? "\(n) appareils seront reliés à un autre type GDTF, souvent un type provisoire créé par l’export à la place du produit du catalogue."
                : "1 appareil sera relié à un autre type GDTF, souvent un type provisoire créé par l’export à la place du produit du catalogue."
        case .kindChanged:
            return many
                ? "\(n) objets changeront de nature (par exemple une lumière ou une annotation remplacée par de la géométrie)."
                : "1 objet changera de nature (par exemple une lumière ou une annotation remplacée par de la géométrie)."
        }
    }

    /// The label of the option that keeps those objects as they are.
    var skipLabel: String {
        switch self {
        case .parametricToGeometry: "Ne pas modifier les objets paramétriques existants"
        case .parametricParameters: "Ne pas modifier les structures, supports et écrans existants"
        case .fixtureRelinked: "Garder le type GDTF actuel des appareils existants"
        case .kindChanged: "Ne pas changer la nature des autres objets existants"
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
