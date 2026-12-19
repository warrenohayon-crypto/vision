import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

/// PERF-02: plain curve nodes (DXF lines …) are merged into chunk meshes per layer, colour and line
/// weight; an edit rebuilds only the chunks it touches; picking and selection work per curve.
@MainActor
@Suite("Merged curves (PERF-02)")
struct CurveBatchTests {
    static func line(_ i: Int, layer: LayerID?, classID: ClassID = StageClass.noneID) -> StageNode {
        let x = Double(i % 100) * 0.5, y = Double(i / 100) * 0.5
        return StageNode(name: "Line \(i)", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(x, y), end: SIMD2(x + 0.3, y + 0.2))]))),
                         layerID: layer, classID: classID)
    }

    /// `lines` line nodes on three layers, a group holding an arc and a polyline, a text, a truss.
    static func drawing(lines: Int = 1_000) throws -> StageDocument {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "A"), DesignLayer(name: "B", elevation: 1), DesignLayer(name: "C", color: StageColor(red: 1, green: 0, blue: 0))]
        let red = StageClass(name: "Red", color: StageColor(red: 1, green: 0.1, blue: 0.1))
        doc.classes.upsert(red)
        for i in 0..<lines {
            try doc.insert(line(i, layer: doc.layers[i % 3].id, classID: i % 10 == 0 ? red.id : StageClass.noneID))
        }
        let group = StageNode(name: "Group", kind: .group, transform: StageTransform(translation: [100, 0, 0]), layerID: doc.layers[0].id)
        try doc.insert(group)
        try doc.insert(StageNode(name: "Arc", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.arc(center: .zero, radius: 2, startAngle: 0, endAngle: 90)]))),
                                 layerID: doc.layers[0].id), into: .node(group.id))
        try doc.insert(StageNode(name: "Poly", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.polyline(points: [[0, 0], [1, 0], [1, 1]], isClosed: true)], lineWeight: 0.5))),
                                 transform: StageTransform(translation: [0, 5, 0]), layerID: doc.layers[0].id), into: .node(group.id))
        try doc.insert(StageNode(name: "Text", kind: .annotation(Annotation(text: "Hello", textHeight: 0.2)), layerID: doc.layers[0].id))
        try doc.insert(StageNode(name: "Truss", kind: .parametric(ParametricObject(typeID: .truss, parameters: ["length": .length(3)])),
                                 transform: StageTransform(translation: [0, -5, 6]), layerID: doc.layers[0].id))
        return doc
    }

    static func attached(_ doc: StageDocument) -> (DocumentStore, DocumentRenderer) {
        let store = DocumentStore(document: doc)
        let renderer = DocumentRenderer()
        renderer.attach(to: store)
        return (store, renderer)
    }

    /// The curve layer of an incrementally updated renderer must equal a fresh build's.
    static func expectCurvesMatchFreshBuild(_ renderer: DocumentRenderer, _ doc: StageDocument, _ context: String,
                                            sourceLocation: SourceLocation = #_sourceLocation) {
        let fresh = DocumentRenderer(options: renderer.options)
        fresh.load(doc)
        let a = renderer.curves.members, b = fresh.curves.members
        #expect(Set(a.keys) == Set(b.keys), "\(context): batched sets differ", sourceLocation: sourceLocation)
        var bad = 0
        for (id, x) in a {
            guard let y = b[id] else { continue }
            let same = x.key == y.key && x.visible == y.visible && x.points.count == y.points.count
                && zip(x.points, y.points).allSatisfy { simd_distance($0, $1) < 1e-4 }
            if !same {
                bad += 1
                if bad <= 3 { Issue.record("\(context): \(doc.node(id)?.name ?? "?") differs: \(x) vs \(y)", sourceLocation: sourceLocation) }
            }
        }
        #expect(bad == 0, sourceLocation: sourceLocation)
        // Drawn segments: the chunks hold exactly the visible members.
        #expect(renderer.curves.drawnSegmentCount == fresh.curves.drawnSegmentCount, "\(context): drawn segments", sourceLocation: sourceLocation)
        for id in a.keys { #expect(renderer.entity(for: id) == nil, sourceLocation: sourceLocation) }
        expectMatchesFreshBuild(renderer, doc, context, sourceLocation: sourceLocation)
    }

    @Test func plainCurvesHaveNoEntityAndAreMergedPerBucket() throws {
        let doc = try Self.drawing(lines: 1_000)
        let renderer = DocumentRenderer()
        renderer.load(doc)
        #expect(renderer.batchedCurveCount == 1_002)
        // Text and truss keep their entities; the group too (it has children).
        #expect(renderer.statistics.nodeEntities == 3)
        #expect(renderer.entity(for: doc.id(named: "Text")) != nil)
        #expect(renderer.entity(for: doc.id(named: "Line 1")) == nil)
        #expect(renderer.isBatchedCurve(doc.id(named: "Line 1")))
        // Buckets: 3 layers × (plain, red class) + the weighted polyline; one chunk each at this size.
        #expect(renderer.curveChunkCount == 7)
        var entities = 0
        renderer.root.visit { _ in entities += 1 }
        #expect(entities < 40, "\(entities) entities")
        // The group's curves are where the group puts them (layer elevation of the root, group offset).
        let arc = try #require(renderer.curveBounds(of: doc.id(named: "Arc")))
        #expect(abs(arc.min.x - 100) < 0.05 && abs(arc.max.x - 102) < 0.05)
        let lineB = try #require(renderer.curveBounds(of: doc.id(named: "Line 1")))   // layer B, 1 m up
        #expect(abs(lineB.center.z - 1) < 1e-3)
    }

    @Test func oneEditRebuildsOneChunk() throws {
        let (store, renderer) = Self.attached(try Self.drawing(lines: 10_000))
        // 10,000 lines on 3 layers × 2 colours: chunks are capped, so no chunk holds a whole layer.
        #expect(renderer.curveChunkCount > 6)
        let id = store.document.id(named: "Line 42")
        var t = try #require(store.document.node(id)).transform
        t.translation.x += 0.25
        _ = try store.apply(SetTransformsCommand.setTransform(t, of: id))
        #expect(renderer.statistics.lastUpdateCurveNodes == 1)
        #expect(renderer.statistics.lastUpdateCurveChunkBuilds == 1)
        #expect(renderer.statistics.lastUpdateCurveSegments <= CurveBatchLayer.maxSegmentsPerChunk)
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        // A shape edit: one chunk too.
        _ = try store.apply(EditNodeCommand(id) { $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: [.circle(center: .zero, radius: 1)]))) })
        #expect(renderer.statistics.lastUpdateCurveChunkBuilds == 1)
        // An unrelated table edit rebuilds nothing.
        _ = try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: store.document.materials), actionName: "x"))
        #expect(renderer.statistics.lastUpdateCurveChunkBuilds == 0)
        Self.expectCurvesMatchFreshBuild(renderer, store.document, "after edits")
    }

    @Test func layerAndClassEditsRebuildOnlyTheirChunks() throws {
        let (store, renderer) = Self.attached(try Self.drawing(lines: 3_000))
        let chunksBefore = renderer.curveChunkCount
        let c = store.document.layers[2].id
        _ = try store.apply(SetDocumentTablesCommand.editLayer(c, in: store.document) { $0.isVisible = false })
        #expect(renderer.statistics.lastUpdateCurveChunkBuilds < chunksBefore)
        #expect(renderer.statistics.lastUpdateCurveNodes < 1_500)
        #expect(renderer.curves.members[store.document.id(named: "Line 2")]?.visible == false)
        Self.expectCurvesMatchFreshBuild(renderer, store.document, "layer hidden")
        _ = try store.apply(SetDocumentTablesCommand.editLayer(c, in: store.document) { $0.isVisible = true; $0.elevation = 2 })
        Self.expectCurvesMatchFreshBuild(renderer, store.document, "layer raised")
        let red = try #require(store.document.classes.first { $0.name == "Red" }).id
        _ = try store.apply(SetDocumentTablesCommand.editClass(red, in: store.document) { $0.color = StageColor(red: 0, green: 0, blue: 1); $0.lineWeight = 0.7 })
        #expect(renderer.statistics.lastUpdateCurveNodes == 302)   // the 300 red lines, and the 2 nested curves (always re-checked)
        Self.expectCurvesMatchFreshBuild(renderer, store.document, "class recoloured")
    }

    @Test func randomEditsMatchAFreshBuild() throws {
        var rng = SeededGenerator(seed: 7)
        let (store, renderer) = Self.attached(try Self.drawing(lines: 600))
        let group = store.document.id(named: "Group")
        for step in 0..<60 {
            let doc = store.document
            let lines = doc.sceneRootIDs.filter { doc.node($0)?.name.hasPrefix("Line") == true }
            let id = lines[Int.random(in: 0..<lines.count, using: &rng)]
            switch step % 9 {
            case 0:
                var t = doc.node(id)!.transform
                t.translation += SIMD3(Double.random(in: -1...1, using: &rng), Double.random(in: -1...1, using: &rng), 0)
                _ = try store.apply(SetTransformsCommand.setTransform(t, of: id))
            case 1:
                _ = try store.apply(RemoveSubtreeCommand(id))
            case 2:
                _ = try store.apply(InsertNodeCommand(Self.line(1_000 + step, layer: doc.layers[step % 3].id)))
            case 3:
                _ = try store.apply(EditNodeCommand(id) { $0.isVisible.toggle() })
            case 4:
                _ = try store.apply(EditNodeCommand(id) {
                    guard case .geometry(var g) = $0.kind else { return }
                    g.curves?.strokeColor = StageColor(red: 0, green: 1, blue: 0)
                    $0.kind = .geometry(g)
                })
            case 5:
                // Moving the group moves its curves.
                var t = doc.node(group)!.transform
                t.translation.y += 0.5
                _ = try store.apply(SetTransformsCommand.setTransform(t, of: group))
            case 6:
                // A curve node that gets a child is drawn on its own (and back when the child leaves).
                _ = try store.apply(InsertNodeCommand(StageNode(name: "Child \(step)", kind: .group), into: .node(id)))
            case 7:
                if let child = doc.nodes.values.first(where: { $0.name.hasPrefix("Child") }) {
                    _ = try store.apply(RemoveSubtreeCommand(child.id))
                }
            default:
                _ = try store.apply(MoveNodeCommand(id, to: .node(group)))
            }
            if step % 3 == 2 { try store.undo() }
            Self.expectCurvesMatchFreshBuild(renderer, store.document, "step \(step)")
        }
        while store.canUndo { try store.undo() }
        Self.expectCurvesMatchFreshBuild(renderer, store.document, "all undone")
    }

    @Test func pickingFindsTheCurveWithoutCollision() throws {
        let (store, renderer) = Self.attached(try Self.drawing(lines: 1_000))
        let id = store.document.id(named: "Line 0")   // (0,0)→(0.3,0.2) on layer A
        // A ray from above onto the middle of the line.
        let hit = try #require(renderer.pickCurve(rayOrigin: [0.15, 0.1, 10], direction: [0, 0, -1]))
        #expect(hit.id == id)
        #expect(abs(hit.distance - 10) < 0.05)
        #expect(renderer.pickCurve(rayOrigin: [0.15, 0.35, 10], direction: [0, 0, -1], tolerance: 0.01, angularTolerance: 0) == nil)
        #expect(renderer.pickCurve(near: [0.15, 0.1, 0], tolerance: 0.02) == id)
        // A chunk entity is the tap target, not a node.
        let chunk = try #require(renderer.curves.entity.children.first)
        #expect(renderer.isCurveChunk(chunk))
        #expect(renderer.nodeID(for: chunk) == nil)
        #expect(chunk.components[CollisionComponent.self] != nil)
        // Hidden curves are not picked.
        _ = try store.apply(EditNodeCommand(id) { $0.isVisible = false })
        #expect(renderer.pickCurve(near: [0.15, 0.1, 0], tolerance: 0.02) == nil)
    }

    @Test func selectingABatchedCurveOutlinesIt() throws {
        let (store, renderer) = Self.attached(try Self.drawing(lines: 100))
        let id = store.document.id(named: "Line 5")
        renderer.setSelection([id])
        let h = try #require(renderer.highlights[id])
        #expect(h.parent === renderer.curves.entity)
        var t = try #require(store.document.node(id)).transform
        t.translation.x += 3
        _ = try store.apply(SetTransformsCommand.setTransform(t, of: id))
        let moved = try #require(renderer.highlights[id])
        #expect(moved.components[HighlightComponent.self]?.bounds == renderer.curveBounds(of: id))
        _ = try store.apply(RemoveSubtreeCommand(id))
        #expect(renderer.highlights[id] == nil)
    }

    @Test func symbolCurvesAreMergedInTheTemplate() throws {
        var doc = StageDocument()
        let symbol = SymbolDefinition(name: "Block")
        try doc.addSymbol(symbol)
        for i in 0..<5_000 { try doc.insert(Self.line(i, layer: nil), into: .symbol(symbol.id)) }
        for k in 0..<3 {
            try doc.insert(StageNode(name: "Insert \(k)", kind: .symbolInstance(SymbolInstance(symbolID: symbol.id)),
                                     transform: StageTransform(translation: [Double(k) * 60, 0, 0])))
        }
        let renderer = DocumentRenderer()
        renderer.load(doc)
        var entities = 0
        renderer.root.visit { _ in entities += 1 }
        #expect(entities < 40, "\(entities) entities for 3 inserts of a 5,000-line block")
        let template = try #require(renderer.templates[symbol.id])
        #expect(template.entity.children.count == 2)   // 5,000 segments: two chunks
        #expect(!template.bounds.isEmpty)
    }

    @Test func batchingCanBeTurnedOff() throws {
        let doc = try Self.drawing(lines: 50)
        let renderer = DocumentRenderer(options: RenderOptions(batchCurves: false))
        renderer.load(doc)
        #expect(renderer.batchedCurveCount == 0)
        #expect(renderer.entity(for: doc.id(named: "Line 1")) != nil)
    }
}

