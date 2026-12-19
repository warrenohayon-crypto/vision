import Foundation

/// One line per fixture: its IDs, type, mode, patch, position and focus (card P1-01), the
/// "instrument schedule" of Vectorworks and WYSIWYG.
///
/// Entries are sorted by fixture ID (numerically when the ID is a number), then unit number, then
/// scene order; fixtures without an ID come last, in scene order.
public struct FixtureSchedule: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: NodeID
        public var name: String
        /// The display ID (MVR `FixtureID`), else the numeric ID.
        public var fixtureID: String?
        public var fixtureIDNumeric: Int?
        public var unitNumber: Int?
        /// The GDTF type's manufacturer, else the catalog product's brand.
        public var manufacturer: String?
        /// The GDTF type name, else the catalog product's model.
        public var typeName: String?
        public var modeName: String?
        /// The first DMX break's address; nil when the fixture is not patched.
        public var universe: Int?
        public var address: Int?
        /// The other patched breaks (multi-break fixtures), in break order.
        public var additionalAddresses: [DMXAddress]
        /// The hanging position's name (MVR `Position`).
        public var position: String?
        public var layer: String?
        public var className: String?
        /// The focus point's name.
        public var focus: String?
        public var isVisible: Bool
    }

    public var entries: [Entry]

    public init(entries: [Entry] = []) { self.entries = entries }

    /// - Parameter selection: when given, only these nodes and their descendants.
    public init(document: StageDocument, selection: [NodeID]? = nil,
                options: EquipmentList.Options = EquipmentList.Options(), catalog: ProductCatalog = .bundled) {
        var entries: [Entry] = []
        for item in StageItems.items(in: document, selection: selection, catalog: catalog)
        where options.includeHidden || item.isVisible {
            guard case .fixture(let f) = item.node.kind else { continue }
            let node = item.node
            let type = f.gdtf.flatMap { document.fixtureTypes[$0.fixtureTypeID] }
            let patched = (f.patch?.addresses ?? []).filter { $0.isValid }.sorted { $0.dmxBreak < $1.dmxBreak }
            entries.append(Entry(
                id: node.id, name: node.name,
                fixtureID: f.fixtureID.flatMap { $0.isEmpty ? nil : $0 } ?? f.fixtureIDNumeric.map(String.init),
                fixtureIDNumeric: f.fixtureIDNumeric, unitNumber: f.unitNumber,
                manufacturer: type?.manufacturer ?? item.product?.brand,
                typeName: type?.name ?? item.product?.model,
                modeName: f.modeName,
                universe: patched.first?.universe, address: patched.first?.address,
                additionalAddresses: Array(patched.dropFirst()),
                position: f.hangingPositionID.flatMap { document.hangingPositions[$0]?.name },
                layer: node.layerID.flatMap { document.layer($0)?.name },
                className: document.classes[node.classID]?.name,
                focus: f.focusPointID.flatMap { document.node($0)?.name },
                isVisible: item.isVisible))
        }
        // Stable sort: scene order breaks ties.
        let order = entries.enumerated().map { (index: $0.offset, entry: $0.element) }
        self.entries = order.sorted { a, b in
            let ka = Self.sortKey(a.entry), kb = Self.sortKey(b.entry)
            if ka.hasID != kb.hasID { return ka.hasID }
            if ka.number != kb.number { return (ka.number ?? .max) < (kb.number ?? .max) }
            if ka.text != kb.text { return ka.text.localizedStandardCompare(kb.text) == .orderedAscending }
            if ka.unit != kb.unit { return (ka.unit ?? .max) < (kb.unit ?? .max) }
            return a.index < b.index
        }.map(\.entry)
    }

    private static func sortKey(_ e: Entry) -> (hasID: Bool, number: Int?, text: String, unit: Int?) {
        let text = e.fixtureID ?? ""
        return (e.fixtureID != nil, e.fixtureIDNumeric ?? Int(text), text, e.unitNumber)
    }
}
