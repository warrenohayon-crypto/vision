import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

private let catalog = ProductCatalog.bundled

/// A 6 m run of two 3 m spans with hoists at both ends and a 22 kg spot, plus a power setup.
private func rig() throws -> StageDocument {
    var doc = StageDocument()
    let layer = DesignLayer(name: "Rigging")
    doc.layers.append(layer)
    func place(_ id: String, _ name: String, _ p: SIMD3<Double>, under parent: NodeID? = nil) throws -> NodeID {
        try doc.add(StageNode(name: name, kind: catalog.product(id: id)!.makeNodeKind(), transform: StageTransform(translation: p),
                              layerID: layer.id), under: parent)
    }
    let a = try place("prolyte-h30v-3-m", "Front, SR", SIMD3(-1.5, 0, 8))
    let b = try place("prolyte-h30v-3-m", "Front, SL", SIMD3(1.5, 0, 8))
    _ = try place("chainmaster-d8-500-kg", "Hoist 1", SIMD3(-1.5, 0, 0.3), under: a)
    _ = try place("chainmaster-d8-500-kg", "Hoist 2", SIMD3(1.5, 0, 0.3), under: b)
    _ = try place("robe-megapointe", "=Spot 1", SIMD3(-0.5, 0, -0.3), under: a)
    let plan = PowerAutoAssign.plan(PowerAnalysis(document: doc, catalog: catalog))
    _ = try ProductionEdits.apply(plan, in: doc).apply(to: &doc)
    return doc
}

private func records(_ data: Data) throws -> [[String]] { try parseCSV(try text(of: data)) }

@Suite("Rigging and power CSV (P1-02)")
struct ProductionCSVTests {
    @Test func riggingCSVStartsWithTheDisclaimer() throws {
        let doc = try rig()
        let (data, report) = RiggingCSVExporter.exportData(doc)
        let r = try records(data)
        #expect(r[0][0] == ProductionEstimate.rigging)
        #expect(r[0][0].contains("Estimate — not a structural calculation; must be verified by a qualified rigger/engineer"))
        #expect(r[0][1] == ProductionEstimate.riggingFrench)
        #expect(r.allSatisfy { $0.count == RiggingReportCSV.Column.allCases.count })
        #expect(r[1][0] == "Section" && r[1].contains("Design load (kg)"))
        let header = r[1]
        func value(_ row: [String], _ column: String) -> String { row[header.firstIndex(of: column)!] }
        let points = r.filter { $0[0] == "Point" }
        #expect(points.count == 2)
        // Left hoist: 16.5 kg of truss + 22·5/6 of the spot = 34.8 kg; WLL 500; hoist 40 kg.
        let left = try #require(points.first { value($0, "Name") == "Hoist 1" })
        #expect(value(left, "Design load (kg)") == "34.8")
        #expect(value(left, "WLL (kg)") == "500")
        #expect(value(left, "Anchor load (kg)") == "74.8")
        #expect(value(left, "Status") == "OK")
        #expect(value(left, "Truss run") == "Front, SR")
        let run = try #require(r.first { $0[0] == "Run" })
        #expect(value(run, "Design load (kg)") == "55")
        #expect(r.last?[0] == "Total")
        #expect(report.notes.contains { $0.text == ProductionEstimate.rigging && $0.severity == .warning })
    }

    @Test func powerCSVStartsWithTheDisclaimer() throws {
        let doc = try rig()
        let (data, report) = PowerCSVExporter.exportData(doc)
        let r = try records(data)
        #expect(r[0][0] == ProductionEstimate.power && r[0][1] == ProductionEstimate.powerFrench)
        #expect(r.allSatisfy { $0.count == PowerReportCSV.Column.allCases.count })
        let header = r[1]
        func value(_ row: [String], _ column: String) -> String { row[header.firstIndex(of: column)!] }
        // The spot (670 W) and the two hoists (1100 W each) are spread over three phases.
        let phases = r.filter { $0[0] == "Phase" }
        #expect(phases.map { value($0, "Phase") } == ["L1", "L2", "L3"])
        #expect(Set(phases.map { value($0, "Power (W)") }) == ["1100", "670"])
        let devices = r.filter { $0[0] == "Device" }
        #expect(devices.count == 3)
        // The formula guard applies to the document's names.
        #expect(devices.contains { value($0, "Notes") == "'=Spot 1" })
        #expect(value(r.last!, "Power (W)") == "2870")
        #expect(report.notes.contains { $0.text == ProductionEstimate.power })
    }

    @Test func emptyDocumentsStillCarryTheDisclaimer() throws {
        let rigging = try records(RiggingCSVExporter.exportData(StageDocument()).0)
        let power = try records(PowerCSVExporter.exportData(StageDocument()).0)
        #expect(rigging[0][0] == ProductionEstimate.rigging && rigging.count == 3)   // disclaimer, header, total
        #expect(power[0][0] == ProductionEstimate.power && power.count == 6)   // + L1, L2, L3 at 0 W
    }

    @Test func exportersRegisterAndWriteFiles() async throws {
        var registry = FormatRegistry()
        registry.registerReportExporters()
        let ids = registry.exportableFormats.map(\.id)
        #expect(ids.contains("rigging-csv") && ids.contains("power-csv"))
        let doc = try rig()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ProductionCSV-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("rigging.csv")
        _ = try await registry.exportFile(doc, to: url, format: .riggingCSV)
        #expect(try Data(contentsOf: url) == RiggingCSVExporter.exportData(doc, fileName: "rigging.csv").0)
        let powerURL = folder.appendingPathComponent("power.csv")
        _ = try await registry.exportFile(doc, to: powerURL, format: .powerCSV)
        #expect(try records(Data(contentsOf: powerURL))[0][0] == ProductionEstimate.power)
    }
}

@Suite("Rigging CSV flags (P1-02)")
struct ProductionCSVFlagTests {
    @Test func unriggedFlownItemsAreReported() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers.append(layer)
        _ = try doc.add(StageNode(name: "Lonely spot", kind: catalog.product(id: "robe-megapointe")!.makeNodeKind(),
                                  transform: StageTransform(translation: SIMD3(0, 0, 7)), layerID: layer.id))
        let (data, report) = RiggingCSVExporter.exportData(doc)
        let r = try records(data)
        #expect(r.last?.last?.contains("1 flown item(s) have no rigging point or truss above them") == true)
        #expect(report.notes.contains { $0.text.hasPrefix("1 flown item(s)") && $0.severity == .warning })
    }
}
