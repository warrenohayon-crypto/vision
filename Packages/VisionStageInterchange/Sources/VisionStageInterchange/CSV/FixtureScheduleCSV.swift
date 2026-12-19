import Foundation
import VisionStageCore

/// The fixture schedule as CSV (card P1-01): one row per fixture, in ``FixtureSchedule`` order.
public enum FixtureScheduleCSV {
    /// The columns, in file order.
    public enum Column: String, CaseIterable, Sendable {
        case fixtureID, unitNumber, name, manufacturer, type, mode, universe, address, otherBreaks
        case position, layer, className, focus
    }

    /// The headers, in one table so they can be translated (English until the app localises them).
    public struct Strings: Sendable {
        public var headers: [Column: String]

        public static let english = Strings(headers: [
            .fixtureID: "Fixture ID", .unitNumber: "Unit", .name: "Name", .manufacturer: "Manufacturer",
            .type: "Type", .mode: "Mode", .universe: "Universe", .address: "Address",
            .otherBreaks: "Other DMX breaks", .position: "Position", .layer: "Layer", .className: "Class",
            .focus: "Focus",
        ])
    }

    public static func write(_ schedule: FixtureSchedule, strings: Strings = .english) -> CSVWriter {
        var csv = CSVWriter()
        csv.append(Column.allCases.map { strings.headers[$0] ?? $0.rawValue })
        for e in schedule.entries {
            let values: [Column: CSVWriter.Field] = [
                .fixtureID: .text(e.fixtureID), .unitNumber: .int(e.unitNumber), .name: .text(e.name),
                .manufacturer: .text(e.manufacturer), .type: .text(e.typeName), .mode: .text(e.modeName),
                .universe: .int(e.universe), .address: .int(e.address),
                // "universe.address" per break, e.g. "2.1 3.1" (the usual console notation).
                .otherBreaks: .text(e.additionalAddresses.isEmpty ? nil
                    : e.additionalAddresses.map { "\($0.universe).\($0.address)" }.joined(separator: " ")),
                .position: .text(e.position), .layer: .text(e.layer), .className: .text(e.className),
                .focus: .text(e.focus),
            ]
            csv.append(Column.allCases.map { values[$0] ?? .empty })
        }
        return csv
    }
}
