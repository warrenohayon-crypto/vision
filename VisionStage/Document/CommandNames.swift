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
        case "Add Sheet": String(localized: "Add Sheet", comment: "Undo action name: a sheet (a page of drawings) was added.")
        case "Add Viewport": String(localized: "Add Viewport", comment: "Undo action name: a viewport was added to a sheet.")
        case "Add Rigging Points": String(localized: "Add Rigging Points")
        case "Add Option": String(localized: "Add Option", comment: "Undo action name: a presentation option layout was added.")
        case "Add Symbol": String(localized: "Add Symbol", comment: "Undo action name: a symbol definition was added.")
        case "Add View": String(localized: "Add View", comment: "Undo action name: a presentation viewpoint was saved.")
        case "Assign Circuit": String(localized: "Assign Circuit")
        case "Auto-Assign Circuits": String(localized: "Auto-Assign Circuits")
        case "Auto-Patch": String(localized: "Auto-Patch", comment: "Undo action name: fixtures were given DMX addresses automatically.")
        case "Delete": String(localized: "Delete")
        case "Delete Cue": String(localized: "Delete Cue", comment: "Undo action name: cues were deleted from the cue list.")
        case "Delete Look": String(localized: "Delete Look", comment: "Undo action name: a stored look was deleted.")
        case "Delete Option": String(localized: "Delete Option", comment: "Undo action name: a presentation option was deleted.")
        case "Delete Sheet": String(localized: "Delete Sheet", comment: "Undo action name: a sheet was deleted.")
        case "Delete Viewport": String(localized: "Delete Viewport", comment: "Undo action name: a viewport was removed from a sheet.")
        case "Delete Symbol": String(localized: "Delete Symbol", comment: "Undo action name: a symbol definition was deleted.")
        case "Delete View": String(localized: "Delete View", comment: "Undo action name: a saved viewpoint was deleted.")
        case "Edit": String(localized: "Edit", comment: "Undo action name: a generic edit.")
        case "Edit Class": String(localized: "Edit Class", comment: "Undo action name: a class was changed.")
        case "Edit Cue": String(localized: "Edit Cue", comment: "Undo action name: a cue's timing or name was changed.")
        case "Edit Deck": String(localized: "Edit Deck", comment: "Undo action name: a stage deck's parameters were changed.")
        case "Edit Sheet": String(localized: "Edit Sheet", comment: "Undo action name: a sheet's paper or title was changed.")
        case "Edit Sheets": String(localized: "Edit Sheets", comment: "Undo action name: the sheets were changed.")
        case "Edit Solid": String(localized: "Edit Solid", comment: "Undo action name: a modelled solid was changed.")
        case "Edit LED Wall": String(localized: "Edit LED Wall", comment: "Undo action name: an LED wall's parameters were changed.")
        case "Edit Line Array": String(localized: "Edit Line Array", comment: "Undo action name: a line array's parameters were changed.")
        case "Edit Layer": String(localized: "Edit Layer", comment: "Undo action name: a design layer was changed.")
        case "Edit Option": String(localized: "Edit Option", comment: "Undo action name: what a presentation option shows or hides was changed.")
        case "Edit Presentation": String(localized: "Edit Presentation", comment: "Undo action name: presentation views or options were changed.")
        case "Edit Title Block": String(localized: "Edit Title Block", comment: "Undo action name: the sheets' title block was changed.")
        case "Edit Viewport": String(localized: "Edit Viewport", comment: "Undo action name: a viewport on a sheet was moved, cropped or rescaled.")
        case "Edit Symbol": String(localized: "Edit Symbol", comment: "Undo action name: a symbol definition was changed.")
        case "Edit View": String(localized: "Edit View", comment: "Undo action name: a saved presentation viewpoint was changed.")
        case "Group": String(localized: "undo.group", defaultValue: "Group", comment: "Undo action name (a verb): objects were grouped.")
        case "Move": String(localized: "Move")
        case "Move Cue": String(localized: "Move Cue", comment: "Undo action name: cues were reordered in the cue list.")
        case "Patch": String(localized: "Patch")
        case "Power Setup": String(localized: "Power Setup")
        case "Record Cue": String(localized: "Record Cue", comment: "Undo action name: a look and a cue playing it were stored.")
        case "Remove Circuit": String(localized: "Remove Circuit")
        case "Rename Look": String(localized: "Rename Look", comment: "Undo action name: a stored look was renamed.")
        case "Renumber Fixtures": String(localized: "Renumber Fixtures", comment: "Undo action name: fixture IDs were renumbered.")
        case "Reorder Options": String(localized: "Reorder Options", comment: "Undo action name: presentation options were reordered.")
        case "Reorder Sheets": String(localized: "Reorder Sheets", comment: "Undo action name: sheets were reordered.")
        case "Reorder Views": String(localized: "Reorder Views", comment: "Undo action name: saved viewpoints were reordered.")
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
