//
//  StageEditor+Presentation.swift
//  VisionStage
//
//  Editing the document's presentation views and options (card P3-02), one undo step each, with
//  the undo names in the UI language. UI-free.
//

import Foundation
import VisionStageCore

extension StageEditor {
    var presentationSetup: PresentationSetup { document.presentationSetup }

    // MARK: Views

    /// A name for a new view: "View 1", "View 2" … (the first number not taken).
    func nextViewpointName() -> String {
        let names = Set(presentationSetup.viewpoints.map(\.name))
        var n = presentationSetup.viewpoints.count + 1
        while names.contains(String(localized: "View \(n)", comment: "Default name of a saved presentation viewpoint.")) { n += 1 }
        return String(localized: "View \(n)", comment: "Default name of a saved presentation viewpoint.")
    }

    /// Adds a view at `pose` and `scale`, recording the current layer and class visibility, after
    /// the last one (or right after `after`). Returns its ID.
    @discardableResult
    func addViewpoint(pose: ViewpointPose, scale: PresentationScale, name: String? = nil,
                      after: ViewpointID? = nil) -> ViewpointID? {
        let viewpoint = PresentationViewpoint(name: name ?? nextViewpointName(), eye: pose.eye, target: pose.target,
                                              scale: scale, visibility: .layersAndClasses(of: document))
        let index = after.flatMap { id in presentationSetup.viewpoints.firstIndex { $0.id == id } }.map { $0 + 1 }
        guard let command = try? SetDocumentTablesCommand.addViewpoint(viewpoint, at: index, in: document,
                                                                         actionName: String(localized: "Add View", comment: "Undo action name: a presentation viewpoint was saved.")),
              perform(command) else { return nil }
        return viewpoint.id
    }

    /// Moves a view's camera to `pose` (and scale), and records the current layer and class visibility.
    func updateViewpoint(_ id: ViewpointID, pose: ViewpointPose, scale: PresentationScale) {
        let visibility = VisibilityOverrides.layersAndClasses(of: document)
        editViewpoint(id, String(localized: "Update View", comment: "Undo action name: a saved viewpoint was moved to the current view.")) {
            $0 = PresentationViewpoint(id: $0.id, name: $0.name, eye: pose.eye, target: pose.target, scale: scale,
                                       visibility: visibility, optionIDs: $0.optionIDs)
        }
    }

    func renameViewpoint(_ id: ViewpointID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, presentationSetup.viewpoint(id)?.name != trimmed else { return }
        editViewpoint(id, String(localized: "Rename View", comment: "Undo action name: a saved viewpoint was renamed.")) { $0.name = trimmed }
    }

    func setViewpointScale(_ id: ViewpointID, _ scale: PresentationScale) {
        guard presentationSetup.viewpoint(id)?.scale != scale else { return }
        editViewpoint(id, String(localized: "Change View Scale", comment: "Undo action name: a saved viewpoint's scale mode was changed.")) { $0.scale = scale }
    }

    /// The options a view switches on (nil: keep the current ones).
    func setViewpointOptions(_ id: ViewpointID, _ optionIDs: [PresentationOptionID]?) {
        let ids = optionIDs.map { presentationSetup.normalizedSelection($0) }
        guard presentationSetup.viewpoint(id)?.optionIDs != ids else { return }
        editViewpoint(id, String(localized: "Change View Options", comment: "Undo action name: the options a saved viewpoint switches on were changed.")) { $0.optionIDs = ids }
    }

    /// Moves a view to position `index` in the list.
    func moveViewpoint(_ id: ViewpointID, to index: Int) {
        guard let from = presentationSetup.viewpoints.firstIndex(where: { $0.id == id }), from != index,
              let command = try? SetDocumentTablesCommand.moveViewpoint(id, to: index, in: document,
                                                                          actionName: String(localized: "Reorder Views", comment: "Undo action name: saved viewpoints were reordered."))
        else { return }
        perform(command)
    }

    /// SwiftUI's `onMove` (offsets in the list, destination before the move).
    func moveViewpoints(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard source.count == 1, let from = source.first, presentationSetup.viewpoints.indices.contains(from) else { return }
        let id = presentationSetup.viewpoints[from].id
        moveViewpoint(id, to: destination > from ? destination - 1 : destination)
    }

    func deleteViewpoint(_ id: ViewpointID) {
        guard let command = try? SetDocumentTablesCommand.removeViewpoint(id, in: document,
                                                                            actionName: String(localized: "Delete View", comment: "Undo action name: a saved viewpoint was deleted."))
        else { return }
        perform(command)
    }

