//
//  ModelingController.swift
//  VisionStage
//
//  Free-form modeling in the app (card D4-01): Extrude a closed 2D shape, edit an extrusion's
//  height and taper, booleans (union, subtract, intersect) between solids, and Release Operands,
//  Flatten, Back to Profile, Replace Profile. The geometry and the commands are in the
//  VisionStageGeometry package; this is the UI-free glue (selection, the two-step pick a boolean
//  needs while the app has single selection, background evaluation, messages). One controller per
//  document window, shared by the inspector, the menu and the visionOS panel. Foundation,
//  Observation and the packages only, so AppLogicTests compiles and checks it on a Mac.
//

import Foundation
import Observation
import VisionStageCore
import VisionStageGeometry

@Observable
final class ModelingController {
    /// What a two-step pick does with the second object.
    enum PickPurpose: Equatable {
        case boolean(SolidBoolean.Operation)
        /// The picked closed shape becomes the extrusion's profile.
        case replaceProfile
    }

    struct Pick: Equatable {
        var purpose: PickPurpose
        var firstID: NodeID
    }

    /// The pick in progress: the next object selected completes it.
    private(set) var pick: Pick?
    /// A boolean is being evaluated in the background.
    private(set) var isComputing = false
    /// The height new extrusions get (the last one used), metres.
    var defaultHeight = 1.0
    @ObservationIgnored private(set) weak var editor: StageEditor?

    init(editor: StageEditor) { self.editor = editor }

    @ObservationIgnored private static var controllers: [ObjectIdentifier: ModelingController] = [:]

    /// The controller of `editor`'s window.
    static func `for`(_ editor: StageEditor) -> ModelingController {
        controllers = controllers.filter { $0.value.editor != nil }
        if let c = controllers[ObjectIdentifier(editor)] { return c }
        let c = ModelingController(editor: editor)
        controllers[ObjectIdentifier(editor)] = c
        return c
    }

    // MARK: Queries (the panel's copy of the document)

    private var document: StageDocument? { editor?.document }

    func canExtrude(_ id: NodeID) -> Bool {
        guard let node = document?.node(id) else { return false }
        return SolidModeling.isProfile(node)
    }

    func isSolid(_ id: NodeID) -> Bool { document?.node(id)?.kind.solid != nil }

    /// A closed solid or closed-looking mesh that a boolean can take.
    func canCombine(_ id: NodeID) -> Bool {
        guard let node = document?.node(id), document?.isInScene(id) == true else { return false }
        return SolidModeling.isSolidCandidate(node)
    }

    func solid(of id: NodeID) -> SolidDefinition? { document?.node(id)?.kind.solid }

    func extrusion(of id: NodeID, path: [Int] = []) -> Extrusion? {
        solid(of: id)?.definition(at: path)?.extrusion
    }

    /// The solid's enclosed volume (cubic metres), from its evaluated mesh.
    func volume(of id: NodeID) -> Double? {
        guard let doc = document, case .geometry(let g)? = doc.node(id)?.kind, g.solid != nil,
              case .mesh(let ref)? = g.items.first?.source, let mesh = doc.meshes[ref.meshID] else { return nil }
        return SolidMesh(mesh).volume
    }

    // MARK: Extrude and edit

    /// Extrudes the selected closed shape (it becomes the solid, keeping its place) and selects it.
    func extrude(_ id: NodeID, height: Double? = nil, topScale: Double = 1) {
        guard let editor else { return }
        let h = height ?? defaultHeight
        let actionName = ModelingText.extrude
        run(actionName) {
            try SolidModeling.extrude([id], height: h, topScale: topScale, in: editor.store.document,
                                      name: ModelingText.extrusionName, actionName: actionName)
        }
        if height != nil { defaultHeight = h }
    }

    /// Edits an extrusion (the node's own, or an operand's inside a boolean at `path`) as one
    /// undo step, or as a sample of the interaction `key` (a height drag).
    func editExtrusion(_ id: NodeID, path: [Int] = [], interaction key: AnyHashable? = nil, _ body: @escaping (inout Extrusion) -> Void) {
        guard let editor, let current = editor.store.document.node(id)?.kind.solid?.definition(at: path)?.extrusion else { return }
        var changed = current
        body(&changed)
        guard changed != current else { return }
        let actionName = ModelingText.editExtrusion
        let command: SetSolidCommand
        do {
            command = try SolidModeling.editExtrusion(id, operandPath: path, in: editor.store.document, actionName: actionName) { $0 = changed }
        } catch {
            report(error, actionName)
            return
        }
        if let key { editor.update(command, interaction: key) } else { editor.perform(command) }
        if path.isEmpty, changed.height != current.height { defaultHeight = changed.height }
    }

