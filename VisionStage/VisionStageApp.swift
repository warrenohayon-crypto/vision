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
    @StateObject private var stageModel = StageViewModel()

    var body: some Scene {
        // Main 2D window (control panel)
        WindowGroup("Stage Vision", id: "main") {
            ContentView()
                .environmentObject(stageModel)
                // Lets the 3D space's "show panel" know whether it's closed.
                .onAppear { stageModel.mainWindowCount += 1 }
                .onDisappear { stageModel.mainWindowCount = max(0, stageModel.mainWindowCount - 1) }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 900, height: 600)

        // 3D immersive space for the stage
        ImmersiveSpace(id: StageViewModel.immersiveSpaceID) {
            StageImmersiveView()
                .environmentObject(stageModel)
                // Keep the toolbar button in sync even when the space is
                // closed by the system (e.g. Digital Crown) rather than the button.
                .onAppear { stageModel.isImmersiveSpaceOpen = true }
                .onDisappear { stageModel.isImmersiveSpaceOpen = false }
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
    }
}
