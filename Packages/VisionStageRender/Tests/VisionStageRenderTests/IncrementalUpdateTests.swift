import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

@MainActor
@Suite("Document renderer: incremental updates")
struct IncrementalUpdateTests {
    let store: DocumentStore
    let renderer: DocumentRenderer

    init() throws {
        store = DocumentStore(document: try SampleDocuments.demoRig(), undoLimit: 10_000)
        renderer = DocumentRenderer()
        renderer.attach(to: store)
    }

    var doc: StageDocument { store.document }

    private func contents() -> [NodeID: ObjectIdentifier] {
        var out: [NodeID: ObjectIdentifier] = [:]
        for id in doc.sceneNodeIDs() { if let c = renderer.contentEntity(for: id) { out[id] = ObjectIdentifier(c) } }
        return out
    }

    @Test func transformEditWritesTheTransformOnly() throws {
        let deck = doc.id(named: "Main deck")
        let before = contents()
        let entity = renderer.entity(for: deck)
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [1, 5, 0], rotationAboutZDegrees: 15), of: deck))
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        #expect(renderer.statistics.lastUpdateTransformWrites == 1)
        #expect(contents() == before)
        #expect(renderer.entity(for: deck) === entity)
        expectTransformsMatchDocument(renderer, doc)
        expectMatchesFreshBuild(renderer, doc, "after move")
    }

    @Test func movingAGroupMovesItsUnlistedChildrenAndTheirBeams() throws {
        let group = doc.id(named: "Front fixtures")
        let beamsBefore = renderer.beamLayer.lastBeams.map(\.apex)
        var t = doc.node(group)!.transform
        t.translation += [2, 0, 0]
        let change = try store.apply(SetTransformsCommand.setTransform(t, of: group))
        #expect(change.changed == [group])          // the fixtures are not listed …
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        expectTransformsMatchDocument(renderer, doc)  // … but follow through the hierarchy
        let moved = zip(beamsBefore, renderer.beamLayer.lastBeams.map(\.apex)).filter { simd_distance($0, $1) > 1e-4 }
        #expect(moved.count == 10)                   // the front fixtures' beams moved with them
        expectMatchesFreshBuild(renderer, doc, "after group move")
    }

    @Test func geometryEditRebuildsThatNodeOnly() throws {
        let deck = doc.id(named: "Main deck")
        let before = contents()
        try store.apply(SetNodeValuesCommand.setParameter("width", to: .length(16), of: [deck]))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        let after = contents()
        #expect(after[deck] != before[deck])
        for (id, c) in before where id != deck { #expect(after[id] == c) }
        #expect(abs(renderer.contentEntity(for: deck)!.visualBounds(relativeTo: nil).extents.x - 16) < 0.1)
        expectMatchesFreshBuild(renderer, doc, "after width")
        // A change that ends up equal (set the same value again) rebuilds nothing.
        try store.apply(SetNodeValuesCommand.setParameter("width", to: .length(16), of: [deck]))
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
    }

    @Test func layerVisibilityHidesEverythingOnTheLayer() throws {
        let lighting = doc.layer(named: "Lighting")!.id
        try store.apply(SetDocumentTablesCommand.editLayer(lighting, in: doc) { $0.isVisible = false })
        for (node, _) in doc.fixtures() { #expect(renderer.entity(for: node.id)?.isEnabledInHierarchy == false) }
        #expect(renderer.entity(for: doc.id(named: "Main deck"))?.isEnabledInHierarchy == true)
        #expect(renderer.beamCount == 0)
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        expectMatchesFreshBuild(renderer, doc, "layer hidden")
        try store.undo()
        for (node, _) in doc.fixtures() { #expect(renderer.entity(for: node.id)?.isEnabledInHierarchy == true) }
        #expect(renderer.beamCount == 20)
        expectMatchesFreshBuild(renderer, doc, "layer shown again")
    }

    @Test func classVisibilityHidesOneClassAcrossLayers() throws {
        let wash = doc.stageClass(named: "Lighting-Wash")!.id
        try store.apply(SetDocumentTablesCommand.editClass(wash, in: doc) { $0.isVisible = false })
        for (node, _) in doc.fixtures() {
            #expect(renderer.entity(for: node.id)?.isEnabledInHierarchy == (node.classID != wash), "\(node.name)")
        }
        // The "Rear fixtures" group is itself in the wash class, so its entity is disabled too.
        #expect(renderer.entity(for: doc.id(named: "Rear fixtures"))?.isEnabled == false)
        #expect(renderer.beamCount == 10)
        expectMatchesFreshBuild(renderer, doc, "class hidden")
    }

    @Test func nodeVisibilityAndLayerChangesFollowTheHierarchy() throws {
        let roof = doc.id(named: "Ground-support roof"), truss = doc.id(named: "Front truss")
        try store.apply(SetNodeValuesCommand(.isVisible, false, of: [roof], actionName: "Hide"))
        #expect(renderer.entity(for: truss)?.isEnabledInHierarchy == false)
        try store.undo()
        #expect(renderer.entity(for: truss)?.isEnabledInHierarchy == true)
        // A child on another layer that is hidden disappears on its own.
        let venue = doc.layer(named: "Venue")!.id
        try store.apply(SetLayerCommand(venue, of: [truss], includingDescendants: false))
        try store.apply(SetDocumentTablesCommand.editLayer(venue, in: doc) { $0.isVisible = false })
        #expect(renderer.entity(for: truss)?.isEnabled == false)
        #expect(renderer.entity(for: roof)?.isEnabled == true)
        expectMatchesFreshBuild(renderer, doc, "child layer hidden")
    }

    @Test func symbolContentEditRebuildsEveryInstance() throws {
        let wedge = doc.symbol(named: "Monitor wedge")!.id
        let instances = doc.nodeIDs { $0.kind.symbolInstance?.symbolID == wedge }
        let before = contents()
        let bigger = StageNode(name: "Cabinet", kind: .parametric(ParametricObject(typeID: .product, parameters: [
            "width": .length(0.6), "height": .length(0.4), "depth": .length(0.5)])))
        try store.apply(InsertNodeCommand(bigger, into: .symbol(wedge)))
        #expect(renderer.statistics.lastUpdateContentBuilds == instances.count)
        for id in instances {
            #expect(contents()[id] != before[id])
            #expect(renderer.contentEntity(for: id)!.visualBounds(relativeTo: nil).extents.y > 0.35)
        }
        expectMatchesFreshBuild(renderer, doc, "symbol content added")
        // Instances still share meshes after the rebuild.
        func meshes(_ id: NodeID) -> [ObjectIdentifier] {
            var out: [ObjectIdentifier] = []
            renderer.contentEntity(for: id)?.visit { if let m = $0.components[ModelComponent.self]?.mesh { out.append(ObjectIdentifier(m)) } }
            return out
        }
        #expect(meshes(instances[0]) == meshes(instances[1]) && !meshes(instances[0]).isEmpty)
        try store.undo()
        expectMatchesFreshBuild(renderer, doc, "symbol content removed")
    }

    @Test func tableEditsRebuildTheNodesThatUseThem() throws {
        // Material: the hall uses Concrete.
        let concrete = doc.materials.first { $0.name == "Concrete" }!
        var materials = doc.materials
        var edited = concrete
        edited.baseColor = StageColor(red: 0.8, green: 0.1, blue: 0.1)
        materials.upsert(edited)
        try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: materials), actionName: "Colour"))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        expectMatchesFreshBuild(renderer, doc, "material edit")
        // Mesh data: the hall mesh grows.
        var meshes = doc.meshes
        let hall = Array(meshes)[0]
        meshes.upsert(SampleDocuments.boxMesh(id: hall.id, name: hall.name, size: [50, 30, 14]))
        try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(meshes: meshes), actionName: "Reimport"))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        #expect(abs(renderer.contentEntity(for: doc.id(named: "Hall"))!.visualBounds(relativeTo: nil).extents.x - 50) < 0.01)
        expectMatchesFreshBuild(renderer, doc, "mesh edit")
        // Class colour: the accent of the deck's class.
        let deckClass = doc.stageClass(named: "Deck")!.id
        try store.apply(SetDocumentTablesCommand.editClass(deckClass, in: doc) { $0.color = StageColor(red: 1, green: 0, blue: 0) })
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        expectMatchesFreshBuild(renderer, doc, "class colour")
        try store.undo(); try store.undo(); try store.undo()
        expectMatchesFreshBuild(renderer, doc, "undone")
    }

    @Test func deleteUndoAndReplace() throws {
        let roof = doc.id(named: "Ground-support roof")
        let subtree = doc.subtreeIDs(of: roof)
        try store.apply(RemoveSubtreeCommand(roof))
        for id in subtree { #expect(renderer.entity(for: id) == nil) }
        expectMatchesFreshBuild(renderer, doc, "deleted")
        try store.undo()
        for id in subtree { #expect(renderer.entity(for: id) != nil) }
        expectMatchesFreshBuild(renderer, doc, "undeleted")
        try store.redo()
        expectMatchesFreshBuild(renderer, doc, "redeleted")

        let builds = renderer.statistics.fullBuilds
        store.replaceDocument(try SampleDocuments.demoRig())
        #expect(renderer.statistics.fullBuilds == builds + 1)
        expectMatchesFreshBuild(renderer, doc, "replaced")
    }

    @Test func movesBetweenParentsSceneAndSymbols() throws {
        let truss = doc.id(named: "Front truss"), deck = doc.id(named: "Main deck")
        try store.apply(MoveNodeCommand(truss, to: .node(deck)))
        #expect(renderer.entity(for: truss)?.parent === renderer.entity(for: deck))
        expectMatchesFreshBuild(renderer, doc, "moved under deck")
        try store.apply(MoveNodeCommand(truss, to: .scene))
        #expect(renderer.entity(for: truss)?.parent === renderer.root)
        expectMatchesFreshBuild(renderer, doc, "moved to scene")
        // Into a symbol: the node leaves the scene and becomes part of every instance.
        let wedge = doc.symbol(named: "Monitor wedge")!.id
        let group = doc.id(named: "Rear fixtures")
        try store.apply(MoveNodeCommand(group, to: .symbol(wedge)))
        for id in doc.subtreeIDs(of: group) { #expect(renderer.entity(for: id) == nil) }
        expectMatchesFreshBuild(renderer, doc, "moved into symbol")
        try store.undo()
        for id in doc.subtreeIDs(of: group) { #expect(renderer.entity(for: id) != nil) }
        expectMatchesFreshBuild(renderer, doc, "moved back out")
    }

    @Test func dragThenCancelRestoresTheTransform() throws {
        let deck = doc.id(named: "Main deck")
        let start = renderer.entity(for: deck)!.transform.matrix
        for i in 1...5 {
            try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [Double(i) * 0.1, 4, 0]), of: deck),
                            coalescingKey: "drag")
        }
        #expect(renderer.entity(for: deck)!.transform.matrix != start)
        try store.cancelCoalescing()
        #expect(renderer.entity(for: deck)!.transform.matrix == start)
        expectMatchesFreshBuild(renderer, doc, "cancelled drag")
    }

    @Test func selectionHighlightFollowsRebuildsAndRemoval() throws {
        let deck = doc.id(named: "Main deck")
        renderer.setSelection([deck])
        func highlight() -> Entity? { renderer.entity(for: deck)?.children.first { $0.name == RenderEntityName.selection } }
        let h = try #require(highlight())
        #expect(h.components[CollisionComponent.self] == nil)
        // A move keeps the same outline (it is a child of the node entity).
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [3, 4, 0]), of: deck))
        #expect(highlight() === h)
        // A geometry change redraws it around the new bounds.
        try store.apply(SetNodeValuesCommand.setParameter("width", to: .length(20), of: [deck]))
        let h2 = try #require(highlight())
        #expect(h2 !== h)
        #expect(h2.visualBounds(relativeTo: renderer.entity(for: deck)).extents.x > 20)
        // The outline does not count as content or collision.
        #expect(renderer.contentEntity(for: deck)?.children.contains { $0.name == RenderEntityName.selection } != true)
        // Deleting the node removes it; undo brings it back because the node is still selected.
        try store.apply(RemoveSubtreeCommand(deck))
        #expect(renderer.highlights[deck] == nil)
        try store.undo()
        #expect(highlight() != nil)
        renderer.setSelection([])
        #expect(highlight() == nil)
    }

    @Test func displayScaleGrowsSmallHitBoxesButNotStructuralParts() throws {
        let spot = doc.fixtures()[0].node.id, roof = doc.id(named: "Ground-support roof")
        func smallestSide(_ id: NodeID) -> Float {
            let c = renderer.contentEntity(for: id)!.components[CollisionComponent.self]!
            return c.shapes.map { $0.bounds.extents.min() }.min()!
        }
        let roofBefore = smallestSide(roof)
        renderer.setDisplayScale(1.0 / 50)   // 3 cm real = 1.5 model metres
        #expect(smallestSide(spot) >= 1.5 - 1e-3)
        #expect(abs(smallestSide(roof) - roofBefore) < 1e-4)
    }

    // MARK: Randomized

    @Test(arguments: [1, 7, 2026] as [UInt64])
    func randomEditsMatchAFreshBuild(seed: UInt64) throws {
        var rng = SeededGenerator(seed: seed)
        let wedge = doc.symbol(named: "Monitor wedge")!.id
        let hallMesh = Array(doc.meshes)[0].id
        var steps = 0, applied = 0
        while steps < 120 {
            // Checks the state the previous step left (including undo, redo and drags, which `continue`).
            expectMatchesFreshBuild(renderer, doc, "seed \(seed) step \(steps)")
            expectTransformsMatchDocument(renderer, doc)
            steps += 1
            let d = doc
            let scene = d.sceneNodeIDs()
            let roll = Int.random(in: 0..<100, using: &rng)
            do {
                if roll < 12 { _ = try store.undo(); continue }
                if roll < 18 { _ = try store.redo(); continue }
                guard let target = scene.randomElement(using: &rng) else { continue }
                let command: any DocumentCommand
                switch roll {
                case 18..<38:
                    let t = StageTransform(translation: [Double.random(in: -5...5, using: &rng), Double.random(in: -5...5, using: &rng),
                                                         Double.random(in: 0...3, using: &rng)],
                                           rotationAboutZDegrees: Double.random(in: 0...360, using: &rng))
                    command = SetTransformsCommand.setTransform(t, of: target)
                case 38..<44:
                    command = SetNodeValuesCommand.setParameter("width", to: .length(Double.random(in: 1...10, using: &rng)),
                                                                of: scene.filter { d.node($0)?.kind.parametric != nil })
                case 44..<50:
                    command = SetNodeValuesCommand(.isVisible, !(d.node(target)!.isVisible), of: [target], actionName: "Visibility")
                case 50..<55:
                    let layer = d.layers.randomElement(using: &rng)!
                    command = try SetDocumentTablesCommand.editLayer(layer.id, in: d) {
                        if Bool.random(using: &rng) { $0.isVisible.toggle() } else { $0.elevation = Double.random(in: 0...2, using: &rng) }
                    }
                case 55..<60:
                    let cls = Array(d.classes).randomElement(using: &rng)!
                    command = try SetDocumentTablesCommand.editClass(cls.id, in: d) {
                        if Bool.random(using: &rng) { $0.isVisible.toggle() } else { $0.color = StageColor(red: .random(in: 0...1, using: &rng), green: 0.5, blue: 0.5) }
                    }
                case 60..<66:
                    command = RemoveSubtreeCommand(target)
                case 66..<74:
                    let parents: [NodeParent] = [.scene, .node(target), .symbol(wedge)]
                    let parent = parents.randomElement(using: &rng)!
                    let kinds: [NodeKind] = [
                        .group,
                        .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(2)])),
                        .fixture(FixtureData(catalogProductID: "robe-megapointe")),
                        .geometry(.mesh(MeshReference(meshID: hallMesh))),
                        .symbolInstance(SymbolInstance(symbolID: wedge)),
                        .focusPoint(FocusPoint()),
                    ]
                    let layer = parent == .scene ? d.layers.randomElement(using: &rng)!.id : nil
                    command = InsertNodeCommand(StageNode(name: "New", kind: kinds.randomElement(using: &rng)!,
                                                          transform: StageTransform(translation: [0, 1, 0.5]), layerID: layer),
                                                into: parent)
                case 74..<82:
                    let parents: [NodeParent] = [.scene, .node(scene.randomElement(using: &rng)!), .symbol(wedge)]
                    command = MoveNodeCommand(target, to: parents.randomElement(using: &rng)!)
                case 82..<88:
                    command = SetLayerCommand(d.layers.randomElement(using: &rng)!.id, of: [target],
                                              includingDescendants: Bool.random(using: &rng))
                case 88..<93:
                    command = SetNodeValuesCommand.setClass(Array(d.classes).randomElement(using: &rng)!.id, of: [target])
                case 93..<97:
                    var meshes = d.meshes
                    meshes.upsert(SampleDocuments.boxMesh(id: hallMesh, name: "Hall",
                                                          size: [Float.random(in: 2...40, using: &rng), 30, 12]))
                    command = SetDocumentTablesCommand(DocumentTablesEdit(meshes: meshes), actionName: "Mesh")
                default:
                    for i in 0..<3 {
                        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [Double(i), 0, 0]), of: target),
                                        coalescingKey: "drag")
                    }
                    if Bool.random(using: &rng) { _ = try store.cancelCoalescing() } else { store.endCoalescing() }
                    continue
                }
                _ = try store.apply(command)
                applied += 1
            } catch {
                continue   // rejected commands (cycles, symbols in use) leave the document unchanged
            }
        }
        #expect(applied > 40)
        expectMatchesFreshBuild(renderer, doc, "seed \(seed) end")
    }
}
