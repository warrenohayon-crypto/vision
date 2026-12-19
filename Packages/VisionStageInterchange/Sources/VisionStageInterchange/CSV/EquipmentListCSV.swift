import Foundation
import VisionStageCore

/// The equipment list as one CSV table (card P1-01).
///
/// One rectangular table, so a spreadsheet can filter and sort it: the first column names the
/// section (products, fixture types, truss, deck platforms and legs, uncatalogued, totals) and columns that do not apply to
/// a section stay empty. The fixture-type, truss and deck sections list items that are also in the
/// product or total rows (a deck's weight is in the totals), so only the "Total" rows add up the whole list. Unknown weights and powers are
/// empty cells, never 0, and the Notes column says when a figure is an estimate.
public enum EquipmentListCSV {
    /// The columns, in file order.
    public enum Column: String, CaseIterable, Sendable {
        case section, category, brand, model, mode, length, quantity, placements, flown, ground
        case unitWeight, totalWeight, unitPower, totalPower, notes
    }

    /// All the text the file contains besides the document's own names, in one table so it can be
    /// translated (headers stay English until the app localises them).
    public struct Strings: Sendable {
        public var headers: [Column: String]
        public var sections: [Section: String]
        public var categories: [CatalogCategory: String]
        public var kinds: [NodeKind.Tag: String]
        public var allItems: String
        public var flownItems: String
        public var groundItems: String
        public var noWeight: String
        public var unknownProduct: String
        /// "%d item(s) without weight data: weight totals are estimates."
        public var weightEstimate: String
        public var noPower: String
        /// "%d item(s) without power data (unknown or passive): power totals are estimates."
        public var powerEstimate: String
        /// Deck leg types (D1-01).
        public var legTypes: [DeckParameters.LegType: String]
        /// The system of a deck without one.
        public var genericDeck: String
        /// LED wall and line array rigging (D1-02).
        public var riggingKinds: [EquipmentList.ParametricRiggingRow.Kind: String] = [
            .ledHeaderBar: "LED header bar", .ledGroundBar: "LED ground-stack bar", .ledGroundBrace: "LED ground-stack brace",
            .lineArrayFrame: "Line array flying frame",
        ]
        /// "LED cabinet %@ mm" for a generic cabinet ("500 × 500").
        public var genericCabinet = "LED cabinet %@ mm"
        /// "Pitch %@ mm" (D1-02).
        public var pitch = "Pitch %@ mm"
        /// "Typical %d W (estimate)".
        public var typicalPower = "Typical %d W (estimate)"
        /// The note on estimated rigging weights.
        public var riggingEstimate = "Weight is an estimate"
        /// "Dispersion %@° (estimate)" for line-array boxes.
        public var dispersion = "Vertical dispersion %@° (estimate)"

        public enum Section: String, CaseIterable, Sendable {
            case product, fixtureType, truss, deckPlatform, deckLeg, ledCabinet, lineArrayBox, parametricRigging, uncatalogued, total
        }

        public static let english = Strings(
            headers: [
                .section: "Section", .category: "Category", .brand: "Brand", .model: "Model / Type", .mode: "Mode",
                .length: "Length (m)", .quantity: "Quantity", .placements: "Placements", .flown: "Flown",
                .ground: "Ground", .unitWeight: "Unit weight (kg)", .totalWeight: "Total weight (kg)",
                .unitPower: "Unit power (W)", .totalPower: "Total power (W)", .notes: "Notes",
            ],
            sections: [.product: "Product", .fixtureType: "Fixture type", .truss: "Truss",
                       .deckPlatform: "Deck platform", .deckLeg: "Deck leg", .ledCabinet: "LED cabinet", .lineArrayBox: "Line array box",
                       .parametricRigging: "Rigging", .uncatalogued: "Uncatalogued", .total: "Total"],
            categories: [.staging: "Staging", .lighting: "Lighting", .audio: "Audio", .video: "Video",
                         .truss: "Truss", .rigging: "Rigging", .sfx: "SFX", .control: "Control", .power: "Power",
                         .backline: "Backline", .venue: "Venue"],
            kinds: [.parametric: "Object", .fixture: "Fixture", .geometry: "Geometry",
                    .symbolInstance: "Symbol", .group: "Group", .lightSource: "Light source", .camera: "Camera",
                    .annotation: "Annotation", .focusPoint: "Focus point"],
            allItems: "All items", flownItems: "Flown", groundItems: "Ground",
            noWeight: "No weight data (estimate)", unknownProduct: "Unknown catalog product: %@",
            weightEstimate: "%d item(s) without weight data: weight totals are estimates.",
            noPower: "No power data (unknown or passive)",
            powerEstimate: "%d item(s) without power data (unknown or passive): power totals are estimates.",
            legTypes: [.round: "Round leg", .square: "Square leg", .telescopic: "Telescopic leg", .scaffold: "Scaffold leg"],
            genericDeck: "Generic")
    }

