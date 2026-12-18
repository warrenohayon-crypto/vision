//
//  StageViewModel.swift
//  VisionStage
//

import Observation

// MARK: - App state

/// State shared by the app's scenes (card F-08). Each document window has its own
/// ``StageEditor`` (its `DocumentStore`, selection and undo history, held by the
/// ``StageFileDocument``); this model says which of them the 3D space shows, and how.
@Observable
final class StageViewModel {
    static let immersiveSpaceID = "StageSpace"

    /// The document shown in the 3D space: the one whose window last opened or took over the
    /// space. Cleared when that window closes (the space closes with it).
    var activeEditor: StageEditor?

    var isImmersiveSpaceOpen = false

    /// How big the rig is shown in the 3D space (P0-12). Tabletop by default,
    /// so the whole rig is visible on opening.
    var displayScale: DisplayScale = .tabletop
}
