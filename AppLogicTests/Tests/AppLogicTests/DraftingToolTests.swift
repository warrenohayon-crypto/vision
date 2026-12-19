import Foundation
import Metal
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
@testable import AppLogic

/// D2-01: the drafting tools' state machines, through the editor as the plan view drives them.
@Suite("Drafting tools")
@MainActor
struct DraftingToolTests {
    let units = DocumentUnits(displayUnit: .millimeter)

    func target(_ editor: StageEditor) -> DraftingTarget { DraftingTarget.defaultTarget(in: editor.store.document) }

    /// Applies an outcome the way the plan view does.
    @discardableResult
    func apply(_ outcome: DraftingSession.Outcome, _ editor: StageEditor) -> StageNode? {
        guard case let .add(node, actionName) = outcome else { return nil }
        #expect(editor.perform(InsertNodeCommand(node, actionName: actionName)))
        return editor.store.document.node(node.id)
    }

    func curves(_ node: StageNode?) -> [Curve2D] { node?.kind.geometry?.curves?.curves ?? [] }

    func world(_ node: StageNode?, _ editor: StageEditor, _ p: SIMD2<Double>) -> SIMD2<Double> {
        guard let node, let w = editor.store.document.worldTransform(of: node.id) else { return SIMD2(.nan, .nan) }
        let q = w.apply(toPoint: SIMD3(p.x, p.y, 0))
        return SIMD2(q.x, q.y)
    }

    @Test func lineIsTwoClicksOnTheCurrentLayerAndClassAndOneUndoStep() throws {
        let (editor, undoManager) = makeEditor()
        var doc = editor.store.document
        let scenic = StageClass(name: "Scenic")
        doc.classes.upsert(scenic)
        let (editor2, um2) = makeEditor(doc)
        _ = (editor, undoManager)
        var t = target(editor2)
        t.classID = scenic.id
        var s = DraftingSession(tool: .line)
        #expect(s.click(at: SIMD2(1, 1), target: t, units: units).isNone)
        #expect(s.isDrawing)
        s.move(to: SIMD2(4, 5))
        #expect(s.preview(textHeight: 0.2) == [.line(start: SIMD2(1, 1), end: SIMD2(4, 5))])
        #expect(s.measurement() == 5)
        let node = try #require(grouped(um2) { apply(s.click(at: SIMD2(4, 5), target: t, units: units), editor2) })
        #expect(!s.isDrawing)
        #expect(node.layerID == t.layerID && node.layerID != nil && node.classID == scenic.id)
        #expect(curves(node) == [.line(start: .zero, end: SIMD2(3, 4))])
        #expect(world(node, editor2, .zero) == SIMD2(1, 1))
        #expect(um2.canUndo && editor2.store.undoCount == 1)
        editor2.undo()
        #expect(editor2.store.document.node(node.id) == nil)
        editor2.redo()
        #expect(editor2.store.document.node(node.id) != nil)
    }

