import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

@MainActor
@Suite("Document renderer: edge cases")
struct EdgeCaseTests {
    @Test func floorEquipmentStandsAndHungLightsHang() throws {
        let catalog = ProductCatalog.bundled
        func spec(_ id: String) -> ModelSpec {
            ProductModels.spec(for: FixtureData(catalogProductID: id), type: nil, accent: .white, catalog: catalog)
        }
        // Followspots, hazers and SFX stand on their origin with the plume or beam going up and out.
        for id in ["magicfx-sparkular", "robert-juliat-cyrano-2500", "mdg-theone"] {
            let s = spec(id)
            #expect(!s.elevated, "\(id)")
            let model = ProductModels.make(s)
            let solid = model.parts.filter { !$0.material.isEffect }.reduce(BoundingBox()) { $0.union($1.mesh.bounds) }
            #expect(abs(solid.min.z) < 0.02, "\(id) min z \(solid.min.z)")
            #expect(model.hit.boxes.allSatisfy { $0.min.z > -0.01 }, "\(id)")
        }
        let jet = ProductModels.make(spec("magicfx-sparkular"))
        #expect(jet.beams.first.map { $0.direction.z > 0.99 } == true)   // the spark plume goes up
        // A moving head hangs below its mounting point.
        let head = ProductModels.make(spec("robe-megapointe"))
        let body = head.parts.reduce(BoundingBox()) { $0.union($1.mesh.bounds) }
        #expect(body.max.z < 0.01 && body.min.z < -0.3)
    }

    @Test func scaledAndMirroredTransformsMatchTheDocument() throws {
        var doc = try SampleDocuments.demoRig()
        let layer = doc.layers[1].id
        let rotation = simd_quatd(angle: 0.4, axis: simd_normalize(SIMD3(0.2, 0.3, 1)))
        let scaled = try doc.add(StageNode(name: "Scaled", kind: .group,
                                           transform: StageTransform(translation: [2, 3, 1], rotation: rotation, scale: [2, 1, 0.5]),
                                           layerID: layer))
        try doc.add(StageNode(name: "Under scaled", kind: .parametric(ParametricObject(typeID: .deck)),
                              transform: StageTransform(translation: [1, 0, 0], rotationAboutZDegrees: 30), layerID: layer), under: scaled)
        let mirrored = try doc.add(StageNode(name: "Mirrored", kind: .group,
                                             transform: StageTransform(translation: [-3, 0, 0], rotation: rotation, scale: [-1, 1, 1]),
                                             layerID: layer))
        try doc.add(StageNode(name: "Under mirrored", kind: .parametric(ParametricObject(typeID: .deck)),
                              transform: StageTransform(translation: [1, 2, 0.5]), layerID: layer), under: mirrored)
        // A scaled mesh item: the venue mesh at half size.
        let hall = Array(doc.meshes)[0].id
        try doc.add(StageNode(name: "Half hall", kind: .geometry(FreeGeometry(items: [
            .mesh(MeshReference(meshID: hall), transform: StageTransform(translation: [0, 0, 0], scale: [0.5, 0.5, 0.5]))])),
                              layerID: layer))
        let r = DocumentRenderer()
        r.load(doc)
        expectTransformsMatchDocument(r, doc)
        // The content of the scaled item is half the hall.
        let content = try #require(r.contentEntity(for: doc.id(named: "Half hall")))
        #expect(abs(content.visualBounds(relativeTo: content).extents.x - 20) < 0.01)
    }

    @Test func largeScaledMeshStillGetsCollision() async throws {
        var doc = try SampleDocuments.demoRig()
        let hall = Array(doc.meshes)[0].id
        let id = try doc.add(StageNode(name: "Big hall", kind: .geometry(FreeGeometry(items: [
            .mesh(MeshReference(meshID: hall), transform: StageTransform(translation: [0, 0, 0], scale: [2, 2, 2]))])),
                                       layerID: doc.layers[0].id))
        let r = DocumentRenderer()
        r.load(doc)
        #expect(r.hitShape(for: id)?.kind == .staticMesh)
        await r.waitForPendingWork()
        let child = try #require(r.contentEntity(for: id)?.children.first)
        let collision = try #require(child.components[CollisionComponent.self])
        #expect(collision.shapes.count == 1)
        // The shape is in the child's frame, so the item's ×2 scale applies through the entity transform.
        #expect(child.scale == [2, 2, 2])
    }

    @Test func aWidthDragDoesNotGrowTheMeshCache() throws {
        let store = DocumentStore(document: try SampleDocuments.demoRig())
        let r = DocumentRenderer()
        r.attach(to: store)
        let deck = store.document.id(named: "Main deck")
        let cached = r.resources.cachedProductCount
        for i in 1...30 {
            try store.apply(SetNodeValuesCommand.setParameter("width", to: .length(12 + Double(i) * 0.1), of: [deck]),
                            coalescingKey: "width")
        }
        store.endCoalescing()
        #expect(r.resources.cachedProductCount == cached)
        try store.undo()
        #expect(r.resources.cachedProductCount == cached)
        expectMatchesFreshBuild(r, store.document, "after width drag and undo")
    }

    @Test func cyclicChildListsDoNotHang() throws {
        // A file whose child lists form a cycle (F-03 reports it): the build visits each node once.
        let doc = try SampleDocuments.demoRig()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as! [String: Any]
        var nodes = json["nodes"] as! [[String: Any]]
        let roof = doc.id(named: "Ground-support roof").uuidString, truss = doc.id(named: "Front truss").uuidString
        for i in nodes.indices where nodes[i]["id"] as? String == truss { nodes[i]["childIDs"] = [roof] }
        json["nodes"] = nodes
        let broken = try JSONDecoder().decode(StageDocument.self, from: JSONSerialization.data(withJSONObject: json))
        let r = DocumentRenderer()
        r.load(broken)
        #expect(r.statistics.nodeEntities == broken.sceneNodeIDs().count)
    }
}
