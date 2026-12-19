import Foundation

/// Why a presentation edit could not be built.
public enum PresentationError: Error, Equatable, Sendable {
    case unknownViewpoint(ViewpointID)
    case unknownOption(PresentationOptionID)
    case duplicateViewpoint(ViewpointID)
    case duplicateOption(PresentationOptionID)
}

/// Undoable edits of the document's views and options (P3-02). Each builds a
/// ``SetDocumentTablesCommand`` that replaces the whole setup, so undo restores it exactly. The
/// action names are English defaults; the app passes its own localized names.
extension SetDocumentTablesCommand {
    /// Replaces the setup with `setup`.
    public static func setPresentation(_ setup: PresentationSetup, actionName: String = "Edit Presentation") -> Self {
        Self(DocumentTablesEdit(presentation: setup), actionName: actionName)
    }

    // MARK: Views

    /// Adds a view at `index` (default: last).
    public static func addViewpoint(_ viewpoint: PresentationViewpoint, at index: Int? = nil, in document: StageDocument,
                                    actionName: String = "Add View") throws -> Self {
        var setup = document.presentationSetup
        guard setup.viewpoint(viewpoint.id) == nil else { throw PresentationError.duplicateViewpoint(viewpoint.id) }
        let i = min(max(index ?? setup.viewpoints.count, 0), setup.viewpoints.count)
        setup.viewpoints.insert(viewpoint, at: i)
        return setPresentation(setup, actionName: actionName)
    }

    /// Edits a view in place (rename, new camera, scale, visibility, options). Its ID is kept.
    public static func editViewpoint(_ id: ViewpointID, in document: StageDocument, actionName: String = "Edit View",
                                     _ body: (inout PresentationViewpoint) -> Void) throws -> Self {
        var setup = document.presentationSetup
        guard let i = setup.viewpoints.firstIndex(where: { $0.id == id }) else { throw PresentationError.unknownViewpoint(id) }
        body(&setup.viewpoints[i])
        setup.viewpoints[i].id = id
        return setPresentation(setup, actionName: actionName)
    }

    /// Moves a view to `index` in the list without it (0 = first, count - 1 = last).
    public static func moveViewpoint(_ id: ViewpointID, to index: Int, in document: StageDocument,
                                     actionName: String = "Reorder Views") throws -> Self {
        var setup = document.presentationSetup
        guard let i = setup.viewpoints.firstIndex(where: { $0.id == id }) else { throw PresentationError.unknownViewpoint(id) }
        let item = setup.viewpoints.remove(at: i)
        setup.viewpoints.insert(item, at: min(max(index, 0), setup.viewpoints.count))
        return setPresentation(setup, actionName: actionName)
    }

    public static func removeViewpoint(_ id: ViewpointID, in document: StageDocument,
                                       actionName: String = "Delete View") throws -> Self {
        var setup = document.presentationSetup
        guard setup.viewpoint(id) != nil else { throw PresentationError.unknownViewpoint(id) }
        setup.viewpoints.removeAll { $0.id == id }
        return setPresentation(setup, actionName: actionName)
    }

    // MARK: Options

    public static func addOption(_ option: PresentationOption, at index: Int? = nil, in document: StageDocument,
                                 actionName: String = "Add Option") throws -> Self {
        var setup = document.presentationSetup
        guard setup.option(option.id) == nil else { throw PresentationError.duplicateOption(option.id) }
        let i = min(max(index ?? setup.options.count, 0), setup.options.count)
        setup.options.insert(option, at: i)
        return setPresentation(setup, actionName: actionName)
    }

    /// Edits an option in place (rename, group, overrides). Its ID is kept.
    public static func editOption(_ id: PresentationOptionID, in document: StageDocument, actionName: String = "Edit Option",
                                  _ body: (inout PresentationOption) -> Void) throws -> Self {
        var setup = document.presentationSetup
        guard let i = setup.options.firstIndex(where: { $0.id == id }) else { throw PresentationError.unknownOption(id) }
        body(&setup.options[i])
        setup.options[i].id = id
        return setPresentation(setup, actionName: actionName)
    }

    public static func moveOption(_ id: PresentationOptionID, to index: Int, in document: StageDocument,
                                  actionName: String = "Reorder Options") throws -> Self {
        var setup = document.presentationSetup
        guard let i = setup.options.firstIndex(where: { $0.id == id }) else { throw PresentationError.unknownOption(id) }
        let item = setup.options.remove(at: i)
        setup.options.insert(item, at: min(max(index, 0), setup.options.count))
        return setPresentation(setup, actionName: actionName)
    }

    /// Removes an option, and drops it from the views that switch it on. A view left with no
    /// option to switch on goes back to keeping the current selection (`optionIDs` nil).
    public static func removeOption(_ id: PresentationOptionID, in document: StageDocument,
                                    actionName: String = "Delete Option") throws -> Self {
        var setup = document.presentationSetup
        guard setup.option(id) != nil else { throw PresentationError.unknownOption(id) }
        setup.options.removeAll { $0.id == id }
        for i in setup.viewpoints.indices {
            if let ids = setup.viewpoints[i].optionIDs, ids.contains(id) {
                let rest = ids.filter { $0 != id }
                setup.viewpoints[i].optionIDs = rest.isEmpty ? nil : rest
            }
        }
        return setPresentation(setup, actionName: actionName)
    }
}
