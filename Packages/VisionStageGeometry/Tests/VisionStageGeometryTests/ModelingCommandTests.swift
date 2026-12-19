import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageGeometry

@Suite("Modeling commands and undo (D4-01)")
@MainActor
struct ModelingCommandTests {
    @Test func extrudeConvertsTheCurveNodeInPlaceAndUndoes() throws {
        let profileID = NodeID()
        let doc = try document([curveNode([rect(0, 0, 2, 1)], transform: StageTransform(translation: [5, 0, 0]), id: profileID)])
        let store = DocumentStore(document: doc)
        try store.apply(try SolidModeling.extrude([profileID], height: 3, in: store.document, name: "Extrusion"))
        let node = try #require(store.document.node(profileID))
        #expect(node.name == "Extrusion")
        #expect(node.transform == StageTransform(translation: [5, 0, 0]))
        guard case .geometry(let g) = node.kind, case .extrusion(let e)? = g.solid else { Issue.record("not an extrusion"); return }
        #expect(g.curves == nil)
        #expect(e.height == 3)
        #expect(abs(try #require(resultMesh(store.document, profileID)).volume - 6) < 1e-5)
        #expect(store.document.meshes.count == 1)
        #expect(store.document.validate().isEmpty)
        try store.undo()
        #expect(store.document == doc)
        try store.redo()
        #expect(store.document.node(profileID)?.kind.solid?.extrusion?.height == 3)
    }

    @Test func editingTheHeightRegeneratesAndDragsCoalesce() throws {
        let id = NodeID()
        let store = DocumentStore(document: try document([curveNode([rect(0, 0, 1, 1)], id: id)]))
        try store.apply(try SolidModeling.extrude([id], height: 1, in: store.document))
        let afterExtrude = store.document
        let firstMesh = afterExtrude.meshes.ids.first!
        // A drag: three samples with one key.
        for h in [1.5, 2.0, 2.5] {
            try store.apply(try SolidModeling.editExtrusion(id, in: store.document) { $0.height = h }, coalescingKey: "drag")
        }
        store.endCoalescing()
        #expect(abs(try #require(resultMesh(store.document, id)).volume - 2.5) < 1e-5)
        // Only the latest mesh is kept; the first one was replaced.
        #expect(store.document.meshes.count == 1)
        #expect(!store.document.meshes.contains(firstMesh))
        try store.undo()
        #expect(store.document == afterExtrude)
        try store.redo()
        #expect(abs(try #require(resultMesh(store.document, id)).volume - 2.5) < 1e-5)
        // Taper and profile edits regenerate too.
        try store.apply(try SolidModeling.editExtrusion(id, in: store.document) { $0.topScale = 0.5; $0.profile = [rect(0, 0, 2, 2)] })
        #expect(abs(try #require(resultMesh(store.document, id)).volume - 2.5 * 4 * 1.75 / 3) < 1e-5)
        #expect(store.document.validate().isEmpty)
    }

