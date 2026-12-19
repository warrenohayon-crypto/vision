import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// The equipment list (P1-01) against the app's overview and Export command.
@Suite("Equipment list in the app")
@MainActor
struct EquipmentListAppTests {
    /// The overview (`StageTotals`) and the exported list count the same way.
    @Test(arguments: ["festival", "festival-hidden-foh", "rig"])
    func builderMatchesTheOverviewTotals(_ name: String) throws {
        var doc = name == "rig" ? try SampleDocuments.demoRig() : try SampleDocuments.festivalDemo()
        if name == "festival-hidden-foh", let i = doc.layers.firstIndex(where: { $0.name == "Façade" }) {
            doc.layers[i].isVisible = false
        }
        let totals = StageTotals(document: doc)
        let active = EquipmentList(document: doc)
        #expect(active.totals.counts.placements == totals.activeCount)
        #expect(abs(active.totals.flownWeight - totals.flownWeight) < 1e-6)
        #expect(abs(active.totals.groundWeight - totals.groundWeight) < 1e-6)
        #expect(active.totals.totalPower == totals.totalPower)
        #expect(active.totals.itemsWithoutWeight == totals.itemsWithoutData)

        let all = EquipmentList(document: doc, options: .init(includeHidden: true))
        #expect(all.totals.counts.placements == totals.itemCount)
        var byCategory: [CatalogCategory?: Int] = [:]
        for row in all.products { byCategory[row.product.category, default: 0] += row.counts.placements }
        let uncatalogued = all.uncatalogued.map(\.counts.placements).reduce(0, +)
        if uncatalogued > 0 { byCategory[nil] = uncatalogued }
        #expect(byCategory == totals.countByCategory)
    }

    /// The festival demo's overview numbers before P1-01 moved the rules into VisionStageCore.
    @Test func festivalOverviewIsUnchanged() throws {
        let totals = StageTotals(document: try SampleDocuments.festivalDemo())
        #expect(totals.itemCount == 56 && totals.activeCount == 56)
        #expect(totals.flownWeight == 1635 && totals.groundWeight == 14760)
        #expect(totals.totalPower == 81600 && totals.itemsWithoutData == 0)
        #expect(totals.countByCategory == [.audio: 8, .backline: 4, .control: 3, .lighting: 28, .power: 1, .sfx: 4,
                                           .staging: 3, .truss: 1, .video: 4])
        let rig = StageTotals(document: try SampleDocuments.demoRig())
        #expect(rig.itemCount == 27 && rig.itemsWithoutData == 27 && rig.countByCategory == [nil: 27])
    }

    @Test func appRegistryOffersTheCSVReports() {
        let ids = AppInterchange.registry.exportableFormats.map(\.id)
        #expect(ids.contains("equipment-csv") && ids.contains("fixture-schedule-csv"))
        #expect(!AppInterchange.registry.importableFormats.contains { $0.id.hasSuffix("csv") })
    }

    /// Export → Equipment list, selection only: the file lists the selected hang.
    @Test func exportCommandWritesTheSelectedEquipment() async throws {
        let doc = try SampleDocuments.festivalDemo()
        let (editor, _) = makeEditor(doc)
        editor.selectedID = try #require(doc.nodes.first { $0.name == "K2 gauche ×12" }?.id)
        let controller = ImportExportController(editor: editor)
        let format = try #require(controller.exportableFormats.first { $0.id == "equipment-csv" })
        controller.beginExport()
        controller.runExport(format, selectionOnly: true)
        await controller.waitForTask()
        guard case let .done(file, _) = controller.exportStage else {
            Issue.record("expected done, got \(controller.exportStage)"); return
        }
        #expect(file.url.pathExtension == "csv")
        let data = try Data(contentsOf: file.url)
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        // Header, one product, three totals.
        #expect(lines.count == 5, "\(lines)")
        #expect(lines[1].hasPrefix("Product,Audio,L-Acoustics,K2,,,12,1,12,0,"))
        controller.cancelExport()
    }
}