    private func editViewpoint(_ id: ViewpointID, _ actionName: String, _ body: (inout PresentationViewpoint) -> Void) {
        guard let command = try? SetDocumentTablesCommand.editViewpoint(id, in: document, actionName: actionName, body) else { return }
        perform(command)
    }

    // MARK: Options

    /// A name for a new option: "Option A", "Option B" … then "Option 27" and on.
    func nextOptionName() -> String {
        let names = Set(presentationSetup.options.map(\.name))
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        for letter in letters where !names.contains(String(localized: "Option \(letter)", comment: "Default name of a presentation option layout (A, B, C …).")) {
            return String(localized: "Option \(letter)", comment: "Default name of a presentation option layout (A, B, C …).")
        }
        return String(localized: "Option \(presentationSetup.options.count + 1)", comment: "Default name of a presentation option layout, by number.")
    }

    /// Adds an option in `group` with no overrides. Returns its ID.
    @discardableResult
    func addOption(name: String? = nil, group: String = "") -> PresentationOptionID? {
        let option = PresentationOption(name: name ?? nextOptionName(), group: group)
        guard let command = try? SetDocumentTablesCommand.addOption(option, in: document,
                                                                      actionName: String(localized: "Add Option", comment: "Undo action name: a presentation option layout was added.")),
              perform(command) else { return nil }
        return option.id
    }

    func renameOption(_ id: PresentationOptionID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, presentationSetup.option(id)?.name != trimmed else { return }
        editOption(id, String(localized: "Rename Option", comment: "Undo action name: a presentation option was renamed.")) { $0.name = trimmed }
    }

    func setOptionGroup(_ id: PresentationOptionID, to group: String) {
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard presentationSetup.option(id)?.group != trimmed else { return }
        editOption(id, String(localized: "Change Option Group", comment: "Undo action name: a presentation option was moved to another group of alternatives.")) { $0.group = trimmed }
    }

    /// Shows (true), hides (false) or stops overriding (nil) a layer in an option.
    func setOptionLayer(_ id: PresentationOptionID, _ layer: LayerID, _ visible: Bool?) {
        guard presentationSetup.option(id)?.overrides.layers[layer] != visible else { return }
        editOption(id, Self.editOptionName) { $0.overrides.layers[layer] = visible }
    }

    func setOptionClass(_ id: PresentationOptionID, _ cls: ClassID, _ visible: Bool?) {
        guard presentationSetup.option(id)?.overrides.classes[cls] != visible else { return }
        editOption(id, Self.editOptionName) { $0.overrides.classes[cls] = visible }
    }

    func setOptionNode(_ id: PresentationOptionID, _ node: NodeID, _ visible: Bool?) {
        guard presentationSetup.option(id)?.overrides.nodes[node] != visible else { return }
        editOption(id, Self.editOptionName) { $0.overrides.nodes[node] = visible }
    }

    /// Makes the option show the document's current layer and class visibility (its node
    /// overrides stay).
    func captureOptionVisibility(_ id: PresentationOptionID) {
        let captured = VisibilityOverrides.layersAndClasses(of: document)
        editOption(id, String(localized: "Capture Visibility", comment: "Undo action name: an option took the current layer and class visibility.")) {
            $0.overrides.layers = captured.layers
            $0.overrides.classes = captured.classes
        }
    }

    func moveOptions(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard source.count == 1, let from = source.first, presentationSetup.options.indices.contains(from) else { return }
        let id = presentationSetup.options[from].id
        let index = destination > from ? destination - 1 : destination
        guard index != from, let command = try? SetDocumentTablesCommand.moveOption(id, to: index, in: document,
                                                                                      actionName: String(localized: "Reorder Options", comment: "Undo action name: presentation options were reordered."))
        else { return }
        perform(command)
    }

    func deleteOption(_ id: PresentationOptionID) {
        guard let command = try? SetDocumentTablesCommand.removeOption(id, in: document,
                                                                         actionName: String(localized: "Delete Option", comment: "Undo action name: a presentation option was deleted."))
        else { return }
        perform(command)
    }

    private static var editOptionName: String {
        String(localized: "Edit Option", comment: "Undo action name: what a presentation option shows or hides was changed.")
    }

    private func editOption(_ id: PresentationOptionID, _ actionName: String, _ body: (inout PresentationOption) -> Void) {
        guard let command = try? SetDocumentTablesCommand.editOption(id, in: document, actionName: actionName, body) else { return }
        perform(command)
    }

    // MARK: Default view

    /// A view from the audience of the visible scene (when no 3D view can say where the camera is).
    func defaultViewpointPose() -> ViewpointPose {
        let doc = document
        let world = doc.worldTransforms()
        return ViewpointMath.audienceView(of: doc.visibleSceneNodeIDs().compactMap { world[$0]?.translation })
    }
}
