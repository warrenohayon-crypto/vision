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
        .defaultSize(width: 900, height: 600)
        #if os(macOS)
        // File > New from the demo rig (the Mac has no document launch screen).
        .commands { DemoDocumentCommands() }
        #endif

        #if !os(macOS)
        // The document browser's launch screen: a blank document or the demo rig.
        DocumentGroupLaunchScene("Stage Vision") {
            NewDocumentButton("Nouveau document")
            NewDocumentButton("Nouveau depuis le rig de démo", for: StageFileDocument.self) {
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
