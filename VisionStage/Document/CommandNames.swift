//
//  CommandNames.swift
//  VisionStage
//
//  Undo/redo action names in the UI language (CONTENT-01). VisionStageCore's commands carry
//  English default action names ("Move", "Patch", "Auto-Patch" …) for callers that don't pass
//  their own. `StageEditor` sends every command's name through here, so a command built with its
//  default name still shows French in French; a name the app already localized, or any other
//  name, passes through unchanged. UI-free.
//

import Foundation

enum CommandNames {
    /// `actionName` in the UI language when it is one of the core commands' English defaults.
    static func localized(_ actionName: String) -> String {
        switch actionName {
        case "Add": String(localized: "Add")
        case "Add Cue": String(localized: "Add Cue", comment: "Undo action name: a cue was added to the cue list.")
        case "Add Symbol": String(localized: "Add Symbol", comment: "Undo action name: a symbol definition was added.")
        case "Auto-Patch": String(localized: "Auto-Patch", comment: "Undo action name: fixtures were given DMX addresses automatically.")
        case "Delete": String(localized: "Delete")
        case "Delete Cue": String(localized: "Delete Cue", comment: "Undo action name: cues were deleted from the cue list.")
        case "Delete Look": String(localized: "Delete Look", comment: "Undo action name: a stored look was deleted.")
        case "Delete Symbol": String(localized: "Delete Symbol", comment: "Undo action name: a symbol definition was deleted.")
        case "Edit": String(localized: "Edit", comment: "Undo action name: a generic edit.")
        case "Edit Class": String(localized: "Edit Class", comment: "Undo action name: a class was changed.")
        case "Edit Cue": String(localized: "Edit Cue", comment: "Undo action name: a cue's timing or name was changed.")
        case "Edit Deck": String(localized: "Edit Deck", comment: "Undo action name: a stage deck's parameters were changed.")
        case "Edit Layer": String(localized: "Edit Layer", comment: "Undo action name: a design layer was changed.")
        case "Edit Symbol": String(localized: "Edit Symbol", comment: "Undo action name: a symbol definition was changed.")
        case "Group": String(localized: "undo.group", defaultValue: "Group", comment: "Undo action name (a verb): objects were grouped.")
        case "Move": String(localized: "Move")
        case "Move Cue": String(localized: "Move Cue", comment: "Undo action name: cues were reordered in the cue list.")
        case "Patch": String(localized: "Patch")
        case "Record Cue": String(localized: "Record Cue", comment: "Undo action name: a look and a cue playing it were stored.")
        case "Rename Look": String(localized: "Rename Look", comment: "Undo action name: a stored look was renamed.")
        case "Renumber Fixtures": String(localized: "Renumber Fixtures", comment: "Undo action name: fixture IDs were renumbered.")
        case "Set Class": String(localized: "Set Class", comment: "Undo action name: objects were moved to another class.")
        case "Set Layer": String(localized: "Set Layer", comment: "Undo action name: objects were moved to another design layer.")
        case "Store Look": String(localized: "Store Look", comment: "Undo action name: a look was stored.")
        case "Ungroup": String(localized: "Ungroup", comment: "Undo action name (a verb): a group was dissolved.")
        case "Unpatch": String(localized: "Unpatch")
        case "Update Look": String(localized: "Update Look", comment: "Undo action name: a stored look was updated from the programmer.")
        default: actionName
        }
    }
}