    /// The CSV text (without the byte-order mark; ``CSVWriter/data`` adds it).
    public static func write(_ list: EquipmentList, strings: Strings = .english) -> CSVWriter {
        var csv = CSVWriter()
        csv.append(Column.allCases.map { strings.headers[$0] ?? $0.rawValue })

        func row(_ section: Strings.Section, _ values: [Column: CSVWriter.Field]) {
            var values = values
            values[.section] = .text(strings.sections[section] ?? section.rawValue)
            csv.append(Column.allCases.map { values[$0] ?? .empty })
        }
        func counts(_ c: EquipmentList.Counts) -> [Column: CSVWriter.Field] {
            [.quantity: .int(c.quantity), .placements: .int(c.placements), .flown: .int(c.flown), .ground: .int(c.ground)]
        }

        for r in list.products {
            var v = counts(r.counts)
            v[.category] = .text(strings.categories[r.product.category] ?? r.product.category.rawValue)
            v[.brand] = .text(r.product.brand)
            v[.model] = .text(r.product.model)
            v[.unitWeight] = .decimal(r.unitWeight)
            v[.totalWeight] = .decimal(r.totalWeight)
            v[.unitPower] = .int(r.unitPower)
            v[.totalPower] = .int(r.totalPower)
            var notes: [String] = []
            if r.unitWeight == nil { notes.append(strings.noWeight) }
            if r.unitPower == nil { notes.append(strings.noPower) }
            v[.notes] = .text(notes.isEmpty ? nil : notes.joined(separator: "; "))
            row(.product, v)
        }
        for r in list.fixtureTypes {
            var v = counts(r.counts)
            v[.category] = .text(r.category.map { strings.categories[$0] ?? $0.rawValue })
            v[.brand] = .text(r.manufacturer.isEmpty ? nil : r.manufacturer)
            v[.model] = .text(r.typeName)
            v[.mode] = .text(r.modeName)
            row(.fixtureType, v)
        }
        for r in list.truss {
            var v = counts(r.counts)
            v[.category] = .text(r.product.map { strings.categories[$0.category] ?? $0.category.rawValue })
            if let p = r.product {
                v[.brand] = .text(p.brand)
                v[.model] = .text(p.model)
            } else {
                v[.model] = .text(r.typeName.isEmpty ? nil : r.typeName)
            }
            v[.length] = .decimal(r.length, fractionDigits: 3)
            row(.truss, v)
        }
        // Deck platforms by size and leg length, then legs by type and length (Length = leg length).
        for r in list.deckPieces {
            row(.deckPlatform, [.category: .text(strings.categories[.staging]), .brand: .text(r.system.isEmpty ? strings.genericDeck : r.system),
                                .model: .text(r.sizeLabel), .length: .decimal(Double(r.legCentimetres) / 100, fractionDigits: 2),
                                .quantity: .int(r.count)])
        }
        for r in list.deckLegs {
            row(.deckLeg, [.category: .text(strings.categories[.staging]), .brand: .text(r.system.isEmpty ? strings.genericDeck : r.system),
                           .model: .text(strings.legTypes[r.type] ?? r.type.rawValue),
                           .length: .decimal(Double(r.centimetres) / 100, fractionDigits: 2), .quantity: .int(r.count)])
        }
        // LED wall cabinets, line-array boxes and their rigging (D1-02).
        func number(_ v: Double) -> String {
            var t = String(format: "%.2f", v)
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
            return t
        }
        for r in list.ledCabinets {
            let c = r.cabinet
            var v: [Column: CSVWriter.Field] = [.category: .text(strings.categories[.video]), .quantity: .int(r.count)]
            if let p = r.product {
                v[.brand] = .text(p.brand); v[.model] = .text(p.model)
            } else {
                v[.brand] = .text(strings.genericDeck)
                v[.model] = .text(String(format: strings.genericCabinet, "\(Int((c.width * 1000).rounded())) × \(Int((c.height * 1000).rounded()))"))
            }
            v[.unitWeight] = .decimal(c.weight > 0 ? c.weight : nil)
            v[.totalWeight] = .decimal(c.weight > 0 ? r.totalWeight : nil)
            v[.unitPower] = .int(c.maxPower > 0 ? Int(c.maxPower.rounded()) : nil)
            v[.totalPower] = .int(c.maxPower > 0 ? Int(r.totalMaxPower.rounded()) : nil)
            v[.notes] = .text([String(format: strings.pitch, number(c.pitch)), String(format: strings.typicalPower, Int(r.totalTypicalPower.rounded()))]
                .joined(separator: "; "))
            row(.ledCabinet, v)
        }
        for r in list.lineArrayBoxes {
            let b = r.box
            var v: [Column: CSVWriter.Field] = [.category: .text(strings.categories[.audio]), .quantity: .int(r.count), .placements: .int(r.arrays),
                                                .flown: .int(r.count)]
            v[.brand] = .text(r.product?.brand); v[.model] = .text(r.product?.model ?? b.id)
            v[.unitWeight] = .decimal(b.weight > 0 ? b.weight : nil)
            v[.totalWeight] = .decimal(b.weight > 0 ? b.weight * Double(r.count) : nil)
            v[.unitPower] = .int(b.power > 0 ? Int(b.power.rounded()) : nil)
            v[.totalPower] = .int(b.power > 0 ? Int((b.power * Double(r.count)).rounded()) : nil)
            v[.notes] = .text(String(format: strings.dispersion, number(b.verticalDispersion)))
            row(.lineArrayBox, v)
        }
        for r in list.parametricRigging {
            var v: [Column: CSVWriter.Field] = [.category: .text(strings.categories[.rigging]), .quantity: .int(r.count)]
            if let p = r.product {
                v[.brand] = .text(p.brand); v[.model] = .text(p.model)
            } else {
                v[.model] = .text(strings.riggingKinds[r.kind] ?? r.kind.rawValue)
            }
            if r.lengthMillimetres > 0 { v[.length] = .decimal(Double(r.lengthMillimetres) / 1000, fractionDigits: 3) }
            v[.unitWeight] = .decimal(r.unitWeight > 0 ? r.unitWeight : nil)
            v[.totalWeight] = .decimal(r.unitWeight > 0 ? r.unitWeight * Double(r.count) : nil)
            if r.isEstimate { v[.notes] = .text(strings.riggingEstimate) }
            row(.parametricRigging, v)
        }
        for r in list.uncatalogued {
            var v = counts(r.counts)
            v[.category] = .text(strings.kinds[r.kind] ?? r.kind.rawValue)
            v[.model] = .text(r.name)
            var notes = [strings.noWeight, strings.noPower]
            if let id = r.unknownProductID { notes.insert(String(format: strings.unknownProduct, id), at: 0) }
            v[.notes] = .text(notes.joined(separator: "; "))
            row(.uncatalogued, v)
        }

        let t = list.totals
        let estimate: CSVWriter.Field = list.weightsAreEstimates
            ? .text(String(format: strings.weightEstimate, t.itemsWithoutWeight)) : .empty
        var allNotes: [String] = []
        if list.weightsAreEstimates { allNotes.append(String(format: strings.weightEstimate, t.itemsWithoutWeight)) }
        if t.itemsWithoutPower > 0 { allNotes.append(String(format: strings.powerEstimate, t.itemsWithoutPower)) }
        var all = counts(t.counts)
        all[.model] = .text(strings.allItems)
        all[.totalWeight] = .decimal(t.totalWeight)
        all[.totalPower] = .int(t.totalPower)
        all[.notes] = .text(allNotes.isEmpty ? nil : allNotes.joined(separator: " "))
        row(.total, all)
        row(.total, [.model: .text(strings.flownItems), .quantity: .int(t.counts.flown), .flown: .int(t.counts.flown),
                     .totalWeight: .decimal(t.flownWeight), .notes: estimate])
        row(.total, [.model: .text(strings.groundItems), .quantity: .int(t.counts.ground), .ground: .int(t.counts.ground),
                     .totalWeight: .decimal(t.groundWeight), .notes: estimate])
        return csv
    }
}
