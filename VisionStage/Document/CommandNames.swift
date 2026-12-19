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
        case "Add Option": String(localized: "Add Option", comment: "Undo action name: a presentation option layout was added.")
        case "Add Symbol": String(localized: "Add Symbol", comment: "Undo action name: a symbol definition was added.")
        case "Add View": String(localized: "Add View", comment: "Undo action name: a presentation viewpoint was saved.")
        case "Auto-Patch": String(localized: "Auto-Patch", comment: "Undo action name: fixtures were given DMX addresses automatically.")
        case "Delete": String(localized: "Delete")
        case "Delete Option": String(localized: "Delete Option", comment: "Undo action name: a presentation option was deleted.")
        case "Delete Symbol": String(localized: "Delete Symbol", comment: "Undo action name: a symbol definition was deleted.")
        case "Delete View": String(localized: "Delete View", comment: "Undo action name: a saved viewpoint was deleted.")
        case "Edit": String(localized: "Edit", comment: "Undo action name: a generic edit.")
        case "Edit Class": String(localized: "Edit Class", comment: "Undo action name: a class was changed.")
        case "Edit Deck": String(localized: "Edit Deck", comment: "Undo action name: a stage deck's parameters were changed.")
        case "Edit Layer": String(localized: "Edit Layer", comment: "Undo action name: a design layer was changed.")
        case "Edit Option": String(localized: "Edit Option", comment: "Undo action name: what a presentation option shows or hides was changed.")
        case "Edit Presentation": String(localized: "Edit Presentation", comment: "Undo action name: presentation views or options were changed.")
        case "Edit Symbol": String(localized: "Edit Symbol", comment: "Undo action name: a symbol definition was changed.")
        case "Edit View": String(localized: "Edit View", comment: "Undo action name: a saved presentation viewpoint was changed.")
        case "Group": String(localized: "undo.group", defaultValue: "Group", comment: "Undo action name (a verb): objects were grouped.")
        case "Move": String(localized: "Move")
        case "Patch": String(localized: "Patch")
        case "Renumber Fixtures": String(localized: "Renumber Fixtures", comment: "Undo action name: fixture IDs were renumbered.")
        case "Reorder Options": String(localized: "Reorder Options", comment: "Undo action name: presentation options were reordered.")
        case "Reorder Views": String(localized: "Reorder Views", comment: "Undo action name: saved viewpoints were reordered.")
        case "Set Class": String(localized: "Set Class", comment: "Undo action name: objects were moved to another class.")
        case "Set Layer": String(localized: "Set Layer", comment: "Undo action name: objects were moved to another design layer.")
        case "Ungroup": String(localized: "Ungroup", comment: "Undo action name (a verb): a group was dissolved.")
        case "Unpatch": String(localized: "Unpatch")
        default: actionName
        }
    }
}
