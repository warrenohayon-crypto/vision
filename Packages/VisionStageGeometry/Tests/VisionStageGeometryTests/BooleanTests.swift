import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageGeometry

@Suite("Booleans through Manifold (D4-01)")
struct BooleanTests {
    let evaluator = SolidEvaluator(meshes: { _ in nil })

    func operand(_ e: Extrusion, _ t: StageTransform = .identity) -> SolidOperand {
        SolidOperand(source: .solid(.extrusion(e)), transform: t, name: "x")
    }

    func twoBoxes(_ op: SolidBoolean.Operation) throws -> SolidMesh {
        let (a, ta) = box(0, 0, 0, size: [2, 2, 2])
        let (b, tb) = box(1, 1, 1, size: [2, 2, 2])
        return try evaluator.mesh(.boolean(SolidBoolean(operation: op, operands: [operand(a, ta), operand(b, tb)])))
    }

    @Test func overlappingBoxesGiveExactVolumes() throws {
        for (op, volume) in [(SolidBoolean.Operation.union, 15.0), (.intersect, 1), (.subtract, 7)] {
            let m = try twoBoxes(op)
            #expect(abs(m.volume - volume) < 1e-9, "\(op)")
            #expect(m.topology.isClosedManifold, "\(op)")
            #expect(m.topology.eulerCharacteristic == 2, "\(op)")
            // Normals carried through Manifold still face outward, including the cut faces.
            #expect(normalsFaceOutward(m, minDot: 0.99), "\(op)")
            #expect(m.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-9 })
        }
    }

    @Test func boxMinusCylinderMatchesTheAnalyticVolume() throws {
        let plate = Extrusion(profile: [rect(-2, -2, 2, 2)], height: 1)
        let rod = Extrusion(profile: [.circle(center: .zero, radius: 0.5)], height: 3)
        let m = try evaluator.mesh(.boolean(SolidBoolean(operation: .subtract, operands: [
            operand(plate), operand(rod, StageTransform(translation: [0, 0, -1])),
        ])))
        // Exact for the flattened circle; within 0.1 % of the true cylinder.
        #expect(abs(m.volume - (16 - flattenedCircleArea(0.5))) < 1e-9)
        #expect(abs(m.volume - (16 - Double.pi * 0.25)) / (16 - Double.pi * 0.25) < 1e-3)
        let topo = m.topology
        #expect(topo.isClosedManifold)
        #expect(topo.eulerCharacteristic == 0)   // a hole through the plate
        #expect(normalsFaceOutward(m))
        // The hole's wall normals point into the hole (toward the axis), i.e. out of the solid.
        for (p, n) in zip(m.positions, m.normals) where abs(n.z) < 1e-6 && simd_length(SIMD2(p.x, p.y)) < 0.6 {
            #expect(simd_dot(SIMD2(p.x, p.y), SIMD2(n.x, n.y)) < 0)
        }
    }

    @Test func unionOfThreeAndNestedBooleans() throws {
        let cube = Extrusion(profile: [rect(0, 0, 1, 1)], height: 1)
        let union = SolidBoolean(operation: .union, operands: [
            operand(cube), operand(cube, StageTransform(translation: [1, 0, 0])), operand(cube, StageTransform(translation: [2, 0, 0])),
        ])
        #expect(abs(try evaluator.mesh(.boolean(union)).volume - 3) < 1e-9)
        // (three cubes) minus a cube moved into a frame rotated 90°.
        let cut = SolidBoolean(operation: .subtract, operands: [
            SolidOperand(source: .solid(.boolean(union)), name: "bar"),
            operand(cube, StageTransform(translation: [1.5, 0.5, 0], rotationAboutZDegrees: 90)),
        ])
        // The rotated cube covers x 0.5…1.5, y 0.5…1.5: half of it overlaps the bar.
        let m = try evaluator.mesh(.boolean(cut))
        #expect(abs(m.volume - 2.5) < 1e-9)
        #expect(m.topology.isClosedManifold)
    }

    @Test func mirroredOperandStillFacesOutward() throws {
        let cube = Extrusion(profile: [rect(0, 0, 1, 1)], height: 1)
        let mirror = StageTransform(simd_double4x4(diagonal: [-1, 1, 1, 1]))
        let m = try evaluator.mesh(.boolean(SolidBoolean(operation: .union, operands: [operand(cube), operand(cube, mirror)])))
        #expect(abs(m.volume - 2) < 1e-9)
        #expect(normalsFaceOutward(m, minDot: 0.99))
    }

    @Test func meshOperandsAndErrors() throws {
        let cube = cubeMesh(size: 2)
        let table = [cube.id: cube]
        let ev = SolidEvaluator { table[$0] }
        // An imported closed mesh minus an extrusion.
        let hole = Extrusion(profile: [rect(0.5, 0.5, 1.5, 1.5)], height: 4)
        let m = try ev.mesh(.boolean(SolidBoolean(operation: .subtract, operands: [
            SolidOperand(source: .mesh(MeshReference(meshID: cube.id)), name: "cube"),
            operand(hole, StageTransform(translation: [0, 0, -1])),
        ])))
        #expect(abs(m.volume - (8 - 2)) < 1e-6)
        #expect(m.topology.isClosedManifold)

        let openID = MeshID()
        var brokenMesh = cube
        brokenMesh.id = openID
        brokenMesh.parts[0].indices.removeLast(3)
        let broken = brokenMesh
        let ev2 = SolidEvaluator { $0 == openID ? broken : nil }
        #expect(throws: SolidError.self) {
            try ev2.mesh(.boolean(SolidBoolean(operation: .union, operands: [
                SolidOperand(source: .mesh(MeshReference(meshID: openID)), name: "open"), operand(hole),
            ])))
        }
        #expect(throws: SolidError.unknownMesh) {
            try ev2.mesh(.boolean(SolidBoolean(operation: .union, operands: [
                SolidOperand(source: .mesh(MeshReference(meshID: MeshID())), name: "gone"), operand(hole),
            ])))
        }
        // Disjoint solids intersected: nothing left.
        let far = Extrusion(profile: [rect(10, 10, 11, 11)], height: 1)
        #expect(throws: SolidError.emptyResult) {
            try evaluator.mesh(.boolean(SolidBoolean(operation: .intersect, operands: [operand(hole), operand(far)])))
        }
        #expect(throws: SolidError.needsTwoOperands) {
            try evaluator.mesh(.boolean(SolidBoolean(operation: .union, operands: [operand(hole)])))
        }
    }
}
