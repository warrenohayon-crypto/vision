import Foundation
import Testing
import VisionStageCore
import VisionStageGeometry
import VisionStageInterchange
@testable import AppLogic

/// D4-01: modelling through the app's controller (undo through the window's undo manager, the
/// two-step boolean pick) and solids in every export format.
@Suite("Free-form modelling in the app")
@MainActor
struct ModelingAppTests {
    func rectNode(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, z: Double = 0, layer: LayerID) -> StageNode {
        StageNode(name: "Rectangle", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [
            .polyline(points: [[x0, y0], [x1, y0], [x1, y1], [x0, y1]], isClosed: true),
        ]))), transform: StageTransform(translation: [0, 0, z]), layerID: layer)
    }

    func editor(with nodes: (LayerID) -> [StageNode]) throws -> (StageEditor, UndoManager, [NodeID]) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Layer 1")
        doc.layers = [layer]
        let made = nodes(layer.id)
        for n in made { try doc.add(n) }
        let (e, u) = makeEditor(doc)
        return (e, u, made.map(\.id))
    }

    func waitForBoolean(_ c: ModelingController) async {
        for _ in 0..<500 where c.isComputing { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func extrudeEditAndDragAreUndoSteps() throws {
        let (editor, undo, ids) = try editor { [rectNode(0, 0, 2, 2, layer: $0)] }
        let c = ModelingController.for(editor)
        let id = ids[0]
        #expect(c.canExtrude(id) && !c.isSolid(id))
        grouped(undo) { c.extrude(id, height: 0.5) }
        #expect(c.isSolid(id) && !c.canExtrude(id))
        #expect(editor.document.node(id)?.name == ModelingText.extrusionName)
        #expect(abs((c.volume(of: id) ?? 0) - 2) < 1e-5)
        #expect(c.defaultHeight == 0.5)
        #expect(undo.undoActionName == ModelingText.extrude)

        grouped(undo) { c.editExtrusion(id) { $0.topScale = 0.5 } }
        #expect(abs((c.volume(of: id) ?? 0) - 0.5 * 4 * 1.75 / 3) < 1e-5)

        // A height drag: samples share a key and become one undo step.
        let key = UUID()
        for h in [0.6, 0.8, 1.0] { c.editExtrusion(id, interaction: key) { $0.height = h } }
        grouped(undo) { c.endInteraction(key) }
        #expect(editor.document.node(id)?.kind.solid?.extrusion?.height == 1.0)
        undo.undo()
        #expect(editor.document.node(id)?.kind.solid?.extrusion?.height == 0.5)
        undo.undo()
        #expect(editor.document.node(id)?.kind.solid?.extrusion?.topScale == 1)
        undo.undo()
        #expect(c.canExtrude(id))
        #expect(editor.document.meshes.isEmpty)
    }

    @Test func twoStepPickSubtractsAndReleases() async throws {
        let (editor, undo, ids) = try editor { [rectNode(0, 0, 4, 4, layer: $0), rectNode(1, 1, 2, 2, z: -1, layer: $0)] }
        let c = ModelingController.for(editor)
        grouped(undo) { c.extrude(ids[0], height: 1) }
        grouped(undo) { c.extrude(ids[1], height: 3) }
        editor.selectedID = ids[0]
        c.beginPick(.boolean(.subtract), with: ids[0])
        #expect(c.pickPrompt?.contains(ModelingText.extrusionName) == true)
        c.selectionChanged(to: ids[0])            // the same object: still waiting
        #expect(c.pick != nil)
        editor.selectedID = ids[1]
        undo.beginUndoGrouping()
        c.selectionChanged(to: ids[1])
        await waitForBoolean(c)
        undo.endUndoGrouping()
        #expect(c.pick == nil)
        let solidID = try #require(editor.selectedID)
        #expect(c.solid(of: solidID)?.boolean?.operation == .subtract)
        #expect(abs((c.volume(of: solidID) ?? 0) - 15) < 1e-5)
        #expect(editor.document.node(ids[1]) == nil)

        // Change the operation, edit an operand, release.
        grouped(undo) { c.setOperation(solidID, .intersect) }
        #expect(abs((c.volume(of: solidID) ?? 0) - 1) < 1e-5)
        grouped(undo) { c.editExtrusion(solidID, path: [1]) { $0.height = 1.5 } }   // rod from z −1 to 0.5
        #expect(abs((c.volume(of: solidID) ?? 0) - 0.5) < 1e-5)
        grouped(undo) { c.releaseOperands(solidID) }
        #expect(editor.document.node(solidID) == nil)
        #expect(editor.selectedID == ids[0])
        #expect(editor.document.node(ids[1])?.kind.solid?.extrusion?.height == 1.5)
        undo.undo(); undo.undo(); undo.undo(); undo.undo()
        #expect(editor.document.node(ids[1]) != nil && editor.document.node(solidID) == nil)
        #expect(editor.document.validate().isEmpty)
    }

    @Test func pickingSomethingElseExplainsAndCancels() throws {
        let (editor, undo, ids) = try editor { [rectNode(0, 0, 1, 1, layer: $0), rectNode(3, 3, 4, 4, layer: $0)] }
        let c = ModelingController.for(editor)
        grouped(undo) { c.extrude(ids[0], height: 1) }
        c.beginPick(.boolean(.union), with: ids[0])
        c.selectionChanged(to: ids[1])            // a 2D shape, not a solid
        #expect(c.pick == nil)
        #expect(editor.errorMessage == ModelingText.notASolidMessage)
        #expect(editor.selectedID == ids[0])
        // A self-crossing profile reports the reason in the UI language.
        editor.errorMessage = nil
        c.extrude(ids[1], height: 0)
        #expect(editor.errorMessage?.contains(ModelingText.message(for: SolidError.zeroHeight)) == true)
    }

    // MARK: Exports

    /// A subtraction of two extrusions, flattened into nothing else: the only mesh in the document.
    func solidDocument() async throws -> (StageDocument, NodeID, Int) {
        let (editor, undo, ids) = try editor { [rectNode(0, 0, 4, 4, layer: $0), rectNode(1, 1, 2, 2, z: -1, layer: $0)] }
        let c = ModelingController.for(editor)
        grouped(undo) { c.extrude(ids[0], height: 1) }
        grouped(undo) { c.extrude(ids[1], height: 3) }
        undo.beginUndoGrouping()                   // the boolean applies after an await
        c.combine(.subtract, ids)
        await waitForBoolean(c)
        undo.endUndoGrouping()
        let solidID = try #require(editor.selectedID)
        let doc = editor.document
        guard case .geometry(let g)? = doc.node(solidID)?.kind, case .mesh(let ref)? = g.items.first?.source else {
            Issue.record("no mesh"); return (doc, solidID, 0)
        }
        return (doc, solidID, try #require(doc.meshes[ref.meshID]).triangleCount)
    }

    func export(_ doc: StageDocument, _ format: InterchangeFormat) async throws -> (Data, URL) {
        let file = try await ExportPipeline.run(doc, format: format, registry: AppInterchange.registry)
        return (try Data(contentsOf: file.url), file.url)
    }

    @Test func solidsExportAsTheirMeshOnly() async throws {
        let (doc, solidID, triangles) = try await solidDocument()
        #expect(triangles > 12)

        // STL (binary): the triangle count in the header is exactly the result's: no operand leaks.
        let (stl, _) = try await export(doc, .stl)
        #expect(stl.subdata(in: 80..<84).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } == UInt32(triangles))

        // OBJ: one face line per triangle.
        let (obj, _) = try await export(doc, .obj)
        let faces = String(decoding: obj, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("f ") }.count
        #expect(faces == triangles)

        // GLB: index accessors of all primitives add up to the result's triangles.
        let (glb, _) = try await export(doc, .glb)
        let jsonLength = Int(glb.subdata(in: 12..<16).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        let json = try #require(try JSONSerialization.jsonObject(with: glb.subdata(in: 20..<(20 + jsonLength))) as? [String: Any])
        let accessors = try #require(json["accessors"] as? [[String: Any]])
        let meshes = try #require(json["meshes"] as? [[String: Any]])
        let indexCount = meshes.flatMap { ($0["primitives"] as? [[String: Any]]) ?? [] }
            .compactMap { $0["indices"] as? Int }.reduce(0) { $0 + ((accessors[$1]["count"] as? Int) ?? 0) }
        #expect(indexCount == triangles * 3)

        // USDZ: one mesh prim.
        let (usdz, _) = try await export(doc, .usdz)
        let usda = String(decoding: usdz, as: UTF8.self)
        #expect(usda.components(separatedBy: "def Mesh").count - 1 == 1)

        // DXF: one polyface mesh whose face records are the result's triangles.
        let (dxf, _) = try await export(doc, .dxf)
        let lines = String(decoding: dxf, as: UTF8.self).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var faceRecords = 0, inVertex = false
        for i in stride(from: 0, to: lines.count - 1, by: 2) {
            if lines[i] == "0" { inVertex = lines[i + 1] == "VERTEX" }
            if inVertex, lines[i] == "70", let flags = Int(lines[i + 1]), flags & 128 != 0, flags & 64 == 0 { faceRecords += 1 }
        }
        #expect(faceRecords == triangles)

        // MVR: the solid is a scene object with 3D geometry.
        let (_, mvrURL) = try await export(doc, .mvr)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", mvrURL.path, "GeneralSceneDescription.xml"]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        try unzip.run()
        let xml = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        unzip.waitUntilExit()
        let uuid = solidID.uuidString
        #expect(xml.range(of: uuid, options: .caseInsensitive) != nil)
        #expect(xml.contains("Geometry3D"))
    }
}
