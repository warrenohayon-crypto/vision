import Foundation
import simd
import VisionStageCore

/// Evaluates solid recipes into meshes. Extrusions are tessellated directly; booleans go through
/// Manifold with every operand placed in the boolean's frame. Pure and thread-safe: call it off the
/// main thread for big booleans (R-04: ~10–20 ms per boolean on 20k triangles on an M4).
public struct SolidEvaluator: Sendable {
    /// Where mesh operands come from (normally the document's mesh table).
    public var meshes: @Sendable (MeshID) -> StageMesh?

    public init(meshes: @escaping @Sendable (MeshID) -> StageMesh?) { self.meshes = meshes }

    public init(document: StageDocument) {
        let table = document.meshes
        self.init { table[$0] }
    }

    /// The solid's mesh in its node's local frame.
    public func mesh(_ definition: SolidDefinition) throws -> SolidMesh {
        switch definition {
        case .extrusion(let e):
            return try ExtrusionMesher.mesh(e)
        case .boolean(let b):
            let result = try kernelSolid(.boolean(b))
            let mesh = result.mesh()
            guard !mesh.isEmpty else { throw SolidError.emptyResult }
            return mesh
        }
    }

    /// The solid as a Manifold solid (operands must be closed).
    func kernelSolid(_ definition: SolidDefinition) throws -> KernelSolid {
        switch definition {
        case .extrusion(let e):
            guard e.isClosed else { throw SolidError.notClosed("open end") }
            return try KernelSolid(try ExtrusionMesher.mesh(e))
        case .boolean(let b):
            guard b.operands.count >= 2 else { throw SolidError.needsTwoOperands }
            let solids = try b.operands.map(operandSolid)
            let result: KernelSolid
            switch b.operation {
            case .union:
                result = KernelSolid.union(solids)
            case .subtract:
                let tools = solids.dropFirst()
                result = solids[0].subtracting(tools.count == 1 ? tools.first! : KernelSolid.union(Array(tools)))
            case .intersect:
                result = solids.dropFirst().reduce(solids[0]) { $0.intersection($1) }
            }
            try result.check()
            return result
        }
    }

    private func operandSolid(_ operand: SolidOperand) throws -> KernelSolid {
        switch operand.source {
        case .solid(let def):
            if operand.transform == .identity { return try kernelSolid(def) }
            // Nested booleans are evaluated in their own frame, then moved as a mesh.
            if case .extrusion(let e) = def {
                guard e.isClosed else { throw SolidError.notClosed("open end") }
                return try KernelSolid(try ExtrusionMesher.mesh(e).transformed(by: operand.transform))
            }
            return try KernelSolid(try kernelSolid(def).mesh().transformed(by: operand.transform))
        case .mesh(let ref):
            guard let stored = meshes(ref.meshID) else { throw SolidError.unknownMesh }
            return try KernelSolid(SolidMesh(stored).transformed(by: operand.transform))
        }
    }
}
