import Foundation
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// D1-02: the LED wall's and line array's Library and inspector edits through the editor, the
/// wall's content in the package, and the overview totals.
@Suite("LED wall and line array editing")
@MainActor
struct LEDWallLineArrayEditingTests {
    // MARK: LED wall

    @Test func addingAWallSelectsItUpstageAsOneUndoStep() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLEDWall(LEDWallParameters(columns: 10, rows: 6)) }
        let id = try #require(editor.selectedID)
        let node = try #require(editor.document.node(id))
        #expect(node.layerID == editor.document.layers.first?.id)
        #expect(node.name == LEDWallText.defaultName)
        #expect(node.transform.translation == SIMD3(0, 10, 0))
        #expect(editor.ledWall(of: id)?.cabinetCount == 60)
        grouped(undo) { editor.addLEDWall(LEDWallParameters()) }
        #expect(editor.document.node(editor.selectedID!)!.transform.translation == SIMD3(0, 11, 0))
        undo.undo(); undo.undo()
        #expect(editor.document.node(id) == nil)
    }

    @Test func wallEditsAreOneUndoStepEachAndSkipNoChanges() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLEDWall(LEDWallParameters()) }
        let id = try #require(editor.selectedID)
        let original = try #require(editor.ledWall(of: id))
        grouped(undo) { editor.editLEDWall(id) { $0.columns = 12 } }
        grouped(undo) { editor.editLEDWall(id) { $0.curveAngle = 5; $0.mounting = .groundStacked } }
        #expect(editor.ledWall(of: id)?.columns == 12 && editor.ledWall(of: id)?.isCurved == true)
        let revision = editor.store.revision
        editor.editLEDWall(id) { $0.columns = 12 }
        #expect(editor.store.revision == revision)
        // Out-of-range values are clamped by the core.
        grouped(undo) { editor.editLEDWall(id) { $0.curveAngle = 40 } }
        #expect(editor.ledWall(of: id)?.curveAngle == LEDWallParameters.curveRange.upperBound)
        undo.undo(); undo.undo()
        #expect(editor.ledWall(of: id)?.isCurved == false && editor.ledWall(of: id)?.columns == 12)
        undo.undo()
        #expect(editor.ledWall(of: id) == original)
        #expect(undo.redoActionName == CommandNames.localized("Edit LED Wall"))
    }

    @Test func aFlownPanelConvertsToAWallThatStaysWhereItWas() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Video")
        doc.layers = [layer]
        let panel = StageNode(name: "Screen",
                              kind: .parametric(ParametricObject(typeID: .videoScreen, parameters: ["quantity": .int(6), "hung": .bool(true)],
                                                                 catalogProductID: "roe-visual-black-pearl-bp2v2-0-5-0-5")),
                              transform: StageTransform(translation: SIMD3(2, 6, 5)), layerID: layer.id)
        let projection = StageNode(name: "Projection",
                                   kind: .parametric(ParametricObject(typeID: .videoScreen, catalogProductID: "fast-fold-ecran-16-9-4-2-25-m")),
                                   layerID: layer.id)
        try doc.add(panel)
        try doc.add(projection)
        let (editor, undo) = makeEditor(doc)
        #expect(editor.canConvertToLEDWall(panel.id))
        #expect(!editor.canConvertToLEDWall(projection.id))
        grouped(undo) { editor.convertToLEDWall(panel.id) }
        let wall = try #require(editor.ledWall(of: panel.id))
        #expect(wall.columns == 6 && wall.rows == 1 && wall.mounting == .flown)
        // The older hung panel hung below its origin (drawn upside down): the cabinets' top stays at 5 m.
        #expect(abs(wall.layout.cabinetTop - 5) < 1e-9)
        #expect(abs(wall.bottomHeight - (5 - wall.cabinet.height)) < 1e-9)
        #expect(editor.document.node(panel.id)?.transform.translation == SIMD3(2, 6, 0))
        #expect(!editor.canConvertToLEDWall(panel.id))
        undo.undo()
        #expect(editor.document.node(panel.id) == panel)
    }

    @Test func contentIsKeptInThePackageAndSavedOnlyWhileAWallShowsIt() throws {
        let file = StageFileDocument.empty()
        let editor = file.editor
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        grouped(undo) { editor.addLEDWall(LEDWallParameters()) }
        let id = try #require(editor.selectedID)
        let image = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let name = try #require(grouped(undo) { editor.setLEDWallContent(id, data: image, fileName: "Show/Opening:Loop.png") })
        #expect(name == "led-OpeningLoop.png")
        #expect(VStageFormat.isValidResourceName(name))
        #expect(editor.ledWall(of: id)?.content == name)
        #expect(editor.ledWall(of: id)?.contentKind == .image)
        #expect(LEDWallText.contentName(name) == "OpeningLoop.png")
        // The renderer reads it from a file.
        let url = try #require(editor.resourceURL(name))
        #expect(try Data(contentsOf: url) == image)
        #expect(editor.resourceURL("missing.png") == nil)

        // Saved, and read back.
        let snapshot = file.makeSnapshot()
        #expect(snapshot.package.textures == [name: image])
        let wrapper = try StageFileDocument.wrapper(for: snapshot.package)
        let read = try StageFileDocument.read(wrapper)
        #expect(read.problems.isEmpty, "\(read.problems)")
        let reopened = StageFileDocument(package: read.package)
        #expect(reopened.editor.resourceLibrary[name] == image)
        #expect(reopened.editor.ledWall(of: id)?.content == name)

        // A different file with the same name gets a new name; the same bytes reuse the old one.
        let video = Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70])
        #expect(editor.uniqueResourceName(for: "OpeningLoop.png", data: video) == "led-OpeningLoop 2.png")
        #expect(editor.uniqueResourceName(for: "OpeningLoop.png", data: image) == name)
        grouped(undo) { _ = editor.setLEDWallContent(id, data: video, fileName: "intro.mp4") }
        #expect(editor.ledWall(of: id)?.contentKind == .video)
        #expect(Set(file.makeSnapshot().package.textures.keys) == ["led-intro.mp4"])

        // Removing the content leaves the file out of the next save; undo brings it back.
        grouped(undo) { editor.clearLEDWallContent(id) }
        #expect(file.makeSnapshot().package.textures.isEmpty)
        undo.undo()
        #expect(file.makeSnapshot().package.textures == ["led-intro.mp4": video])
    }

    @Test func overviewTotalsUseTheWallsDerivedWeightAndPower() throws {
        let (editor, undo) = makeEditor()
        let bp2 = LEDCabinets.cabinet(try #require(ProductCatalog.bundled.product(id: "roe-visual-black-pearl-bp2v2-0-5-0-5")))
        grouped(undo) { editor.addLEDWall(LEDWallParameters(cabinet: bp2, columns: 4, rows: 3, mounting: .flown, bottomHeight: 2)) }
        let doc = editor.document
        let totals = StageTotals(document: doc)
        let summary = LEDWallParameters(cabinet: bp2, columns: 4, rows: 3, mounting: .flown, bottomHeight: 2).summary
        #expect(abs(totals.flownWeight - (summary.totalWeight ?? 0)) < 1e-9)
        #expect(totals.totalPower == Int(summary.maxPower.rounded()))
        #expect(totals.countByCategory[.video] == 1)
        let list = EquipmentList(document: doc)
        #expect(totals.flownWeight == list.totals.flownWeight)
    }

    @Test func wallTextHelpers() {
        #expect(LEDWallText.safeFileName("../a/b\\c.png") == "c.png" || LEDWallText.safeFileName("../a/b\\c.png") == "bc.png")
        #expect(LEDWallText.safeFileName(".hidden") == "content.hidden")
        #expect(LEDWallText.safeFileName("") == "content")
        #expect(LEDWallText.name(LEDCabinets.generic500x1000) == String(localized: "Generic \(500) × \(1000)", comment: "Generic LED cabinet: width × height in millimetres."))
        #expect(LEDWallText.watts(2500) == 2.5.formatted(.number.precision(.fractionLength(0...1))) + " kW")
        #expect(LEDWallText.pitch(3.9) == 3.9.formatted(.number.precision(.fractionLength(0...2))) + " mm")
        let pieces = LEDWallParameters(columns: 8, mounting: .groundStacked).layout.rigging
        #expect(LEDWallText.riggingLine(pieces[0]).contains("500 mm"))
        #expect(!LEDWallText.riggingLine(pieces[1]).contains("mm"))
    }

    // MARK: Line array

    @Test func addingArraysAlternatesSidesAsOneUndoStepEach() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLineArray(LineArrayParameters(count: 12)) }
        let left = try #require(editor.selectedID)
        #expect(editor.document.node(left)?.transform.translation == SIMD3(-8, 0, 0))
        #expect(editor.document.node(left)?.name == LineArrayText.defaultName)
        grouped(undo) { editor.addLineArray(LineArrayParameters(count: 12)) }
        #expect(editor.document.node(editor.selectedID!)?.transform.translation == SIMD3(8, 0, 0))
        grouped(undo) { editor.addLineArray(LineArrayParameters()) }
        #expect(editor.document.node(editor.selectedID!)?.transform.translation == SIMD3(-11, 0, 0))
        undo.undo(); undo.undo(); undo.undo()
        #expect(editor.document.node(left) == nil)
    }

    @Test func splayEditsAccumulateAndUndoOneAtATime() throws {
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLineArray(LineArrayParameters(count: 4, splays: [0, 0, 0, 0], siteAngle: 0)) }
        let id = try #require(editor.selectedID)
        grouped(undo) { editor.setLineArraySplay(id, box: 1, degrees: 2) }
        grouped(undo) { editor.setLineArraySplay(id, box: 3, degrees: 5) }
        let array = try #require(editor.lineArray(of: id))
        #expect(array.splays == [0, 2, 0, 5])
        #expect(array.tilt(ofBox: 3) == 7)
        // Out of range and unknown boxes change nothing.
        let revision = editor.store.revision
        editor.setLineArraySplay(id, box: 9, degrees: 3)
        #expect(editor.store.revision == revision)
        grouped(undo) { editor.setLineArraySplay(id, box: 0, degrees: 40) }
        #expect(editor.lineArray(of: id)?.splays.first == LineArrayParameters.splayRange.upperBound)
        undo.undo(); undo.undo()
        #expect(editor.lineArray(of: id)?.splays == [0, 2, 0, 0])
        #expect(undo.redoActionName == CommandNames.localized("Edit Line Array"))
        // More boxes pad the splays with the last one.
        grouped(undo) { editor.editLineArray(id) { $0.count = 6 } }
        #expect(editor.lineArray(of: id)?.splays.count == 6)
    }

    @Test func changingTheBoxBringsItsFrame() throws {
        let catalog = ProductCatalog.bundled
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLineArray(LineArrayParameters()) }
        let id = try #require(editor.selectedID)
        let k2 = try #require(LineArrayCatalog.box(id: "l-acoustics-k2"))
        grouped(undo) { editor.setLineArrayBox(id, k2) }
        #expect(editor.lineArray(of: id)?.frame?.id == LineArrayCatalog.defaultFrame(for: k2).id)
        #expect(editor.document.node(id)?.kind.parametric?.catalogProductID == "l-acoustics-k2")
        let other = try #require(LineArrayCatalog.boxes(in: catalog).first { $0.id != "l-acoustics-k2" })
        grouped(undo) { editor.editLineArray(id) { $0.frame = nil } }
        grouped(undo) { editor.setLineArrayBox(id, LineArrayCatalog.box(other)) }
        #expect(editor.lineArray(of: id)?.frame == nil)
    }

    @Test func anOlderHangConvertsAtItsHeight() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Sound")
        doc.layers = [layer]
        let hang = StageNode(name: "PA L",
                             kind: .parametric(ParametricObject(typeID: .product, parameters: ["quantity": .int(10), "hung": .bool(true)],
                                                                catalogProductID: "l-acoustics-k2")),
                             transform: StageTransform(translation: SIMD3(-9, 1, 11)), layerID: layer.id)
        let bumper = StageNode(name: "Bumper",
                               kind: .parametric(ParametricObject(typeID: .product, catalogProductID: "l-acoustics-k2-bump")), layerID: layer.id)
        try doc.add(hang)
        try doc.add(bumper)
        let (editor, undo) = makeEditor(doc)
        #expect(editor.canConvertToLineArray(hang.id))
        #expect(!editor.canConvertToLineArray(bumper.id))
        grouped(undo) { editor.convertToLineArray(hang.id) }
        let array = try #require(editor.lineArray(of: hang.id))
        #expect(array.count == 10 && array.trimHeight == 11 && array.frame?.id == "l-acoustics-k2-bump")
        #expect(editor.document.node(hang.id)?.transform.translation == SIMD3(-9, 1, 0))
        undo.undo()
        #expect(editor.document.node(hang.id) == hang)

        // A ground stack becomes an array trimmed 9 m above where it stood.
        let stack = StageNode(name: "Sub stack",
                              kind: .parametric(ParametricObject(typeID: .product, parameters: ["quantity": .int(4)], catalogProductID: "l-acoustics-k2")),
                              transform: StageTransform(translation: SIMD3(4, 2, 1)), layerID: editor.document.layers[0].id)
        grouped(undo) { editor.insertOnFirstLayer(actionName: "Add") { _ in stack } }
        grouped(undo) { editor.convertToLineArray(stack.id) }
        #expect(editor.lineArray(of: stack.id)?.trimHeight == 9)
        #expect(editor.document.node(stack.id)?.transform.translation == SIMD3(4, 2, 1))
    }

    @Test func multiValueEditsAreOneWrite() throws {
        // The inspector's bindings read the view's last value, so a control that changes two
        // values must hand over one new parameter set (box + frame, max + typical power).
        let k2 = try #require(LineArrayCatalog.box(id: "l-acoustics-k2"))
        let generic = LineArrayParameters(box: LineArrayCatalog.fallbackBox, frame: LineArrayCatalog.genericFrame)
        let swapped = generic.withBox(k2)
        #expect(swapped.box == k2 && swapped.frame?.id == LineArrayCatalog.defaultFrame(for: k2).id)
        var unframed = generic
        unframed.frame = nil
        #expect(unframed.withBox(k2).frame == nil)
        let wall = LEDWallParameters().withMaxPower(300)
        #expect(wall.cabinet.maxPower == 300 && wall.cabinet.typicalPower == 100)
        // Through the editor: the whole set lands as one undo step.
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLEDWall(LEDWallParameters()) }
        let id = try #require(editor.selectedID)
        grouped(undo) { editor.setLEDWall(id, editor.ledWall(of: id)!.withMaxPower(450)) }
        #expect(editor.ledWall(of: id)?.cabinet.maxPower == 450 && editor.ledWall(of: id)?.cabinet.typicalPower == 150)
    }

    @Test func overviewTotalsCountTheArrayAndItsFrame() throws {
        let (editor, undo) = makeEditor()
        let k2 = try #require(LineArrayCatalog.box(id: "l-acoustics-k2"))
        let array = LineArrayParameters(box: k2, count: 8, frame: LineArrayCatalog.defaultFrame(for: k2))
        grouped(undo) { editor.addLineArray(array) }
        let totals = StageTotals(document: editor.document)
        #expect(abs(totals.flownWeight - (array.summary.totalWeight ?? 0)) < 1e-9)
        #expect(totals.countByCategory[.audio] == 1)
        #expect(totals.flownWeight == EquipmentList(document: editor.document).totals.flownWeight)
    }

    @Test func pixelMapExportIsRegisteredAndItsReportHasFrench() throws {
        let registry = AppInterchange.makeRegistry()
        #expect(registry.exportableFormats.contains { $0.id == InterchangeFormat.pixelMapPNG.id })
        let (editor, undo) = makeEditor()
        grouped(undo) { editor.addLEDWall(LEDWallParameters(columns: 4, rows: 2)) }
        let (_, report) = try PixelMapExporter.exportData(editor.document)
        #expect(!report.notes.isEmpty)
        for note in report.notes { #expect(ReportFrench.isKnown(note.text), "\(note.text)") }
        #expect(ReportText.localized(report.notes[0].text, language: "fr").hasPrefix("« LED Wall » : 512 × 256 pixels, 4 × 2 dalles"))
        do {
            _ = try PixelMapExporter.exportData(StageDocument())
            Issue.record("an empty document has no pixel map")
        } catch let InterchangeError.unsupported(what) {
            #expect(ReportFrench.isKnown(what))
        }
        #expect(ReportFrench.isKnown("The pixel map would be 90000 × 1000 pixels, larger than this export allows."))
    }
}
