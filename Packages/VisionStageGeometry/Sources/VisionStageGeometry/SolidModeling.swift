import Foundation
import simd
import VisionStageCore

/// The modeling commands of card D4-01. Each function reads a document snapshot, evaluates the new
/// solid (so it can throw a ``SolidError`` before anything changes) and returns one undoable
/// command that stores the recipe and its mesh together. Pure: safe to call off the main thread
/// for big booleans, then apply the command on the main thread (check the document has not
/// changed in between).
///
/// Decisions:
/// - **Extrude converts the curve node in place** (same ID, layer, class and placement; the
///   profile moves into the recipe and the curves are removed), the way Vectorworks consumes a
///   2D object. "Back to Profile" turns an extrusion into curves again.
/// - **A boolean consumes its operands**: they are removed from the scene and kept inside the new
///   solid's recipe (non-destructive history), so they can still be edited, or put back as nodes
///   with "Release Operands". "Flatten" bakes the mesh and forgets the recipe.
/// - A solid's result mesh is replaced by a new mesh (new ID) on every edit; the old one is removed
///   unless another node still uses it.
public enum SolidModeling {
    public enum ModelingError: Error, Equatable, Sendable, CustomStringConvertible {
        case unknownNode(NodeID)
        case notAProfile(NodeID)
        case notASolid(NodeID)
        /// Profiles of several nodes must lie in one plane.
        case notCoplanar
        case hasChildren(NodeID)
        case notInScene(NodeID)
        case nested
        case notABoolean(NodeID)
        case badOperandPath

        public var description: String {
            switch self {
            case .unknownNode: "The object no longer exists."
            case .notAProfile: "Select a closed 2D shape to extrude."
            case .notASolid: "The object is not a solid (an extrusion, a boolean or a closed mesh)."
            case .notCoplanar: "The shapes are not in one plane."
            case .hasChildren: "Objects with children can't be combined."
            case .notInScene: "Only objects in the scene can be modelled."
            case .nested: "An object can't be combined with its own group."
            case .notABoolean: "The object is not a boolean solid."
            case .badOperandPath: "That part of the solid no longer exists."
            }
        }
    }

    // MARK: Queries

    /// True when the node has 2D curves that close at least one area (it can be extruded).
    public static func isProfile(_ node: StageNode) -> Bool {
        guard case .geometry(let g) = node.kind, g.solid == nil, let curves = g.curves?.curves, !curves.isEmpty else { return false }
        return !CurveMath.closedLoops(curves).isEmpty
    }

    /// True when the node can be a boolean operand: a closed solid recipe or plain closed meshes.
    /// (Closed meshes are only confirmed when the boolean is evaluated.)
    public static func isSolidCandidate(_ node: StageNode) -> Bool {
        guard case .geometry(let g) = node.kind else { return false }
        if let solid = g.solid { if case .extrusion(let e) = solid { return e.isClosed }; return true }
        return g.curves == nil && !g.items.isEmpty && g.items.allSatisfy { if case .mesh = $0.source { true } else { false } }
    }

    // MARK: Extrude

