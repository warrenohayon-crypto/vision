import CoreGraphics
import Foundation
import Metal
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

/// Guards for the F-10 optimizations: incremental updates on large stress documents must still equal
/// a fresh build, and the cheap paths must stay cheap (work counters, not timings).
@MainActor
@Suite("Document renderer: performance guards (F-10)")
struct PerformanceGuardTests {
    func attached(_ profile: StressDocuments.Profile, objects: Int = 500, options: RenderOptions = RenderOptions()) throws -> (DocumentStore, DocumentRenderer) {
        let store = DocumentStore(document: try StressDocuments.make(profile, objects: objects), undoLimit: 10_000)
        let renderer = DocumentRenderer(options: options)
        renderer.attach(to: store)
        return (store, renderer)
    }

    func busiestSpan(_ doc: StageDocument) -> NodeID {
        doc.nodeIDs { n in if case .parametric(let p) = n.kind { p.typeID == .truss } else { false } }
            .max { (doc.node($0)?.childIDs.count ?? 0) < (doc.node($1)?.childIDs.count ?? 0) }!
    }

    @Test func aSpanDragTouchesOnlyItsOwnFixturesBeams() throws {
        let (store, renderer) = try attached(.fixtureHeavy)
        let span = busiestSpan(store.document)
        let fixtures = store.document.descendantIDs(of: span).filter { !renderer.beamHints(for: $0).isEmpty }
        #expect(fixtures.count >= 3)
        let total = renderer.beamCount
        let base = store.document.node(span)!.transform
        for s in 1...20 {
            var t = base
            t.translation += SIMD3(Double(s) * 0.05, 0, 0)
            try store.apply(SetTransformsCommand.setTransform(t, of: span), coalescingKey: "drag")
            #expect(renderer.statistics.lastUpdateContentBuilds == 0)
            #expect(renderer.statistics.lastUpdateBeamNodes == store.document.subtreeIDs(of: span).count)
            // Only the touched buckets' slots are written (a small bucket may be rewritten whole).
            #expect(renderer.beamLayer.lastCommitWrites >= fixtures.count)
            #expect(renderer.beamLayer.lastCommitWrites < total / 3, "sample \(s) rewrote \(renderer.beamLayer.lastCommitWrites) of \(total) beams")
        }
        store.endCoalescing()
        expectMatchesFreshBuild(renderer, store.document, "after span drag")
        expectTransformsMatchDocument(renderer, store.document)
    }

    /// Holding a second reference to the store's document makes every store edit copy the node table
    /// (copy-on-write); the renderer must keep only what it needs.
    @Test func theRendererDoesNotRetainTheDocument() throws {
        let (_, renderer) = try attached(.mixed)
        func holdsDocument(_ value: Any, depth: Int = 0) -> Bool {
            if value is StageDocument { return true }
            // The attached store (held weakly) owns the document; that reference is the store's own.
            guard depth < 2, !(value is DocumentStore) else { return false }
            return Mirror(reflecting: value).children.contains { holdsDocument($0.value, depth: depth + 1) }
        }
        #expect(!holdsDocument(renderer))
        #expect(renderer.isLoaded)
    }

    /// `document` reads the attached store's current document (the app's pivot and picking use it).
    @Test func documentIsTheAttachedStoresDocument() throws {
        let (store, renderer) = try attached(.mixed, objects: 100)
        let span = busiestSpan(store.document)
        var t = store.document.node(span)!.transform
        t.translation += SIMD3(1, 0, 0)
        try store.apply(SetTransformsCommand.setTransform(t, of: span))
        #expect(renderer.document?.node(span)?.transform == t)
        #expect(renderer.document?.nodeCount == store.document.nodeCount)

        let loose = DocumentRenderer()
        loose.load(store.document)
        #expect(loose.isLoaded)
        #expect(loose.document == nil)
    }

