import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

@MainActor
@Suite("Document renderer: full build")
struct DocumentRendererTests {
    let doc: StageDocument
    let renderer: DocumentRenderer

    init() throws {
        doc = try SampleDocuments.demoRig()
        renderer = DocumentRenderer()
        renderer.load(doc)
    }

    @Test func everySceneNodeHasOneEntity() {
        let scene = doc.sceneNodeIDs()
        #expect(renderer.statistics.nodeEntities == scene.count)
        #expect(renderer.nodeEntitiesInTree() == scene.count)
        for id in scene { #expect(renderer.entity(for: id)?.name == RenderEntityName.node(id)) }
        // Symbol content is not part of the scene: no node entity for the wedge outline.
        let outline = doc.id(named: "Wedge outline")
        #expect(renderer.entity(for: outline) == nil)
        // Groups have no geometry; everything else in the demo rig does.
        for id in scene {
            let node = doc.node(id)!
            #expect((renderer.contentEntity(for: id) != nil) == (node.kind != .group), "\(node.name)")
        }
    }

    @Test func entityTreeMirrorsTheDocument() {
        for id in doc.sceneNodeIDs() {
            let node = doc.node(id)!
            let parentEntity = renderer.entity(for: id)!.parent!
            switch node.parent {
            case .scene: #expect(parentEntity === renderer.root)
            case .node(let p): #expect(parentEntity === renderer.entity(for: p))
            case .symbol: Issue.record("symbol content in the scene")
            }
        }
    }

    @Test func transformsMatchWorldTransforms() {
        expectTransformsMatchDocument(renderer, doc)
    }

    @Test func rootTurnsModelZUpIntoRealityKitYUp() throws {
        // Model (x, y, z) shows at RealityKit (x, z, −y).
        let deck = doc.id(named: "Main deck")            // at model (0, 4, 0)
        let work = doc.id(named: "Work light")           // at model (0, 4, 10)
        let roof = doc.id(named: "Ground-support roof")
        let front = doc.id(named: "Front truss")         // roof (0, 4, 0) + (0, −3, 8)
        func scenePosition(_ id: NodeID) -> SIMD3<Float> { renderer.entity(for: id)!.position(relativeTo: nil) }
        #expect(simd_distance(scenePosition(deck), [0, 0, -4]) < 1e-5)
        #expect(simd_distance(scenePosition(work), [0, 10, -4]) < 1e-5)
        #expect(simd_distance(scenePosition(front), [0, 8, -1]) < 1e-5)
        // Up in the model is up in RealityKit.
        let up = renderer.entity(for: roof)!.convert(direction: [0, 0, 1], to: nil)
        #expect(simd_distance(up, [0, 1, 0]) < 1e-5)
    }

    @Test func layerElevationRaisesSceneRootsOnly() throws {
        var d = doc
        let rigging = d.layer(named: "Rigging")!.id
        d.layers[d.layers.firstIndex { $0.id == rigging }!].elevation = 2
        let r = DocumentRenderer()
        r.load(d)
        expectTransformsMatchDocument(r, d)
        let roof = d.id(named: "Ground-support roof"), front = d.id(named: "Front truss")
        #expect(abs(r.modelTransform(of: roof)!.columns.3.z - 2) < 1e-5)
        #expect(abs(r.modelTransform(of: front)!.columns.3.z - 10) < 1e-5)   // 2 + 8, applied once
        #expect(r.entity(for: front)!.position.z == 8)
    }

    @Test func productsAndSymbolsShareMeshes() throws {
        func mesh(_ id: NodeID) -> MeshResource? {
            var found: MeshResource?
            renderer.contentEntity(for: id)?.visit { e in if found == nil { found = e.components[ModelComponent.self]?.mesh } }
            return found
        }
        let spots = doc.fixtures().filter { $0.node.name.hasPrefix("Generic Spot") }.map(\.node.id)
        let washes = doc.fixtures().filter { $0.node.name.hasPrefix("Generic Wash") }.map(\.node.id)
        #expect(spots.count == 10 && washes.count == 10)
        let spotMesh = try #require(mesh(spots[0]))
        for id in spots { #expect(mesh(id) === spotMesh) }
        for id in washes { #expect(mesh(id) !== spotMesh) }
        // Both wedge instances clone one template: same line mesh.
        let wedges = doc.nodeIDs { $0.name == "Wedge" }
        #expect(wedges.count == 2)
        let w0 = try #require(mesh(wedges[0]))
        #expect(mesh(wedges[1]) === w0)
        // One MeshResource per document mesh, reused by a second node that references it.
        var d = doc
        let hall = d.node(d.id(named: "Hall"))!
        try d.add(StageNode(name: "Hall 2", kind: hall.kind, transform: StageTransform(translation: [100, 0, 0]),
                            layerID: hall.layerID, classID: hall.classID))
        let r = DocumentRenderer()
        r.load(d)
        func docMesh(_ id: NodeID) -> MeshResource? { r.contentEntity(for: id)?.children.first?.components[ModelComponent.self]?.mesh }
        let a = try #require(docMesh(d.id(named: "Hall")))
        #expect(docMesh(d.id(named: "Hall 2")) === a)
        #expect(r.resources.documentMeshBuildCount == 1)
    }

    @Test func staticGeometryIsMergedPerObject() throws {
        // A roof is hundreds of primitives (four towers, five truss spans, two canopies) but one entity
        // with one mesh part per material.
        let roof = renderer.contentEntity(for: doc.id(named: "Ground-support roof"))!
        var models = 0, parts = 0
        roof.visit { e in
            if let m = e.components[ModelComponent.self] { models += 1; parts += m.mesh.contents.models.map { $0.parts.count }.reduce(0, +) }
        }
        #expect(models == 1)
        #expect(parts <= 4)   // aluminium, steel, canopy
        // A fixture is one entity too (body, lens glow …).
        let spot = renderer.contentEntity(for: doc.fixtures()[0].node.id)!
        #expect(spot.children.isEmpty && spot.components[ModelComponent.self] != nil)
    }

    @Test func productFrontFacesTheAudience() {
        // The deck's LED nosing is on the app's front (+z, builder frame). In the model the audience is
        // at −Y (the demo's FOH camera sits at y = −20), so the nosing must end up at the deck's −Y edge.
        let spec = ModelSpec(shape: .stageDeck, width: 12, height: 1.2, depth: 8, accent: .white)
        let model = ProductModels.make(spec)
        let nosing = model.parts.first { if case .glow = $0.material { true } else { false } }!.mesh.bounds
        #expect(nosing.center.y < -3.9)
        #expect(abs(nosing.center.z - 1.2) < 0.02)
        // Height is along model Z, width along X, depth along Y.
        let all = model.parts.reduce(BoundingBox()) { $0.union($1.mesh.bounds) }
        #expect(abs(all.extents.x - 12) < 0.05 && abs(all.extents.y - 8) < 0.05 && abs(all.min.z) < 1e-4)
    }

    @Test func fixturesHangBelowTheirMountingPoint() throws {
        // GDTF convention: origin at the mounting point, body below it, beam along −Z.
        let spot = doc.fixtures()[0].node.id
        let hit = try #require(renderer.hitShape(for: spot))
        #expect(hit.boxes.count == 1)
        #expect(hit.boxes[0].max.z <= 1e-4 && hit.boxes[0].min.z < -0.5)
        let beam = try #require(renderer.beamHints(for: spot).first)
        #expect(beam.direction.z < -0.99)
        // The selection box is the fixture's own size, without the beam.
        let sel = try #require(renderer.selectionBounds(for: spot))
        #expect(sel.extents.z < 0.7)
    }

    @Test func roofCollisionIsMadeOfPartsWithoutCanopy() throws {
        let roofID = doc.id(named: "Ground-support roof")   // 14 × 10 m, 9 m clearance
        let hit = try #require(renderer.hitShape(for: roofID))
        #expect(hit.kind == .boxes)
        #expect(!hit.keepsRealMinimum)   // never grown to the real-world minimum at small display scales
        #expect(hit.boxes.count >= 9)    // 4 legs (+ base plates) and 5 top spans
        let padded = hit.paddedBoxes(minSize: hit.minSize)
        // No thin wide panel: every part is leg- or beam-like (at most one axis over 1 m).
        for box in padded {
            let e = box.extents
            #expect([e.x, e.y, e.z].filter { $0 > HitRules.maxPartThickness }.count <= 1, "wide part \(box)")
        }
        // Canopies (at clearance + 0.55 m) are left out: nothing reaches above the top grid.
        #expect(padded.allSatisfy { $0.max.z <= 9.05 })
        // The space under the roof is empty: centre stage at several heights, and where the fixtures hang.
        let fixtureLocal = doc.fixtures().map { f -> SIMD3<Float> in
            let w = doc.worldTransform(of: f.node.id)!, roofWorld = doc.worldTransform(of: roofID)!
            return SIMD3<Float>(roofWorld.inverse.apply(toPoint: w.translation)) + [0, 0, -0.3]
        }
        for p in [SIMD3<Float>(0, 0, 1), [0, 0, 4.5], [0, 0, 8.5], [3, 2, 6]] + fixtureLocal {
            #expect(!padded.contains { $0.contains(p) }, "point \(p) is inside a roof part")
        }
        // The collision component holds exactly these boxes.
        let collision = try #require(renderer.contentEntity(for: roofID)?.components[CollisionComponent.self])
        #expect(collision.shapes.count == hit.boxes.count)
        #expect(renderer.contentEntity(for: roofID)?.components[InputTargetComponent.self] != nil)
    }

    @Test func tentAndMobileStageCoversAreNotHittable() {
        // Tent: poles up to the eave (0.75 h), canopy above. Mobile stage: towers up to h, roof plate at
        // h + 0.35 and a back wall. Covers get no box, so nothing reaches into the canopy and the
        // inside (where consoles or the band stand) is empty.
        let h: Float = 6
        for (shape, top, inside) in [(CatalogShape.tent, h * 0.75, SIMD3<Float>(0, 0, 1)),
                                     (.mobileStage, h, SIMD3<Float>(0, 0, 3))] {
            let model = ProductModels.make(ModelSpec(shape: shape, width: 8, height: h, depth: 6, accent: .white))
            #expect(model.hit.boxes.count > 1)
            #expect(!model.hit.keepsRealMinimum)
            let padded = model.hit.paddedBoxes(minSize: model.hit.minSize)
            #expect(padded.allSatisfy { $0.max.z <= top + 0.1 }, "\(shape): a box reaches into the canopy")
            #expect(!padded.contains { $0.contains(inside) }, "\(shape): the inside is not empty")
            // The back wall of the mobile stage (at the back, y = +depth/2) is not hittable either.
            if shape == .mobileStage { #expect(!padded.contains { $0.contains(SIMD3(0, 2.99, 4)) }) }
        }
    }

    @Test func bigVenueMeshHitsItsTrianglesNotABox() async throws {
        let hall = doc.id(named: "Hall")
        let hit = try #require(renderer.hitShape(for: hall))
        #expect(hit.kind == .staticMesh)
        await renderer.waitForPendingWork()
        // The triangle collision sits on the mesh entity (so its item transform applies), not on a box.
        let mesh = try #require(renderer.contentEntity(for: hall)?.children.first)
        #expect(mesh.components[CollisionComponent.self]?.shapes.count == 1)
        #expect(renderer.contentEntity(for: hall)?.components[CollisionComponent.self] == nil)
    }

    @Test func entitiesMapBackToNodes() throws {
        let spot = doc.fixtures()[0].node.id
        let content = try #require(renderer.contentEntity(for: spot))
        #expect(renderer.nodeID(for: content) == spot)
        // Taps on symbol content select the instance.
        let wedge = doc.nodeIDs { $0.name == "Wedge" }[0]
        var deepest: Entity = try #require(renderer.contentEntity(for: wedge))
        while let c = deepest.children.first { deepest = c }
        #expect(renderer.nodeID(for: deepest) == wedge)
    }

    @Test func beamsAreInstancedPerColour() {
        #expect(renderer.beamCount == 20)
        // All fixtures use the default colour; spot and wash cones differ only in opacity.
        #expect(renderer.beamBucketCount <= 2)
        // One entity (one draw call) per bucket, sharing one unit cone, its beams as instances (F-10).
        let beams = renderer.root.children.first { $0.name == RenderEntityName.beams }!
        #expect(beams.children.count == renderer.beamBucketCount)
        let meshes = Set(beams.children.compactMap { $0.components[ModelComponent.self].map { ObjectIdentifier($0.mesh) } })
        #expect(meshes.count == 1)
        let instances = beams.children.compactMap { $0.components[MeshInstancesComponent.self]?[partIndex: 0]?.data.instanceCount }
        #expect(instances.reduce(0, +) == 20)
        let off = DocumentRenderer(options: RenderOptions(beams: .off))
        off.load(doc)
        #expect(off.beamCount == 0)
    }

    @Test func beamsAimAtTheFocusPoint() throws {
        // The demo's fixtures all aim at "Centre stage" (0, 4, 2.7).
        let focus = SIMD3<Float>(0, 4, 2.7)
        let beams = renderer.beamLayer.lastBeams
        #expect(beams.count == 20)
        for b in beams {
            #expect(b.apex.z > 6 && b.apex.z < 7.8)   // lens below the hanging fixture's origin
            #expect(simd_dot(b.direction, simd_normalize(focus - b.apex)) > 0.9999)
        }
    }
}

extension BoundingBox {
    func intersection(_ o: BoundingBox) -> BoundingBox {
        let lo = simd_max(min, o.min), hi = simd_min(max, o.max)
        return all(lo .<= hi) ? BoundingBox(min: lo, max: hi) : BoundingBox()
    }
}