    /// Extrudes the closed curves of `nodeIDs` (the first node becomes the solid; the curves of the
    /// others are moved into its frame, must be coplanar with it, and their nodes are deleted).
    public static func extrude(_ nodeIDs: [NodeID], height: Double, topScale: Double = 1, capStart: Bool = true,
                               capEnd: Bool = true, in document: StageDocument, name: String? = nil,
                               meshID: MeshID = MeshID(), actionName: String = "Extrude") throws -> any DocumentCommand {
        guard let firstID = nodeIDs.first, let first = document.node(firstID) else {
            throw ModelingError.unknownNode(nodeIDs.first ?? NodeID())
        }
        guard case .geometry(let g) = first.kind, g.solid == nil, var curves = g.curves?.curves else { throw ModelingError.notAProfile(firstID) }
        let firstWorld = document.worldTransform(of: firstID) ?? first.transform
        for id in nodeIDs.dropFirst() {
            guard let node = document.node(id), case .geometry(let og) = node.kind, og.solid == nil, let more = og.curves?.curves else {
                throw ModelingError.notAProfile(id)
            }
            guard node.childIDs.isEmpty else { throw ModelingError.hasChildren(id) }
            let toFirst = firstWorld.inverse * (document.worldTransform(of: id) ?? node.transform)
            curves += try more.map { try $0.mapped(by: toFirst) }
        }
        let extrusion = Extrusion(profile: curves, height: height, topScale: topScale, capStart: capStart, capEnd: capEnd)
        let mesh = try ExtrusionMesher.mesh(extrusion)
        let kind = NodeKind.geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: meshID))], solid: .extrusion(extrusion)))
        var commands: [any DocumentCommand] = [
            SetSolidCommand(firstID, kind: kind, insertMeshes: [mesh.stageMesh(id: meshID, name: name ?? first.name)], actionName: actionName),
        ]
        if let name, name != first.name {
            commands.append(SetNodeValuesCommand(.name, name, of: [firstID], actionName: actionName))
        }
        if nodeIDs.count > 1 { commands.append(DeleteNodesCommand(Array(nodeIDs.dropFirst()), actionName: actionName)) }
        return commands.count == 1 ? commands[0] : CompositeCommand(actionName, commands)
    }

    // MARK: Edit

    /// Replaces a solid node's recipe (new height, taper, profile, operand …) and regenerates its
    /// mesh. Coalesces with the next edit of the same node (a height drag is one undo step).
    public static func setSolid(_ nodeID: NodeID, _ definition: SolidDefinition, in document: StageDocument,
                                meshID: MeshID = MeshID(), actionName: String = "Edit Solid") throws -> SetSolidCommand {
        guard let node = document.node(nodeID) else { throw ModelingError.unknownNode(nodeID) }
        guard case .geometry(var g) = node.kind, g.solid != nil else { throw ModelingError.notASolid(nodeID) }
        let mesh = try SolidEvaluator(document: document).mesh(definition)
        let old = resultMeshIDs(g)
        g.solid = definition
        g.items = [.mesh(MeshReference(meshID: meshID, materials: firstMaterials(g)))]
        g.curves = nil
        let stillUsed = document.referencedMeshIDs(excludingNode: nodeID).union(definition.meshReferences.map(\.meshID))
        return SetSolidCommand(nodeID, kind: .geometry(g), insertMeshes: [mesh.stageMesh(id: meshID, name: node.name)],
                               removeMeshIDs: old.filter { !stillUsed.contains($0) }, actionName: actionName)
    }

    /// Edits the extrusion of a node (the node's own recipe when `operandPath` is empty, else the
    /// extrusion of the operand at that path inside its boolean tree).
    public static func editExtrusion(_ nodeID: NodeID, operandPath: [Int] = [], in document: StageDocument,
                                     meshID: MeshID = MeshID(), actionName: String = "Edit Extrusion",
                                     _ body: (inout Extrusion) -> Void) throws -> SetSolidCommand {
        guard let solid = document.node(nodeID)?.kind.solid else { throw ModelingError.notASolid(nodeID) }
        guard case .extrusion(var e)? = solid.definition(at: operandPath) else { throw ModelingError.badOperandPath }
        body(&e)
        guard let updated = solid.replacing(at: operandPath, with: .extrusion(e)) else { throw ModelingError.badOperandPath }
        return try setSolid(nodeID, updated, in: document, meshID: meshID, actionName: actionName)
    }

    /// Replaces an extrusion's profile with the closed curves of another node, which is deleted.
    public static func replaceProfile(of nodeID: NodeID, with curveNodeID: NodeID, in document: StageDocument,
                                      meshID: MeshID = MeshID(), actionName: String = "Replace Profile") throws -> any DocumentCommand {
        guard let node = document.node(nodeID), case .extrusion(var e)? = node.kind.solid else { throw ModelingError.notASolid(nodeID) }
        guard let curveNode = document.node(curveNodeID), isProfile(curveNode), case .geometry(let g) = curveNode.kind,
              let curves = g.curves?.curves else { throw ModelingError.notAProfile(curveNodeID) }
        let toSolid = (document.worldTransform(of: nodeID) ?? node.transform).inverse * (document.worldTransform(of: curveNodeID) ?? curveNode.transform)
        e.profile = try curves.map { try $0.mapped(by: toSolid) }
        let set = try setSolid(nodeID, .extrusion(e), in: document, meshID: meshID, actionName: actionName)
        return CompositeCommand(actionName, [set, DeleteNodesCommand([curveNodeID], actionName: actionName)])
    }

    // MARK: Booleans

    /// Combines solids into a new boolean solid that keeps them as operands. The first node gives
    /// the frame, parent, layer and class of the result; for `.subtract` the others are cut from it.
    public static func boolean(_ operation: SolidBoolean.Operation, _ nodeIDs: [NodeID], in document: StageDocument,
                               name: String, nodeID newID: NodeID = NodeID(), meshID: MeshID = MeshID(),
                               actionName: String) throws -> any DocumentCommand {
        guard nodeIDs.count >= 2, Set(nodeIDs).count == nodeIDs.count else { throw SolidError.needsTwoOperands }
        for id in nodeIDs {
            guard let node = document.node(id) else { throw ModelingError.unknownNode(id) }
            guard document.isInScene(id) else { throw ModelingError.notInScene(id) }
            guard node.childIDs.isEmpty else { throw ModelingError.hasChildren(id) }
            guard isSolidCandidate(node) else { throw ModelingError.notASolid(id) }
            for other in nodeIDs where other != id && document.ancestorIDs(of: id).contains(other) { throw ModelingError.nested }
        }
        let first = document.node(nodeIDs[0])!
        let frame = document.worldTransform(of: first.id) ?? first.transform
        var operands: [SolidOperand] = []
        for id in nodeIDs {
            let node = document.node(id)!
            let toFrame = frame.inverse * (document.worldTransform(of: id) ?? node.transform)
            operands.append(SolidOperand(source: try operandSource(node), transform: toFrame, name: node.name,
                                         layerID: node.layerID, classID: node.classID, sourceNodeID: id))
        }
        let definition = SolidDefinition.boolean(SolidBoolean(operation: operation, operands: operands))
        let mesh = try SolidEvaluator(document: document).mesh(definition)

        // Insert the result where the first operand was (its index once the operands are gone).
        let parent = first.parent
        let siblings = document.childIDs(of: parent) ?? []
        let removed = Set(nodeIDs)
        let index = siblings.prefix { $0 != first.id }.filter { !removed.contains($0) }.count
        let resultNode = StageNode(id: newID, name: name,
                                   kind: .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: meshID))], solid: definition)),
                                   transform: first.transform, layerID: first.layerID, classID: first.classID)
        // Result meshes of solid operands are regenerated from their recipes when needed; drop
        // them unless something outside the operands still uses them.
        var keep = Set(definition.meshReferences.map(\.meshID))
        for node in document.nodes where !removed.contains(node.id) {
            for item in node.kind.geometryItems { if case .mesh(let r) = item.source { keep.insert(r.meshID) } }
            for r in node.kind.solid?.meshReferences ?? [] { keep.insert(r.meshID) }
        }
        var unused: [MeshID] = []
        for id in nodeIDs {
            guard case .geometry(let g) = document.node(id)!.kind, g.solid != nil else { continue }
            unused += resultMeshIDs(g).filter { !keep.contains($0) }
        }
        return CompositeCommand(actionName, [
            DeleteNodesCommand(nodeIDs, actionName: actionName),
            UpdateMeshesCommand(insert: [mesh.stageMesh(id: meshID, name: name)], remove: unused, actionName: actionName),
            InsertNodeCommand(resultNode, into: parent, at: index, actionName: actionName),
        ])
    }

    /// The node as a boolean operand source.
    static func operandSource(_ node: StageNode) throws -> SolidOperand.Source {
        guard case .geometry(let g) = node.kind else { throw ModelingError.notASolid(node.id) }
        if let solid = g.solid { return .solid(solid) }
        let meshItems = g.items.compactMap { item -> (MeshReference, StageTransform)? in
            if case .mesh(let ref) = item.source { (ref, item.transform) } else { nil }
        }
        guard !meshItems.isEmpty, meshItems.count == g.items.count else { throw ModelingError.notASolid(node.id) }
        if meshItems.count == 1, meshItems[0].1 == .identity { return .mesh(meshItems[0].0) }
        return .solid(.boolean(SolidBoolean(operation: .union, operands: meshItems.map {
            SolidOperand(source: .mesh($0.0), transform: $0.1, name: node.name, layerID: node.layerID, classID: node.classID)
        })))
    }

    // MARK: Flatten, release

    /// Keeps the solid's mesh and forgets its recipe (operand meshes nobody else uses are removed).
    public static func flatten(_ nodeID: NodeID, in document: StageDocument, actionName: String = "Flatten") throws -> SetSolidCommand {
        guard let node = document.node(nodeID), case .geometry(var g) = node.kind, let solid = g.solid else {
            throw ModelingError.notASolid(nodeID)
        }
        g.solid = nil
        let stillUsed = document.referencedMeshIDs(excludingNode: nodeID).union(resultMeshIDs(g))
        let unused = Array(Set(solid.meshReferences.map(\.meshID)).subtracting(stillUsed))
        return SetSolidCommand(nodeID, kind: .geometry(g), removeMeshIDs: unused, actionName: actionName)
    }

    /// Turns an extrusion back into its profile curves (the node keeps its ID and placement).
    public static func backToProfile(_ nodeID: NodeID, in document: StageDocument, actionName: String = "Back to Profile") throws -> SetSolidCommand {
        guard let node = document.node(nodeID), case .geometry(let g) = node.kind, case .extrusion(let e)? = g.solid else {
            throw ModelingError.notASolid(nodeID)
        }
        let stillUsed = document.referencedMeshIDs(excludingNode: nodeID)
        return SetSolidCommand(nodeID, kind: .geometry(FreeGeometry(curves: CurveSet(curves: e.profile))),
                               removeMeshIDs: resultMeshIDs(g).filter { !stillUsed.contains($0) }, actionName: actionName)
    }

    /// Replaces a boolean solid by its operands as separate nodes again (each placed where it is in
    /// the solid, on its own layer and class; solid operands get their meshes regenerated).
    public static func releaseOperands(_ nodeID: NodeID, in document: StageDocument, newIDs: [NodeID]? = nil,
                                       actionName: String = "Release Operands") throws -> any DocumentCommand {
        guard let node = document.node(nodeID), case .geometry(let g) = node.kind, case .boolean(let b)? = g.solid else {
            throw ModelingError.notABoolean(nodeID)
        }
        guard node.childIDs.isEmpty else { throw ModelingError.hasChildren(nodeID) }
        let parent = node.parent
        let index = (document.childIDs(of: parent) ?? []).firstIndex(of: nodeID) ?? 0
        let evaluator = SolidEvaluator(document: document)
        var newNodes: [StageNode] = []
        var newMeshes: [StageMesh] = []
        var taken = Set<NodeID>()
        for (i, operand) in b.operands.enumerated() {
            var id = newIDs?[safe: i] ?? operand.sourceNodeID ?? NodeID()
            if newIDs?[safe: i] == nil, document.contains(id) || taken.contains(id) { id = NodeID() }
            taken.insert(id)
            let kind: NodeKind
            switch operand.source {
            case .mesh(let ref):
                kind = .geometry(.mesh(ref))
            case .solid(let def):
                let meshID = MeshID()
                newMeshes.append(try evaluator.mesh(def).stageMesh(id: meshID, name: operand.name))
                kind = .geometry(FreeGeometry(items: [.mesh(MeshReference(meshID: meshID))], solid: def))
            }
            newNodes.append(StageNode(id: id, name: operand.name, kind: kind, transform: node.transform * operand.transform,
                                      layerID: operand.layerID ?? node.layerID, classID: operand.classID))
        }
        let stillUsed = document.referencedMeshIDs(excludingNode: nodeID).union(g.solid!.meshReferences.map(\.meshID))
        var commands: [any DocumentCommand] = [DeleteNodesCommand([nodeID], actionName: actionName)]
        commands.append(UpdateMeshesCommand(insert: newMeshes, remove: resultMeshIDs(g).filter { !stillUsed.contains($0) }, actionName: actionName))
        for (k, n) in newNodes.enumerated() { commands.append(InsertNodeCommand(n, into: parent, at: index + k, actionName: actionName)) }
        return CompositeCommand(actionName, commands)
    }

    // MARK: Helpers

    static func resultMeshIDs(_ g: FreeGeometry) -> [MeshID] {
        g.items.compactMap { if case .mesh(let r) = $0.source { r.meshID } else { nil } }
    }

    static func firstMaterials(_ g: FreeGeometry) -> [MaterialID?] {
        for item in g.items { if case .mesh(let r) = item.source { return r.materials } }
        return []
    }
}