    func endInteraction(_ key: AnyHashable) { editor?.endInteraction(key) }
    func cancelInteraction(_ key: AnyHashable) { editor?.cancelInteraction(key) }

    /// Changes a boolean's operation (union / subtract / intersect) in place.
    func setOperation(_ id: NodeID, _ operation: SolidBoolean.Operation) {
        guard let editor, case .boolean(var b)? = solid(of: id), b.operation != operation else { return }
        b.operation = operation
        let actionName = ModelingText.title(operation)
        run(actionName) { try SolidModeling.setSolid(id, .boolean(b), in: editor.store.document, actionName: actionName) }
    }

    func flatten(_ id: NodeID) {
        guard let editor else { return }
        run(ModelingText.flatten) { try SolidModeling.flatten(id, in: editor.store.document, actionName: ModelingText.flatten) }
    }

    func backToProfile(_ id: NodeID) {
        guard let editor else { return }
        run(ModelingText.backToProfile) { try SolidModeling.backToProfile(id, in: editor.store.document, actionName: ModelingText.backToProfile) }
    }

    /// Puts a boolean's operands back as objects and selects the first one.
    func releaseOperands(_ id: NodeID) {
        guard let editor, case .boolean(let b)? = solid(of: id) else { return }
        let ids = b.operands.map { op in op.sourceNodeID.flatMap { editor.store.document.contains($0) ? nil : $0 } ?? NodeID() }
        run(ModelingText.releaseOperands, select: ids.first) {
            try SolidModeling.releaseOperands(id, in: editor.store.document, newIDs: ids, actionName: ModelingText.releaseOperands)
        }
    }

    // MARK: Two-step pick

    /// Starts a boolean (or a profile replacement) with `firstID`; the next object selected is the
    /// other operand. Selecting nothing, or the same object, keeps waiting; ``cancelPick()`` stops.
    func beginPick(_ purpose: PickPurpose, with firstID: NodeID) {
        pick = Pick(purpose: purpose, firstID: firstID)
    }

    func cancelPick() { pick = nil }

    /// Call when the selection changes: completes a pick in progress.
    func selectionChanged(to id: NodeID?) {
        guard let p = pick, let id, id != p.firstID, let editor else { return }
        pick = nil
        switch p.purpose {
        case .boolean(let op):
            guard canCombine(id) else {
                editor.errorMessage = ModelingText.notASolidMessage
                editor.selectedID = p.firstID
                return
            }
            combine(op, [p.firstID, id])
        case .replaceProfile:
            guard canExtrude(id) else {
                editor.errorMessage = ModelingText.notAProfileMessage
                editor.selectedID = p.firstID
                return
            }
            run(ModelingText.replaceProfile, select: p.firstID) {
                try SolidModeling.replaceProfile(of: p.firstID, with: id, in: editor.store.document, actionName: ModelingText.replaceProfile)
            }
        }
    }

    /// The text the pick banner shows.
    var pickPrompt: String? {
        guard let p = pick else { return nil }
        let name = document?.node(p.firstID)?.name ?? ""
        switch p.purpose {
        case .boolean(.union): return String(localized: "Select the solid to unite with “\(name)”.", comment: "Modelling: two-step pick prompt.")
        case .boolean(.subtract): return String(localized: "Select the solid to subtract from “\(name)”.", comment: "Modelling: two-step pick prompt.")
        case .boolean(.intersect): return String(localized: "Select the solid to intersect with “\(name)”.", comment: "Modelling: two-step pick prompt.")
        case .replaceProfile: return String(localized: "Select the closed shape that becomes the profile of “\(name)”.", comment: "Modelling: two-step pick prompt.")
        }
    }

    /// Evaluates the boolean off the main thread, then applies it if the document hasn't changed
    /// meanwhile, and selects the result.
    func combine(_ operation: SolidBoolean.Operation, _ ids: [NodeID]) {
        guard let editor, !isComputing else { return }
        let doc = editor.store.document
        let revision = editor.store.revision
        let name = ModelingText.resultName(operation)
        let actionName = ModelingText.title(operation)
        let newID = NodeID()
        isComputing = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SolidModeling.boolean(operation, ids, in: doc, name: name, nodeID: newID, actionName: actionName) }
            }.value
            isComputing = false
            switch result {
            case .success(let command):
                guard editor.store.revision == revision else {
                    editor.errorMessage = ModelingText.changedMessage
                    return
                }
                if editor.perform(command) { editor.selectedID = newID }
            case .failure(let error):
                report(error, actionName)
            }
        }
    }

    // MARK: Helpers

    /// Builds a command (reporting a failure) and applies it; selects `select` afterwards.
    @discardableResult
    private func run(_ actionName: String, select: NodeID? = nil, _ make: () throws -> any DocumentCommand) -> Bool {
        guard let editor else { return false }
        do {
            let command = try make()
            guard editor.perform(command) else { return false }
            if let select { editor.selectedID = select }
            return true
        } catch {
            report(error, actionName)
            return false
        }
    }

    private func report(_ error: Error, _ actionName: String) {
        editor?.errorMessage = String(localized: "\(actionName): \(ModelingText.message(for: error))", comment: "An edit that failed: the edit’s name, then the reason.")
    }
}