    @Test func orthoKeepsSegmentsSquare() throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .line)
        s.ortho = true
        _ = s.click(at: SIMD2(0, 0), target: target(editor), units: units)
        s.move(to: SIMD2(3, 0.4))
        #expect(s.cursor == SIMD2(3, 0))
        let node = try #require(apply(s.click(at: SIMD2(0.3, -2), target: target(editor), units: units), editor))
        #expect(curves(node) == [.line(start: .zero, end: SIMD2(0, -2))])
    }

    @Test func typedLengthsUseDocumentUnitsTowardTheCursor() throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .line)
        _ = s.click(at: SIMD2(1, 0), target: target(editor), units: units)
        s.move(to: SIMD2(1, 10))
        let node = try #require(apply(try s.typed("2500", target: target(editor), units: units), editor))
        #expect(curves(node) == [.line(start: .zero, end: SIMD2(0, 2.5))])

        // Units, polar input and errors.
        _ = s.click(at: SIMD2(0, 0), target: target(editor), units: units)
        let polar = try #require(apply(try s.typed("2m<90", target: target(editor), units: units), editor))
        guard case let .line(_, end) = curves(polar).first else { Issue.record("not a line"); return }
        #expect(simd_distance(end, SIMD2(0, 2)) < 1e-12)
        _ = s.click(at: SIMD2(0, 0), target: target(editor), units: units)
        #expect(throws: DraftingSession.InputError.notALength) { try s.typed("abc", target: target(editor), units: units) }
        var fresh = DraftingSession(tool: .line)
        #expect(throws: DraftingSession.InputError.nothingToMeasureFrom) { try fresh.typed("100", target: target(editor), units: units) }
        let feet = DocumentUnits(displayUnit: .feetInches)
        var f = DraftingSession(tool: .circle)
        _ = f.click(at: .zero, target: target(editor), units: feet)
        let circle = try #require(apply(try f.typed("12'6\"", target: target(editor), units: feet), editor))
        guard case let .circle(_, r) = curves(circle).first else { Issue.record("not a circle"); return }
        #expect(abs(r - 3.81) < 1e-9)
    }

    @Test func polylineFinishesOpenOrClosesOnTheFirstPoint() throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .polyline)
        for p in [SIMD2(0.0, 0), SIMD2(2, 0), SIMD2(2, 1)] { #expect(s.click(at: p, target: target(editor), units: units).isNone) }
        // Typed offsets add points too.
        #expect(try s.typed("-2000;0", target: target(editor), units: units).isNone)
        let open = try #require(apply(s.finish(target: target(editor)), editor))
        #expect(curves(open) == [.polyline(points: [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 1), SIMD2(0, 1)], isClosed: false)])

        for p in [SIMD2(10.0, 0), SIMD2(12, 0), SIMD2(12, 2)] { _ = s.click(at: p, target: target(editor), units: units) }
        let closed = try #require(apply(s.click(at: SIMD2(10.01, 0.01), target: target(editor), units: units, closeTolerance: 0.05), editor))
        #expect(curves(closed) == [.polyline(points: [SIMD2(0, 0), SIMD2(2, 0), SIMD2(2, 2)], isClosed: true)])
        #expect(world(closed, editor, .zero) == SIMD2(10, 0))
        // One point is not a polyline.
        _ = s.click(at: .zero, target: target(editor), units: units)
        #expect(s.finish(target: target(editor)).isNone)
    }

    @Test func rectangleCircleAndArc() throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .rectangle)
        _ = s.click(at: SIMD2(1, 1), target: target(editor), units: units)
        s.move(to: SIMD2(5, -3))
        let rect = try #require(apply(try s.typed("3000;2000", target: target(editor), units: units), editor))
        #expect(curves(rect) == [DraftingSession.rectangle(.zero, SIMD2(3, 2))])

        s.setTool(.circle)
        _ = s.click(at: SIMD2(0, 0), target: target(editor), units: units)
        let circle = try #require(apply(s.click(at: SIMD2(0, 2), target: target(editor), units: units), editor))
        #expect(curves(circle) == [.circle(center: .zero, radius: 2)])

        s.setTool(.arc)
        _ = s.click(at: SIMD2(5, 5), target: target(editor), units: units)
        _ = s.click(at: SIMD2(7, 5), target: target(editor), units: units)
        s.move(to: SIMD2(5, 9))
        #expect(s.preview(textHeight: 0.2).count == 2)
        let arc = try #require(apply(s.click(at: SIMD2(5, 9), target: target(editor), units: units), editor))
        guard case let .arc(center, r, a0, a1) = curves(arc).first else { Issue.record("not an arc"); return }
        #expect(center == .zero && r == 2 && a0 == 0 && a1 == 90)
        // A zero-size shape adds nothing.
        _ = s.click(at: SIMD2(1, 1), target: target(editor), units: units)
        _ = s.click(at: SIMD2(1, 1), target: target(editor), units: units)
        #expect(s.click(at: SIMD2(2, 2), target: target(editor), units: units).isNone)
    }

    @Test func textAsksForTheText() throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .text)
        guard case let .needsText(p) = s.click(at: SIMD2(3, 4), target: target(editor), units: units) else {
            Issue.record("text tool should ask for the text"); return
        }
        var t = target(editor)
        t.textHeight = 0.3
        #expect(DraftingSession.textNode("   ", at: p, target: t) == nil)
        let label = try #require(DraftingSession.textNode("DSR", at: p, target: t))
        let node = try #require(apply(.add(label, actionName: "Add Text"), editor))
        guard case let .annotation(a) = node.kind else { Issue.record("not an annotation"); return }
        #expect(a.text == "DSR" && a.textHeight == 0.3 && a.dimension == nil)
        #expect(world(node, editor, .zero) == SIMD2(3, 4))
    }

    @Test func attachedDimensionFollowsAMovedLine() throws {
        let (editor, _) = makeEditor()
        // A 4 m line, then a dimension snapped to its two ends.
        var s = DraftingSession(tool: .line)
        _ = s.click(at: SIMD2(0, 0), target: target(editor), units: units)
        let line = try #require(apply(s.click(at: SIMD2(4, 0), target: target(editor), units: units), editor))
        let list = PlanDisplayList.build(editor.store.document, projection: .top)
        let settings = SnapSettings(enabledKinds: [.endpoint], tolerance: 0.1)
        let c0 = try #require(list.snap(SIMD2(0.02, 0.01), document: editor.store.document, settings: settings))
        let c1 = try #require(list.snap(SIMD2(3.97, 0.02), document: editor.store.document, settings: settings))
        let a0 = list.anchor(at: SIMD2(c0.point.x, c0.point.y), owner: line.id, document: editor.store.document)
        let a1 = list.anchor(at: SIMD2(c1.point.x, c1.point.y), owner: line.id, document: editor.store.document)
        #expect(a0 != nil && a1 != nil)
        s.setTool(.dimension)
        s.dimensionOrientation = .horizontal
        _ = s.click(at: SIMD2(c0.point.x, c0.point.y), anchor: a0, target: target(editor), units: units)
        _ = s.click(at: SIMD2(c1.point.x, c1.point.y), anchor: a1, target: target(editor), units: units)
        s.move(to: SIMD2(2, 1))
        #expect(s.preview(textHeight: 0.2).count == 5)
        let dim = try #require(apply(s.click(at: SIMD2(2, 1), target: target(editor), units: units), editor))
        guard case let .annotation(a) = dim.kind, let d = a.dimension else { Issue.record("not a dimension"); return }
        #expect(a.text == "4000 mm" && d.orientation == .horizontal && abs(d.offset - 1) < 1e-12)

        // Moving the line is one undo step and the dimension follows it.
        let move = try #require(Drafting.translateCommand([line.id], by: SIMD3(0, 3, 0), in: editor.store.document))
        #expect(editor.perform(move))
        let resolved = try #require(editor.store.document.resolvedDimension(dim.id))
        #expect(abs(resolved.geometry.measured.0.y - 3) < 1e-12 && resolved.label == "4000 mm")
        editor.undo()
        let undone = try #require(editor.store.document.resolvedDimension(dim.id))
        #expect(abs(undone.geometry.measured.0.y) < 1e-12)
    }

    @Test func toolSwitchAndCancelDropTheShapeInProgress() {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .polyline)
        _ = s.click(at: .zero, target: target(editor), units: units)
        _ = s.click(at: SIMD2(1, 0), target: target(editor), units: units)
        s.cancel()
        #expect(!s.isDrawing && s.preview(textHeight: 0.2).isEmpty)
        _ = s.click(at: .zero, target: target(editor), units: units)
        s.setTool(.line)
        #expect(!s.isDrawing && s.tool == .line)
        #expect(DraftingSession(tool: .select).preview(textHeight: 0.2).isEmpty)
    }

    @Test func defaultTargetSkipsHiddenAndLockedLayers() {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "Locked", isLocked: true), DesignLayer(name: "Hidden", isVisible: false), DesignLayer(name: "Free")]
        #expect(DraftingTarget.defaultTarget(in: doc).layerID == doc.layers[2].id)
        #expect(DraftingTarget.defaultTarget(in: StageDocument()).layerID == nil)
    }
}