/// FIX-C (review #1): presentation visibility overrides must reach the merged curve chunks, which
/// have no entity for the overlay to enable or disable.
@MainActor
@Suite("Merged curves follow visibility overrides")
struct CurveBatchOverrideTests {
    @Test func layerClassAndNodeOverridesHideAndReshowBatchedCurves() throws {
        let doc = try CurveBatchTests.drawing(lines: 30)
        let (store, renderer) = CurveBatchTests.attached(doc)
        let before = renderer.curves.drawnSegmentCount
        #expect(before > 0)

        // Every layer hidden: nothing drawn, nested curves (Arc, Poly in Group) included.
        var layers: [LayerID: Bool] = [:]
        for l in doc.layers { layers[l.id] = false }
        renderer.setVisibilityOverrides(VisibilityOverrides(layers: layers))
        #expect(renderer.curves.drawnSegmentCount == 0, "drawn \(renderer.curves.drawnSegmentCount) of \(before) with every layer hidden")

        // Back to the document as it is.
        renderer.setVisibilityOverrides(.none)
        #expect(renderer.curves.drawnSegmentCount == before)
        CurveBatchTests.expectCurvesMatchFreshBuild(renderer, store.document, "after clearing overrides")

        // One node hidden.
        let line = doc.id(named: "Line 1")
        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [line: false]))
        #expect(renderer.curves.members[line]?.visible == false)
        #expect(renderer.curves.drawnSegmentCount < before)

        // A class hidden: its lines go, the others stay.
        let red = try #require(doc.classes.values.first { $0.name == "Red" })
        renderer.setVisibilityOverrides(VisibilityOverrides(classes: [red.id: false]))
        #expect(renderer.curves.members[line]?.visible == true)
        #expect(renderer.curves.members[doc.id(named: "Line 0")]?.visible == false)

        // Hiding the group hides the curves nested in it.
        renderer.setVisibilityOverrides(VisibilityOverrides(nodes: [doc.id(named: "Group"): false]))
        #expect(renderer.curves.members[doc.id(named: "Arc")]?.visible == false)
        #expect(renderer.curves.members[doc.id(named: "Poly")]?.visible == false)

        renderer.setVisibilityOverrides(.none)
        CurveBatchTests.expectCurvesMatchFreshBuild(renderer, store.document, "after the last override")
    }

    /// The document's own layer and class visibility toggles redraw the chunks too.
    @Test func layerAndClassVisibilityEditsRedrawBatchedCurves() throws {
        let doc = try CurveBatchTests.drawing(lines: 30)
        let (store, renderer) = CurveBatchTests.attached(doc)
        let before = renderer.curves.drawnSegmentCount
        var tables = DocumentTablesEdit(layers: store.document.layers.map { var l = $0; l.isVisible = false; return l })
        try store.apply(SetDocumentTablesCommand(tables, actionName: "Hide layers"))
        #expect(renderer.curves.drawnSegmentCount == 0)
        try store.undo()
        #expect(renderer.curves.drawnSegmentCount == before)
        var classes = store.document.classes
        let red = try #require(classes.values.first { $0.name == "Red" })
        classes[red.id]?.isVisible = false
        tables = DocumentTablesEdit(classes: classes)
        try store.apply(SetDocumentTablesCommand(tables, actionName: "Hide class"))
        #expect(renderer.curves.members[doc.id(named: "Line 0")]?.visible == false)
        CurveBatchTests.expectCurvesMatchFreshBuild(renderer, store.document, "class hidden")
    }
}