/// The modelling names and messages, in the UI language.
enum ModelingText {
    static var extrude: String { String(localized: "Extrude", comment: "Modelling: turn a closed 2D shape into a solid (command and undo name).") }
    static var extrusionName: String { String(localized: "Extrusion", comment: "Name of a new extruded solid.") }
    static var editExtrusion: String { String(localized: "Edit Extrusion", comment: "Undo action name: an extrusion's height, taper or profile changed.") }
    static var flatten: String { String(localized: "Flatten", comment: "Modelling: keep a solid's shape and forget how it was made (command and undo name).") }
    static var backToProfile: String { String(localized: "Back to Profile", comment: "Modelling: turn an extrusion back into its 2D shape (command and undo name).") }
    static var releaseOperands: String { String(localized: "Release Operands", comment: "Modelling: split a boolean solid back into the solids it was made from (command and undo name).") }
    static var replaceProfile: String { String(localized: "Replace Profile", comment: "Modelling: give an extrusion another 2D shape (undo name).") }

    static func title(_ op: SolidBoolean.Operation) -> String {
        switch op {
        case .union: String(localized: "Union", comment: "Modelling: boolean operation that joins solids (command and undo name).")
        case .subtract: String(localized: "Subtract", comment: "Modelling: boolean operation that cuts one solid with another (command and undo name).")
        case .intersect: String(localized: "Intersect", comment: "Modelling: boolean operation that keeps what solids share (command and undo name).")
        }
    }

    /// The name of a new boolean solid.
    static func resultName(_ op: SolidBoolean.Operation) -> String {
        switch op {
        case .union: String(localized: "solid.name.union", defaultValue: "Union", comment: "Name of a new solid made by joining solids.")
        case .subtract: String(localized: "solid.name.subtract", defaultValue: "Subtraction", comment: "Name of a new solid made by cutting one solid with another.")
        case .intersect: String(localized: "solid.name.intersect", defaultValue: "Intersection", comment: "Name of a new solid made of what solids share.")
        }
    }

    static var notASolidMessage: String {
        String(localized: "Pick a solid: an extrusion, a boolean solid or a closed mesh.", comment: "Modelling: the picked object can't be used in a boolean.")
    }
    static var notAProfileMessage: String {
        String(localized: "Pick a closed 2D shape.", comment: "Modelling: the picked object can't become a profile.")
    }
    static var changedMessage: String {
        String(localized: "The document changed while the solid was being computed. Try again.", comment: "Modelling: a background boolean was discarded.")
    }

    /// A modelling error in the UI language.
    static func message(for error: Error) -> String {
        switch error {
        case let e as SolidError:
            switch e {
            case .noClosedProfile: return String(localized: "The shape is not closed.", comment: "Modelling error.")
            case .selfIntersectingProfile: return String(localized: "The shape crosses itself.", comment: "Modelling error.")
            case .zeroHeight: return String(localized: "The height can’t be zero.", comment: "Modelling error.")
            case .invalidTaper: return String(localized: "The taper must be more than 0 %.", comment: "Modelling error.")
            case .notClosed: return String(localized: "One of the objects is not a closed solid (an extrusion with an open end, or a mesh with holes).", comment: "Modelling error.")
            case .unknownMesh: return String(localized: "A mesh of the solid is missing.", comment: "Modelling error.")
            case .emptyResult: return String(localized: "Nothing is left: the solids don’t overlap.", comment: "Modelling error.")
            case .needsTwoOperands: return String(localized: "A boolean needs two solids.", comment: "Modelling error.")
            case .kernel(let why): return String(localized: "The geometry kernel failed (\(why)).", comment: "Modelling error, with the kernel's own English reason.")
            }
        case let e as SolidModeling.ModelingError:
            switch e {
            case .notCoplanar: return String(localized: "The shapes are not in the same plane.", comment: "Modelling error.")
            case .hasChildren: return String(localized: "Objects with children can’t be combined.", comment: "Modelling error.")
            case .notInScene: return String(localized: "Only objects in the scene can be modelled.", comment: "Modelling error.")
            case .nested: return String(localized: "An object can’t be combined with its own group.", comment: "Modelling error.")
            case .notAProfile: return notAProfileMessage
            case .notASolid, .notABoolean: return notASolidMessage
            case .unknownNode, .badOperandPath: return String(localized: "The object no longer exists.", comment: "Modelling error.")
            }
        default:
            return String(describing: error)
        }
    }
}