extension DraftingSession.Outcome {
    var isNone: Bool { if case .none = self { true } else { false } }
}

/// The plan's scene model and Metal renderer.
@Suite("Plan renderer")
@MainActor
struct PlanRendererTests {
    @Test func sceneModelBuildsOffTheMainThreadAndCollapsesRequests() async throws {
        let (editor, _) = makeEditor()
        var s = DraftingSession(tool: .line)
        let t = DraftingTarget.defaultTarget(in: editor.store.document)
        _ = s.click(at: .zero, target: t, units: DocumentUnits())
        if case let .add(node, name) = s.click(at: SIMD2(2, 0), target: t, units: DocumentUnits()) {
            editor.perform(InsertNodeCommand(node, actionName: name))
        }
        let model = PlanSceneModel()
        let key = PlanSceneModel.Key(revision: editor.store.revision, projection: .top, cornersVersion: 0)
        model.request(StageDocument(), key: PlanSceneModel.Key(revision: -1, projection: .top, cornersVersion: 0), corners: [:])
        model.request(editor.store.document, key: key, corners: [:])
        model.request(editor.store.document, key: key, corners: [:])
        await model.settle()
        #expect(model.builtKey == key)
        #expect(model.list.segments.count == 1)
    }

    /// PERF-02: an edit updates the model's list in place (no rebuild), and the renderer copies
    /// only the ranges that changed, drawing the same pixels as a full upload.
    @Test func editsUpdateTheListInPlaceAndUploadOnlyWhatChanged() async throws {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "L")]
        for i in 0..<2_000 {
            let x = Double(i % 50) * 0.2 - 5, y = Double(i / 50) * 0.2 - 4
            try doc.insert(StageNode(name: "Line", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(x, y), end: SIMD2(x + 0.1, y))], strokeColor: .white))),
                                     layerID: doc.layers[0].id))
        }
        let store = DocumentStore(document: doc)
        let model = PlanSceneModel()
        model.follow(store)
        func request() { model.request(store.document, key: .init(revision: store.revision, projection: .top, cornersVersion: 0), corners: [:]) }
        request()
        await model.settle()
        #expect(model.buildCount == 1)
        let renderer = PlanRenderer()
        renderer?.setDisplayList(model.list)
        let uploaded = model.version

        let id = store.document.sceneRootIDs[1234]
        _ = try store.apply(try #require(Drafting.translateCommand([id], by: SIMD3(0.05, 0.1, 0), in: store.document)))
        request()   // in place, synchronously
        #expect(model.buildCount == 1 && model.updateCount == 1 && model.list.lastUpdate.nodes == 1)
        #expect(model.builtKey?.revision == store.revision)
        let item = model.list.items[model.list.items(of: id)[0]]
        let fresh = PlanDisplayList.build(store.document, projection: .top)
        let freshItem = fresh.items[fresh.items(of: id)[0]]
        #expect(simd_distance(model.list.segment(item.segments.lowerBound).0, fresh.segment(freshItem.segments.lowerBound).0) < 1e-5)

        if let renderer, let other = PlanRenderer() {
            renderer.update(model.list, delta: try #require(model.delta(since: uploaded)))
            #expect(renderer.fullUploads == 1 && renderer.lastUploadBytes == MemoryLayout<PlanDisplayList.Segment>.stride)
            other.setDisplayList(model.list)
            let a = try render(model.list, renderer: renderer, center: .zero, scale: 40, width: 200, height: 200)
            let b = try render(model.list, renderer: other, center: .zero, scale: 40, width: 200, height: 200)
            #expect(a.pixels == b.pixels)
        }

        // A class edit rebuilds (off the main thread).
        var classes = store.document.classes
        classes[StageClass.noneID]?.color = StageColor(red: 1, green: 0, blue: 0)
        _ = try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(classes: classes), actionName: "Class"))
        request()
        await model.settle()
        #expect(model.buildCount == 2 && model.delta(since: uploaded) == nil)
        // And edits after it are in place again.
        _ = try store.apply(DeleteNodesCommand([id]))
        request()
        #expect(model.buildCount == 2 && model.updateCount == 2 && model.list.items(of: id).isEmpty)
    }

    /// Renders `list` into a texture and returns the pixels (BGRA) and GPU time.
    func render(_ list: PlanDisplayList, renderer: PlanRenderer, center: SIMD2<Double>, scale: Double,
                width: Int, height: Int, selected: [Int] = []) throws -> (pixels: [UInt8], gpu: Double, cpu: Double) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: d))
        let queue = try #require(renderer.device.makeCommandQueue())
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let buffer = try #require(queue.makeCommandBuffer())
        let start = Date()
        renderer.encode(PlanFrame(center: center, scale: scale, pixelSize: SIMD2(Double(width), Double(height)), pixelScale: 2,
                                  selectedItems: selected), into: buffer, pass: pass)
        buffer.commit()
        buffer.waitUntilCompleted()
        let cpu = Date().timeIntervalSince(start)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return (pixels, buffer.gpuEndTime - buffer.gpuStartTime, cpu)
    }

    @Test func drawsStrokesWhereTheyAreAndHighlightsTheSelection() throws {
        guard let renderer = PlanRenderer() else { return }   // no Metal device on this machine
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "L")]
        // A horizontal line through the middle of the view, white; a tiny one far away (culled).
        try doc.insert(StageNode(name: "Line", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(-1, 0), end: SIMD2(1, 0))], strokeColor: .white))),
                                 layerID: doc.layers[0].id))
        let list = PlanDisplayList.build(doc, projection: .top)
        renderer.setDisplayList(list)
        // 100 × 100 pixels, 20 pixels per metre (10 points × 2).
        let (pixels, _, _) = try render(list, renderer: renderer, center: .zero, scale: 10, width: 100, height: 100)
        func pixel(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
            let i = (y * 100 + x) * 4
            return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
        }
        #expect(pixel(50, 50).w > 200 && pixel(50, 50).x > 200)       // on the line, opaque white
        #expect(pixel(40, 49).w > 100 || pixel(40, 50).w > 100)
        #expect(pixel(50, 40).w == 0 && pixel(80, 50).w == 0)        // above it, and past its end (x = 1 m → pixel 70)
        let (selected, _, _) = try render(list, renderer: renderer, center: .zero, scale: 10, width: 100, height: 100, selected: [0])
        let i = (50 * 100 + 50) * 4
        // Selection blue: blue channel (B in BGRA) well above red.
        #expect(selected[i] > selected[i + 2])
    }

    /// Timing for the report: `DRAFTING_PERF=1 swift test -c release --filter PlanRendererTests`.
    /// Imports a 150,000-LINE DXF (the I-04 perf file), merges it, builds the display list and
    /// renders 2400 × 1600 frames at fit-all, mid and close zoom.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAFTING_PERF"] != nil))
    func bigDXFEndToEnd() async throws {
        let renderer = try #require(PlanRenderer())
        var text = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1032\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
        text.reserveCapacity(25_000_000)
        var h = 0x100
        for i in 0..<150_000 {
            h += 1
            let x = Double(i % 500) * 100, y = Double(i / 500) * 100
            text += "0\nLINE\n5\n\(String(h, radix: 16))\n8\nL\(i % 20)\n10\n\(x)\n20\n\(y)\n30\n0.0\n11\n\(x + 500)\n21\n\(y + 300)\n31\n0.0\n"
        }
        text += "0\nENDSEC\n0\nEOF\n"
        let clock = ContinuousClock()
        var result: ImportResult?
        let importTime = try clock.measure { result = try DXFImporter.importData(Data(text.utf8), fileName: "big.dxf") }
        var doc = StageDocument()
        var imported = try #require(result)
        try ImportFinisher.finish(&imported, options: ImportOptions())
        let mergeTime = try clock.measure { _ = try ImportMergeCommand(imported, options: ImportOptions()).apply(to: &doc) }
        let model = PlanSceneModel()
        let buildStart = clock.now
        model.request(doc, key: .init(revision: 1, projection: .top, cornersVersion: 0), corners: [:])
        await model.settle()
        let buildTime = clock.now - buildStart
        let list = model.list
        #expect(list.segments.count == 150_000)
        let uploadTime = clock.measure { renderer.setDisplayList(list) }
        let b = try #require(list.bounds)
        let fit = 2400 / 2 / (b.max.x - b.min.x) * 0.9
        var lines: [String] = []
        for (label, scale) in [("fit-all", fit), ("mid", fit * 8), ("close", fit * 64)] {
            var gpu: [Double] = [], cpu: [Double] = []
            for k in 0..<10 {
                let center = (b.min + b.max) / 2 + SIMD2(Double(k) * 0.5, 0)
                let r = try render(list, renderer: renderer, center: center, scale: scale, width: 2400, height: 1600)
                gpu.append(r.gpu); cpu.append(r.cpu)
            }
            lines.append(String(format: "%@ GPU %.2f ms (median), frame %.2f ms", label, gpu.sorted()[5] * 1000, cpu.sorted()[5] * 1000))
        }
        // Picking and snapping on the imported document.
        let settings = SnapSettings(enabledKinds: [.endpoint, .intersection, .midpoint, .center, .grid], tolerance: 0.05,
                                    grid: SnapGrid(spacing: 0.5), ranking: .priorityThenDistance)
        let snapTime = clock.measure { for k in 0..<100 { _ = list.snap(SIMD2(Double(k) * 0.37, 12.3), document: doc, settings: settings) } }
        print("D2-01 big DXF (150k LINE): import \(importTime), merge \(mergeTime), display list \(buildTime), upload \(uploadTime); "
              + lines.joined(separator: "; ") + "; 100 snaps \(snapTime)")
    }

    /// PERF-02 through the app path: a store with the 150,000-line plan, one move, the model's
    /// in-place update and the renderer's partial upload (`DRAFTING_PERF=1`, release).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAFTING_PERF"] != nil))
    func bigPlanEditInPlace() async throws {
        let renderer = try #require(PlanRenderer())
        var doc = StageDocument()
        doc.layers = (0..<20).map { DesignLayer(name: "L\($0)") }
        for i in 0..<150_000 {
            let x = Double(i % 500) * 0.1, y = Double(i / 500) * 0.1
            try doc.insert(StageNode(name: "Line", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(x, y), end: SIMD2(x + 0.5, y + 0.3))]))),
                                     layerID: doc.layers[i % 20].id))
        }
        let store = DocumentStore(document: doc)
        let model = PlanSceneModel()
        model.follow(store)
        func request() { model.request(store.document, key: .init(revision: store.revision, projection: .top, cornersVersion: 0), corners: [:]) }
        request()
        await model.settle()
        renderer.setDisplayList(model.list)
        let fullBytes = renderer.lastUploadBytes
        var uploaded = model.version
        var updates: [Duration] = [], uploads: [Duration] = []
        let clock = ContinuousClock()
        for k in 0..<20 {
            let id = store.document.sceneRootIDs[k * 1000]
            _ = try store.apply(try #require(Drafting.translateCommand([id], by: SIMD3(0.05, 0, 0), in: store.document)))
            request()
            updates.append(try #require(model.lastUpdateDuration))
            let delta = try #require(model.delta(since: uploaded))
            uploads.append(clock.measure { renderer.update(model.list, delta: delta) })
            uploaded = model.version
        }
        #expect(model.buildCount == 1 && model.updateCount == 20 && renderer.fullUploads == 1)
        let median = { (d: [Duration]) in d.sorted()[d.count / 2] }
        print("PERF-02 plan edit through the app (150k lines): in-place update median \(median(updates)), "
              + "upload median \(median(uploads)) (\(renderer.lastUploadBytes) bytes; a full upload is \(fullBytes) bytes)")
    }
}