extension SolidDefinition {
    /// The recipe at an operand path (`[]` = this one; `[i, j]` = operand j of operand i).
    public func definition(at path: [Int]) -> SolidDefinition? {
        guard let i = path.first else { return self }
        guard case .boolean(let b) = self, b.operands.indices.contains(i), case .solid(let def) = b.operands[i].source else { return nil }
        return def.definition(at: Array(path.dropFirst()))
    }

    /// This recipe with the one at `path` replaced, nil when the path doesn't exist.
    public func replacing(at path: [Int], with new: SolidDefinition) -> SolidDefinition? {
        guard let i = path.first else { return new }
        guard case .boolean(var b) = self, b.operands.indices.contains(i), case .solid(let def) = b.operands[i].source,
              let inner = def.replacing(at: Array(path.dropFirst()), with: new) else { return nil }
        b.operands[i].source = .solid(inner)
        return .boolean(b)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension Curve2D {
    /// The curve moved into another frame by a transform that keeps the XY plane (no tilt, no Z
    /// offset). Arcs and circles stay exact under rotation, translation and uniform scale; under
    /// anything else they become polylines.
    func mapped(by t: StageTransform) throws -> Curve2D {
        if t == .identity { return self }
        let m = t.matrix
        guard abs(m.columns.0.z) < 1e-9, abs(m.columns.1.z) < 1e-9, abs(m.columns.3.z) < 1e-6 else {
            throw SolidModeling.ModelingError.notCoplanar
        }
        let ax = SIMD2(m.columns.0.x, m.columns.0.y), ay = SIMD2(m.columns.1.x, m.columns.1.y), o = SIMD2(m.columns.3.x, m.columns.3.y)
        func map(_ p: SIMD2<Double>) -> SIMD2<Double> { o + p.x * ax + p.y * ay }
        let sx = simd_length(ax), sy = simd_length(ay)
        let similar = abs(sx - sy) < 1e-9 * max(sx, 1) && abs(simd_dot(ax, ay)) < 1e-9 * max(sx * sy, 1) && (ax.x * ay.y - ax.y * ay.x) > 0
        let rotation = atan2(ax.y, ax.x) * 180 / .pi
        switch self {
        case let .line(a, b): return .line(start: map(a), end: map(b))
        case let .polyline(p, closed): return .polyline(points: p.map(map), isClosed: closed)
        case let .cubicBezier(p, closed): return .cubicBezier(points: p.map(map), isClosed: closed)
        case let .circle(c, r):
            if similar { return .circle(center: map(c), radius: r * sx) }
            return .polyline(points: Array(flattened().dropLast()).map(map), isClosed: true)
        case let .arc(c, r, s, e):
            if similar { return .arc(center: map(c), radius: r * sx, startAngle: s + rotation, endAngle: e + rotation) }
            return .polyline(points: flattened().map(map), isClosed: false)
        }
    }
}
