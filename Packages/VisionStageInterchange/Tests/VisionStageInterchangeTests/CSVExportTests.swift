import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// A strict RFC 4180 reader for the tests: records of fields, CRLF line ends only.
private func parseCSV(_ text: String) throws -> [[String]] {
    var records: [[String]] = []
    var record: [String] = []
    var field = ""
    var inQuotes = false
    var chars = Array(text.unicodeScalars)[...]
    while let c = chars.popFirst() {
        if inQuotes {
            if c == "\"" {
                if chars.first == "\"" { chars.removeFirst(); field.unicodeScalars.append("\"") } else { inQuotes = false }
            } else {
                field.unicodeScalars.append(c)
            }
            continue
        }
        switch c {
        case "\"":
            #expect(field.isEmpty, "a quote inside an unquoted field")
            inQuotes = true
        case ",":
            record.append(field); field = ""
        case "\r":
            #expect(chars.popFirst() == "\n", "CR without LF outside quotes")
            record.append(field); field = ""
            records.append(record); record = []
        case "\n":
            Issue.record("bare LF outside quotes")
        default:
            field.unicodeScalars.append(c)
        }
    }
    #expect(!inQuotes, "unterminated quoted field")
    #expect(record.isEmpty && field.isEmpty, "the last record must end with CRLF")
    return records
}

/// The file's text after checking and removing the byte-order mark.
private func text(of data: Data) throws -> String {
    #expect(Array(data.prefix(3)) == CSVWriter.byteOrderMark)
    return try #require(String(data: data.dropFirst(3), encoding: .utf8))
}

@Suite("CSV writer (P1-01)")
struct CSVWriterTests {
    @Test func escapesQuotesCommasNewlinesAndKeepsAccents() throws {
        var csv = CSVWriter()
        let tricky = ["plain", "a,b", "say \"hi\"", "two\nlines", "cr\r\nlf", "Régie façade — Été", " padded ", "", "naïve"]
        csv.append(tricky)
        #expect(csv.string == "plain,\"a,b\",\"say \"\"hi\"\"\",\"two\nlines\",\"cr\r\nlf\",Régie façade — Été,\" padded \",,naïve\r\n")
        let data = csv.data
        #expect(try parseCSV(try text(of: data)) == [tricky])
        // Accents are UTF-8, after the BOM.
        #expect(data.dropFirst(3).starts(with: Data("plain".utf8)))
        #expect(String(decoding: data, as: UTF8.self).contains("Régie"))
    }

    @Test func numbersUseAPointWhateverTheLocale() {
        #expect(CSVWriter.number(1234.5) == "1234.5")
        #expect(CSVWriter.number(12) == "12")
        #expect(CSVWriter.number(0.125, fractionDigits: 3) == "0.125")
        #expect(CSVWriter.number(1.005, fractionDigits: 1) == "1")
        #expect(CSVWriter.number(-0.0001) == "0")
        #expect(CSVWriter.number(1e9) == "1000000000")
        #expect(CSVWriter.number(.nan) == "")
        var csv = CSVWriter()
        csv.append([.decimal(56.5), .int(81600), .decimal(nil), .int(nil)])
        #expect(csv.string == "56.5,81600,,\r\n")
    }

    @Test func formulaLikeTextIsDefused() throws {
        var csv = CSVWriter()
        csv.append(["=SUM(A1)", "+33 1", "-x", "@cmd", "a=b"])
        csv.append([.number("-12.5"), .text("ok"), .empty, .empty, .empty])
        let records = try parseCSV(csv.string)
        #expect(records[0] == ["'=SUM(A1)", "'+33 1", "'-x", "'@cmd", "a=b"])
        // Numbers are not text: a negative number stays a number.
        #expect(records[1][0] == "-12.5")
    }
}

@Suite("Equipment list and fixture schedule CSV export (P1-01)")
struct CSVExportTests {
    let festival: StageDocument
    let rig: StageDocument

    init() throws {
        festival = try SampleDocuments.festivalDemo()
        rig = try SampleDocuments.demoRig()
    }