    @Test func extrudeSeveralCoplanarNodesMakesHoles() throws {
        let outer = NodeID(), hole = NodeID(), tilted = NodeID()
        let doc = try document([
            curveNode([rect(0, 0, 4, 4)], transform: StageTransform(translation: [10, 0, 1]), id: outer),
            // Drawn in its own frame (rotated 90°, moved): still in the same plane.
            curveNode([rect(-0.5, -0.5, 0.5, 0.5)], transform: StageTransform(translation: [12, 2, 1], rotationAboutZDegrees: 90), id: hole),
            curveNode([rect(0, 0, 1, 1)], transform: StageTransform(translation: [0, 0, 2]), id: tilted),
        ])
        let store = DocumentStore(document: doc)
        try store.apply(try SolidModeling.extrude([outer, hole], height: 1, in: store.document))
        #expect(store.document.node(hole) == nil)
        let m = try #require(resultMesh(store.document, outer))
        #expect(abs(m.volume - 15) < 1e-5)
        #expect(m.topology.eulerCharacteristic == 0)
        try store.undo()
        #expect(store.document == doc)
        #expect(throws: SolidModeling.ModelingError.notCoplanar) {
            try SolidModeling.extrude([outer, tilted], height: 1, in: doc)
        }
    }

    @Test func booleanConsumesOperandsKeepsThemEditableAndUndoes() throws {
        let a = NodeID(), b = NodeID(), other = NodeID()
        let doc = try document([
            curveNode([rect(0, 0, 4, 4)], id: a),
            curveNode([], name: "Other", id: other),
            curveNode([.circle(center: [2, 2], radius: 1)], transform: StageTransform(translation: [0, 0, -1]), id: b),
        ])
        let store = DocumentStore(document: doc)
        try store.apply(try SolidModeling.extrude([a], height: 1, in: store.document, name: "Plate"))
        try store.apply(try SolidModeling.extrude([b], height: 3, in: store.document, name: "Rod"))
        let beforeBoolean = store.document
        let solidID = NodeID()
        try store.apply(try SolidModeling.boolean(.subtract, [a, b], in: store.document, name: "Solid", nodeID: solidID, actionName: "Subtract"))
        let doc2 = store.document
        #expect(doc2.node(a) == nil && doc2.node(b) == nil)
        #expect(doc2.sceneRootIDs == [solidID, other])       // where the first operand was
        let solid = try #require(doc2.node(solidID)?.kind.solid?.boolean)
        #expect(solid.operands.map(\.name) == ["Plate", "Rod"])
        #expect(solid.operands[1].transform == StageTransform(translation: [0, 0, -1]))
        let m = try #require(resultMesh(doc2, solidID))
        #expect(abs(m.volume - (16 - flattenedCircleArea(1))) < 1e-5)
        // Operand meshes are not kept: only the result mesh is in the table.
        #expect(doc2.meshes.count == 1)
        #expect(doc2.validate().isEmpty)

        // Edit the plate's height inside the solid: the result follows.
        try store.apply(try SolidModeling.editExtrusion(solidID, operandPath: [0], in: store.document) { $0.height = 2 })
        #expect(abs(try #require(resultMesh(store.document, solidID)).volume - 2 * (16 - flattenedCircleArea(1))) < 1e-5)
        try store.undo()
        try store.undo()
        #expect(store.document == beforeBoolean)
        try store.redo()
        #expect(store.document == doc2)
    }

    @Test func flattenAndReleaseOperands() throws {
        let a = NodeID(), b = NodeID()
        let store = DocumentStore(document: try document([curveNode([rect(0, 0, 2, 2)], id: a), curveNode([rect(1, 1, 3, 3)], id: b)]))
        try store.apply(try SolidModeling.extrude([a], height: 1, in: store.document, name: "A"))
        try store.apply(try SolidModeling.extrude([b], height: 1, in: store.document, name: "B"))
        let solidID = NodeID()
        try store.apply(try SolidModeling.boolean(.union, [a, b], in: store.document, name: "U", nodeID: solidID, actionName: "Union"))
        let combined = store.document

        // Release: the operands come back with their IDs, names and volumes.
        try store.apply(try SolidModeling.releaseOperands(solidID, in: store.document))
        #expect(store.document.node(solidID) == nil)
        #expect(store.document.sceneRootIDs == [a, b])
        #expect(store.document.node(a)?.name == "A")
        #expect(abs(try #require(resultMesh(store.document, b)).volume - 4) < 1e-5)
        #expect(store.document.validate().isEmpty)
        try store.undo()
        #expect(store.document == combined)

        // Flatten: the mesh stays, the recipe goes.
        try store.apply(try SolidModeling.flatten(solidID, in: store.document))
        let node = try #require(store.document.node(solidID))
        #expect(node.kind.solid == nil)
        #expect(abs(try #require(resultMesh(store.document, solidID)).volume - 7) < 1e-5)
        try store.undo()
        #expect(store.document == combined)
    }

    @Test func booleanWithAnImportedMeshKeepsItsMesh() throws {
        let cube = cubeMesh(size: 2)
        let meshNode = StageNode(name: "Imported", kind: .geometry(.mesh(MeshReference(meshID: cube.id))))
        let cutter = NodeID()
        let store = DocumentStore(document: try document([meshNode, curveNode([rect(0.5, 0.5, 1.5, 1.5)], transform: StageTransform(translation: [0, 0, -1]), id: cutter)], meshes: [cube]))
        try store.apply(try SolidModeling.extrude([cutter], height: 4, in: store.document))
        let solidID = NodeID()
        try store.apply(try SolidModeling.boolean(.subtract, [meshNode.id, cutter], in: store.document, name: "Cut", nodeID: solidID, actionName: "Subtract"))
        #expect(store.document.meshes.contains(cube.id))      // still the operand's mesh
        #expect(store.document.meshes.count == 2)
        #expect(abs(try #require(resultMesh(store.document, solidID)).volume - 6) < 1e-4)
        #expect(store.document.validate().isEmpty)
        // Flatten forgets the operand, and its mesh with it.
        try store.apply(try SolidModeling.flatten(solidID, in: store.document))
        #expect(!store.document.meshes.contains(cube.id))
        #expect(store.document.meshes.count == 1)
    }

    @Test func backToProfileAndReplaceProfile() throws {
        let id = NodeID(), newProfile = NodeID()
        let original = try document([curveNode([rect(0, 0, 1, 1)], id: id),
                                     curveNode([.circle(center: [3, 3], radius: 1)], transform: StageTransform(translation: [1, 0, 0]), id: newProfile)])
        let store = DocumentStore(document: original)
        try store.apply(try SolidModeling.extrude([id], height: 2, in: store.document))
        try store.apply(try SolidModeling.replaceProfile(of: id, with: newProfile, in: store.document))
        #expect(store.document.node(newProfile) == nil)
        let e = try #require(store.document.node(id)?.kind.solid?.extrusion)
        #expect(e.profile == [.circle(center: [4, 3], radius: 1)])
        #expect(abs(try #require(resultMesh(store.document, id)).volume - 2 * flattenedCircleArea(1)) < 1e-5)
        try store.apply(try SolidModeling.backToProfile(id, in: store.document))
        guard case .geometry(let g)? = store.document.node(id)?.kind else { Issue.record("kind"); return }
        #expect(g.curves?.curves == [.circle(center: [4, 3], radius: 1)])
        #expect(g.solid == nil && g.items.isEmpty)
        #expect(store.document.meshes.isEmpty)
    }

    @Test func refusesWhatItCannotModel() throws {
        let curve = NodeID(), open = NodeID()
        let doc = try document([curveNode([rect(0, 0, 1, 1)], id: curve), curveNode([.line(start: .zero, end: [1, 0])], id: open)])
        #expect(!SolidModeling.isProfile(doc.node(open)!))
        #expect(SolidModeling.isProfile(doc.node(curve)!))
        #expect(throws: SolidError.noClosedProfile) { try SolidModeling.extrude([open], height: 1, in: doc) }
        #expect(throws: SolidModeling.ModelingError.notASolid(curve)) {
            try SolidModeling.boolean(.union, [curve, open], in: doc, name: "x", actionName: "x")
        }
    }

    @Test func solidsSurviveTheFileFormat() throws {
        let a = NodeID(), b = NodeID()
        let store = DocumentStore(document: try document([curveNode([rect(0, 0, 2, 2)], id: a), curveNode([.circle(center: [1, 1], radius: 0.5)], id: b)]))
        try store.apply(try SolidModeling.extrude([a], height: 1, topScale: 0.9, in: store.document))
        try store.apply(try SolidModeling.extrude([b], height: 2, in: store.document))
        try store.apply(try SolidModeling.boolean(.subtract, [a, b], in: store.document, name: "S", actionName: "Subtract"))
        let contents = try VStageWriter(appVersion: "test").fileContents(of: VStagePackage(document: store.document))
        let read = try VStageReader().read(contents)
        #expect(read.problems.isEmpty)
        #expect(read.package.document.nodes.map(\.kind) == store.document.nodes.map(\.kind))
        #expect(read.package.document.meshes.count == 1)
    }
}