    @Test func aFocusPointDragReAimsOnlyItsFixtures() throws {
        let (store, renderer) = try attached(.mixed)
        let doc = store.document
        let focus = doc.nodeIDs(ofKind: .focusPoint)[0]
        let aiming = doc.fixtures().filter { $0.fixture.focusPointID == focus && !renderer.beamHints(for: $0.node.id).isEmpty }.count
        #expect(aiming > 0 && aiming < renderer.beamCount / 4)
        var t = doc.node(focus)!.transform
        t.translation += SIMD3(1, 2, 0)
        try store.apply(SetTransformsCommand.setTransform(t, of: focus))
        #expect(renderer.statistics.lastUpdateBeamNodes == aiming + 1)
        #expect(renderer.beamLayer.lastCommitWrites >= aiming && renderer.beamLayer.lastCommitWrites < renderer.beamCount / 2)
        expectMatchesFreshBuild(renderer, store.document, "after focus move")
    }

    @Test func unrelatedTableEditsCheckNoGeometryKeys() throws {
        let (store, renderer) = try attached(.mixed)
        var materials = store.document.materials
        materials.upsert(StageMaterial(name: "Unused", baseColor: StageColor(red: 1, green: 0, blue: 0)))
        try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: materials), actionName: "Add"))
        #expect(renderer.statistics.lastUpdateKeyChecks == 0)
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        #expect(renderer.statistics.lastUpdateBeamNodes == 0)

        // A class colour edit checks (and rebuilds) only that class's nodes.
        let hoist = store.document.stageClass(named: "Hoist")!.id
        let members = store.document.nodeIDs(inClass: hoist).count
        try store.apply(SetDocumentTablesCommand.editClass(hoist, in: store.document) { $0.color = StageColor(red: 1, green: 0, blue: 0) })
        #expect(renderer.statistics.lastUpdateKeyChecks == members)
        #expect(renderer.statistics.lastUpdateContentBuilds == members)
        expectMatchesFreshBuild(renderer, store.document, "after class colour")

        // A material used through a class (Truss → Aluminium) rebuilds that class's nodes.
        let aluminium = store.document.materials.first { $0.name == "Aluminium" }!.id
        var edited = store.document.materials
        edited[aluminium]?.baseColor = StageColor(red: 0.2, green: 0.2, blue: 0.9)
        try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: edited), actionName: "Edit"))
        #expect(renderer.statistics.lastUpdateContentBuilds == store.document.nodeIDs(inClass: store.document.stageClass(named: "Truss")!.id).count)
        expectMatchesFreshBuild(renderer, store.document, "after class material")
    }

    @Test(arguments: [StressDocuments.Profile.fixtureHeavy, .mixed, .meshHeavy], [11, 2026] as [UInt64])
    func randomEditsOnAStressDocumentMatchAFreshBuild(_ profile: StressDocuments.Profile, seed: UInt64) throws {
        try randomEdits(profile, seed: seed, options: RenderOptions())
    }

    @Test(arguments: [StressDocuments.Profile.fixtureHeavy, .mixed], [5, 77] as [UInt64])
    func randomEditsWithInstancingMatchAFreshBuild(_ profile: StressDocuments.Profile, seed: UInt64) throws {
        try randomEdits(profile, seed: seed, options: RenderOptions(instancing: true))
    }

    func randomEdits(_ profile: StressDocuments.Profile, seed: UInt64, options: RenderOptions) throws {
        let (store, renderer) = try attached(profile, objects: 300, options: options)
        var rng = SeededGenerator(seed: seed)
        var applied = 0
        for step in 0..<40 {
            let d = store.document
            let scene = d.sceneNodeIDs()
            let target = scene.randomElement(using: &rng)!
            let roll = Int.random(in: 0..<100, using: &rng)
            do {
                switch roll {
                case 0..<10: _ = try store.undo()
                case 10..<15: _ = try store.redo()
                case 15..<40:   // a short drag of anything (spans carry fixtures, focus points re-aim them)
                    let id = Bool.random(using: &rng) ? busiestSpan(d) : (d.nodeIDs(ofKind: .focusPoint).randomElement(using: &rng) ?? target)
                    var t = d.node(id)!.transform
                    for _ in 0..<4 {
                        t.translation += SIMD3(Double.random(in: -1...1, using: &rng), Double.random(in: -1...1, using: &rng), 0)
                        try store.apply(SetTransformsCommand.setTransform(t, of: id), coalescingKey: "drag")
                    }
                    if Bool.random(using: &rng) { _ = try store.cancelCoalescing() } else { store.endCoalescing() }
                case 40..<50:
                    try store.apply(SetNodeValuesCommand(.isVisible, !(d.node(target)!.isVisible), of: [target], actionName: "Visibility"))
                case 50..<58:
                    let cls = Array(d.classes).randomElement(using: &rng)!
                    try store.apply(SetDocumentTablesCommand.editClass(cls.id, in: d) {
                        if Bool.random(using: &rng) { $0.isVisible.toggle() } else { $0.color = StageColor(red: .random(in: 0...1, using: &rng), green: 0.5, blue: 0.5) }
                    })
                case 58..<66:
                    var materials = d.materials
                    let m = Array(materials).randomElement(using: &rng)!
                    materials[m.id]?.roughness = .random(in: 0...1, using: &rng)
                    try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: materials), actionName: "Material"))
                case 66..<72:
                    let layer = d.layers.randomElement(using: &rng)!
                    try store.apply(SetDocumentTablesCommand.editLayer(layer.id, in: d) {
                        if Bool.random(using: &rng) { $0.isVisible.toggle() } else { $0.elevation = .random(in: 0...2, using: &rng) }
                    })
                case 72..<80:
                    try store.apply(RemoveSubtreeCommand(target))
                case 80..<88:
                    let parent = scene.randomElement(using: &rng)!
                    try store.apply(MoveNodeCommand(target, to: Bool.random(using: &rng) ? .scene : .node(parent)))
                case 88..<94:
                    let focus = d.nodeIDs(ofKind: .focusPoint).randomElement(using: &rng)
                    guard let fixture = d.fixtures().randomElement(using: &rng)?.node.id else { continue }
                    try store.apply(EditNodeCommand(fixture) { n in
                        if case .fixture(var f) = n.kind { f.focusPointID = focus; n.kind = .fixture(f) }
                    })
                default:
                    try store.apply(SetDocumentTablesCommand.editLayer(d.layers[0].id, in: d) { $0.name += "!" })
                }
                applied += 1
            } catch {
                continue
            }
            expectMatchesFreshBuild(renderer, store.document, "\(profile) seed \(seed) step \(step)")
        }
        #expect(applied > 25)
        expectTransformsMatchDocument(renderer, store.document)
    }

    @Test func preparedMeshesAreBuiltOffMainAndUsedByTheBuild() async throws {
        let doc = try StressDocuments.make(.meshHeavy, objects: 300)
        let renderer = DocumentRenderer()
        await renderer.prepare(doc)
        renderer.load(doc)
        #expect(renderer.resources.preparedMeshUseCount == doc.meshes.count)
        #expect(renderer.resources.documentMeshBuildCount == 0)
        expectMatchesFreshBuild(renderer, doc, "prepared build")

        // A prepared mesh whose data changed before use is not used (built synchronously instead).
        let other = DocumentRenderer()
        await other.prepare(doc)
        var edited = doc
        let venue = edited.meshes.first { $0.name == "Venue shell" }!.id
        edited.meshes[venue] = StressDocuments.tessellatedBox(id: venue, name: "Venue shell", size: [10, 10, 5], subdivisions: 4)
        other.load(edited)
        #expect(other.resources.documentMeshBuildCount == 1)
        #expect(other.resources.preparedMeshUseCount == doc.meshes.count - 1)
        expectMatchesFreshBuild(other, edited, "stale prepared mesh")
    }

    @Test func instancedProductsKeepPickingAndMoveWithTheirParents() throws {
        let (store, renderer) = try attached(.fixtureHeavy, options: RenderOptions(instancing: true))
        let doc = store.document
        #expect(renderer.instancedNodeCount > 400)
        let products = Set(renderer.records.compactMap { $0.value.instanceSpec })
        #expect(renderer.instancer.bucketCount == products.count)
        // Picking: the content entity still has collision and maps back to its node, but no model.
        let fixture = doc.fixtures()[0].node.id
        let content = try #require(renderer.contentEntity(for: fixture))
        #expect(content.components[CollisionComponent.self] != nil)
        #expect(content.components[ModelComponent.self] == nil)
        #expect(renderer.nodeID(for: content) == fixture)
        // A span drag rewrites only its own subtree's instances.
        let span = busiestSpan(doc)
        var t = doc.node(span)!.transform
        t.translation += SIMD3(0.5, 0, 0)
        try store.apply(SetTransformsCommand.setTransform(t, of: span))
        #expect(renderer.instancer.lastCommitWrites <= store.document.subtreeIDs(of: span).count + 32)
        expectMatchesFreshBuild(renderer, store.document, "instanced span move")
        // Hiding a class takes its products out of the buffers.
        let spots = store.document.stageClass(named: "Lighting-Spot")!.id
        let before = renderer.instancedNodeCount
        try store.apply(SetDocumentTablesCommand.editClass(spots, in: store.document) { $0.isVisible = false })
        #expect(renderer.instancedNodeCount == before - store.document.nodeIDs(inClass: spots).count)
        expectMatchesFreshBuild(renderer, store.document, "instanced class hidden")
    }

    /// The instanced beams really draw, and partial instance-buffer updates (a move, a removal that
    /// shrinks a bucket) draw the same picture as a fresh build.
    @Test func instancedBeamsRenderAndPartialUpdatesMatchAFreshBuild() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let store = DocumentStore(document: try SampleDocuments.demoRig())
        func render(_ renderer: DocumentRenderer) async throws -> [UInt8] {
            await renderer.prepareBeamMaterials()
            let (w, h) = (400, 250)
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .shared
            let texture = try #require(device.makeTexture(descriptor: td))
            let rr = try RealityRenderer()
            rr.cameraSettings.colorBackground = .color(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            let camera = Entity()
            camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 200, fieldOfViewInDegrees: 50))
            camera.look(at: [0, 3.5, -4], from: [8, 5, 7], relativeTo: nil)
            rr.entities.append(contentsOf: [camera, renderer.root])
            rr.activeCamera = camera
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            for _ in 0..<3 {
                await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                    do { try rr.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in k.resume() }) } catch { k.resume() }
                }
            }
            rr.entities.removeAll()
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return bytes
        }
        func fresh(_ beams: RenderOptions.BeamStyle = .simple) -> DocumentRenderer {
            let r = DocumentRenderer(options: RenderOptions(beams: beams))
            r.load(store.document)
            return r
        }
        func differing(_ a: [UInt8], _ b: [UInt8], by threshold: Int = 12) -> Double {
            var n = 0
            for i in stride(from: 0, to: a.count, by: 4)
            where abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2])) > threshold { n += 1 }
            return Double(n) / Double(a.count / 4)
        }
        // Beams draw at all.
        let on = try await render(fresh()), off = try await render(fresh(.off))
        #expect(differing(on, off) > 0.01, "beams changed only \(differing(on, off) * 100)% of the frame")

        // Incremental: drag the front fixtures, move one fixture, delete two (shrinks the buckets).
        let renderer = DocumentRenderer()
        renderer.attach(to: store)
        _ = try await render(renderer)   // first draw uploads the full buffers
        let group = store.document.id(named: "Front fixtures")
        var t = store.document.node(group)!.transform
        for _ in 0..<5 {
            t.translation += SIMD3(0.4, -0.3, 0)
            try store.apply(SetTransformsCommand.setTransform(t, of: group), coalescingKey: "drag")
        }
        store.endCoalescing()
        let fixtures = store.document.fixtures().map(\.node.id)
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [3, 1, 0]), of: fixtures[12]))
        try store.apply(RemoveSubtreeCommand(fixtures[3]))
        try store.apply(RemoveSubtreeCommand(fixtures[15]))
        #expect(renderer.beamCount == 18)
        let incremental = try await render(renderer), expected = try await render(fresh())
        #expect(differing(incremental, expected) < 0.001, "incremental beams differ on \(differing(incremental, expected) * 100)% of the frame")
        #expect(differing(incremental, on) > 0.005, "the edits should have changed the picture")

        // Product instancing draws the same picture as entities, also after the edits.
        let instanced = DocumentRenderer(options: RenderOptions(instancing: true))
        instanced.load(store.document)
        #expect(instanced.instancedNodeCount > 20)
        let picture = try await render(instanced)
        #expect(differing(picture, expected) < 0.001, "instanced products differ on \(differing(picture, expected) * 100)% of the frame")
    }
}
