//
//  VisionStageApp.swift
//  VisionStage
//
//  Created by Warren Ohayon on 05/03/2026.
//

import SwiftUI

// MARK: - App Entry Point

@main
struct VisionStageApp: App {
    @State private var stageModel = StageViewModel()

    var body: some Scene {
        // One window (control panel) per open `.vstage` document (Files and iCloud Drive).
        DocumentGroup(newDocument: { StageFileDocument.empty() }) { configuration in
            ContentView(document: configuration.document)
                .environment(stageModel)
        }
        #if os(visionOS)
        .defaultSize(width: 900, height: 600)
        #else
        // Room for the scene list, the 3D or plan view and the inspector.
        .defaultSize(width: 1400, height: 860)
        #endif
        .commands { ImportExportCommands() }
        .commands { PatchCommands() }
        .commands { SheetsCommands() }
        .commands { LiveInputCommands() }
        .commands { LooksCuesCommands() }
        .commands { ProductionCommands() }
        #if !os(visionOS)
        // Present menu (P3-02): Mac, and iPad with a keyboard.
        .commands { PresentationMenuCommands() }
        #endif
        .commands { ModelingCommands() }
        #if os(macOS)
        // File > New from the demo rig (the Mac has no document launch screen).
        .commands { DemoDocumentCommands() }
        // App menu > About VisionStage, with the acknowledgements.
        .commands { AboutCommands() }
        .commands { PhotorealRenderCommands() }
        #endif

        #if !os(macOS)
        // The document browser's launch screen: a blank document or the demo rig.
        DocumentGroupLaunchScene("VisionStage") {
            NewDocumentButton("New Document")
            NewDocumentButton("New from Demo Rig", for: StageFileDocument.self) {
                try StageFileDocument.demo()
            }
        }
        #endif

        #if os(visionOS)
        // 3D immersive space for the stage of the active document
        ImmersiveSpace(id: StageViewModel.immersiveSpaceID) {
            ImmersiveSpaceRoot()
                .environment(stageModel)
                // Keep the toolbar button in sync even when the space is
                // closed by the system (e.g. Digital Crown) rather than the button.
                .onAppear { stageModel.isImmersiveSpaceOpen = true }
                .onDisappear { stageModel.isImmersiveSpaceOpen = false }
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
        #endif
    }
}