    func table(_ data: Data) throws -> (header: [String], rows: [[String: String]]) {
        let records = try parseCSV(try text(of: data))
        let header = try #require(records.first)
        #expect(records.allSatisfy { $0.count == header.count }, "every record has the header's field count")
        let rows = records.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(header, $0)) }
        return (header, rows)
    }

    @Test func equipmentListHeadersComeFromOneTable() throws {
        let (data, _) = EquipmentListCSVExporter.exportData(festival)
        let (header, _) = try table(data)
        #expect(header == EquipmentListCSV.Column.allCases.map { EquipmentListCSV.Strings.english.headers[$0]! })
        #expect(header.first == "Section" && header.contains("Total weight (kg)"))
        #expect(EquipmentListCSV.Strings.english.headers.count == EquipmentListCSV.Column.allCases.count)
        #expect(FixtureScheduleCSV.Strings.english.headers.count == FixtureScheduleCSV.Column.allCases.count)
    }

    @Test func festivalListMatchesTheBuilder() throws {
        let list = EquipmentList(document: festival)
        let (data, report) = EquipmentListCSVExporter.exportData(festival)
        let (_, rows) = try table(data)
        let products = rows.filter { $0["Section"] == "Product" }
        #expect(products.count == list.products.count)
        let k2 = try #require(products.first { $0["Model / Type"] == "K2" })
        #expect(k2["Brand"] == "L-Acoustics" && k2["Category"] == "Audio")
        #expect(k2["Quantity"] == "24" && k2["Placements"] == "2" && k2["Flown"] == "24" && k2["Ground"] == "0")
        let k2Row = try #require(list.products.first { $0.product.id == "l-acoustics-k2" })
        #expect(k2["Total weight (kg)"] == CSVWriter.number(k2Row.totalWeight!))

        let totals = rows.filter { $0["Section"] == "Total" }
        #expect(totals.count == 3)
        #expect(totals[0]["Quantity"] == String(list.totals.counts.quantity))
        #expect(totals[0]["Total weight (kg)"] == "16395")
        #expect(totals[0]["Total power (W)"] == "81600")
        #expect(totals[1]["Total weight (kg)"] == "1635")
        #expect(totals[2]["Total weight (kg)"] == "14760")
        // Weights are all known; passive items (speakers, decks, truss) have no power figure.
        let passive = list.totals.itemsWithoutPower
        #expect(passive > 0)
        #expect(totals[0]["Notes"] == "\(passive) item(s) without power data (unknown or passive): power totals are estimates.")
        #expect(totals[1]["Notes"] == "")
        // Fixture-type and truss rows keep the product's category (SFX units are fixtures too).
        let sparkular = try #require(rows.first { $0["Section"] == "Fixture type" && $0["Model / Type"] == "Sparkular" })
        #expect(sparkular["Category"] == "SFX" && sparkular["Quantity"] == "2")
        #expect(rows.contains { $0["Section"] == "Fixture type" && $0["Category"] == "Lighting" })
        #expect(report.tally("items").converted == 56)
        #expect(report.warnings.isEmpty)
    }

    @Test func missingWeightsAreEmptyAndLabelledAsEstimates() throws {
        let (data, report) = EquipmentListCSVExporter.exportData(rig)
        let (_, rows) = try table(data)
        let other = rows.filter { $0["Section"] == "Uncatalogued" }
        #expect(!other.isEmpty)
        #expect(other.allSatisfy { $0["Total weight (kg)"] == "" && $0["Total power (W)"] == "" })
        #expect(other.allSatisfy { $0["Notes"]!.contains("No weight data (estimate)") && $0["Notes"]!.contains("No power data") })
        let deck = try #require(other.first { $0["Model / Type"] == "Main deck" })
        #expect(deck["Notes"]!.contains("deck-2x1"))
        let truss = try #require(rows.first { $0["Section"] == "Truss" })
        #expect(truss["Model / Type"] == "F34" && truss["Length (m)"] == "12" && truss["Quantity"] == "2")
        let total = try #require(rows.first { $0["Section"] == "Total" })
        #expect(total["Notes"] == "27 item(s) without weight data: weight totals are estimates. "
                + "27 item(s) without power data (unknown or passive): power totals are estimates.")
        #expect(truss["Category"] == "")
        #expect(report.warnings.count == 1)
    }

    @Test func selectionScopeAndHiddenOption() throws {
        let k2 = try #require(festival.nodes.first { $0.name == "K2 gauche ×12" })
        let (data, _) = EquipmentListCSVExporter.exportData(festival, scope: .nodes([k2.id]))
        let (_, rows) = try table(data)
        #expect(rows.filter { $0["Section"] == "Product" }.count == 1)
        #expect(rows.first { $0["Section"] == "Total" }?["Quantity"] == "12")

        var doc = festival
        let foh = try #require(doc.layers.firstIndex { $0.name == "Façade" })
        doc.layers[foh].isVisible = false
        let visible = try table(EquipmentListCSVExporter.exportData(doc).0).rows
        let all = try table(EquipmentListCSVExporter.exportData(doc, options: ExportOptions(includeHidden: true)).0).rows
        #expect(!visible.contains { $0["Model / Type"] == "SD7 Quantum" })
        #expect(all.contains { $0["Model / Type"] == "SD7 Quantum" })

        let group = try #require(rig.nodes.first { $0.name == "Rear fixtures" })
        let schedule = try table(FixtureScheduleCSVExporter.exportData(rig, scope: .nodes([group.id])).0).rows
        #expect(schedule.map { $0["Fixture ID"]! } == (201...210).map(String.init))
    }

    @Test func fixtureScheduleColumns() throws {
        let (data, report) = FixtureScheduleCSVExporter.exportData(rig)
        let (header, rows) = try table(data)
        #expect(header == ["Fixture ID", "Unit", "Name", "Manufacturer", "Type", "Mode", "Universe", "Address",
                           "Other DMX breaks", "Position", "Layer", "Class", "Focus"])
        #expect(rows.count == 20)
        #expect(rows[0] == ["Fixture ID": "101", "Unit": "1", "Name": "Generic Spot 1", "Manufacturer": "Generic",
                            "Type": "Generic Spot", "Mode": "Standard", "Universe": "1", "Address": "1",
                            "Other DMX breaks": "", "Position": "Front truss", "Layer": "Lighting",
                            "Class": "Lighting-Spot", "Focus": "Centre stage"])
        #expect(report.tally("fixtures").converted == 20)
        #expect(report.notes.isEmpty)

        // Festival fixtures: catalog types, not patched, names with accents survive.
        let (festivalData, festivalReport) = FixtureScheduleCSVExporter.exportData(festival)
        let festivalRows = try table(festivalData).rows
        #expect(festivalRows.contains { $0["Name"] == "Poursuite 1" && $0["Layer"] == "Façade" && $0["Class"] == "Lumière" })
        #expect(festivalRows.allSatisfy { $0["Universe"] == "" && $0["Type"] != "" })
        #expect(festivalReport.notes.contains { $0.text.contains("not patched") })
    }

    @Test func multiBreakFixturesListTheirOtherBreaks() throws {
        var doc = rig
        let id = try #require(doc.nodes.first { $0.name == "Generic Spot 1" }?.id)
        try doc.updateNode(id) { n in
            guard case .fixture(var f) = n.kind else { return }
            f.patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 2, universe: 3, address: 1),
                                           DMXAddress(dmxBreak: 1, universe: 2, address: 101),
                                           DMXAddress(dmxBreak: 0, universe: 1, address: 1)])
            n.kind = .fixture(f)
        }
        let rows = try table(FixtureScheduleCSVExporter.exportData(doc).0).rows
        let row = try #require(rows.first { $0["Name"] == "Generic Spot 1" })
        #expect(row["Universe"] == "1" && row["Address"] == "1" && row["Other DMX breaks"] == "2.101 3.1")
    }

    @Test func exportersWriteTheFileAndRegister() async throws {
        var registry = FormatRegistry()
        registry.registerReportExporters()
        let ids = registry.exportableFormats.map(\.id)
        #expect(ids.contains("equipment-csv") && ids.contains("fixture-schedule-csv"))
        #expect(registry.importableFormats.isEmpty)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CSVExport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("list.csv")
        let report = try await registry.exportFile(festival, to: url, format: .equipmentListCSV)
        #expect(report.formatID == "equipment-csv")
        #expect(try Data(contentsOf: url) == EquipmentListCSVExporter.exportData(festival, fileName: "list.csv").0)
    }
}
