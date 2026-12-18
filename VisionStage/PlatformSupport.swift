//
//  PlatformSupport.swift
//  VisionStage
//
//  Small shims so the shared views build on visionOS, iPadOS and macOS (card F-09). Each one
//  keeps the visionOS behaviour exactly as it was and picks the nearest equivalent elsewhere.
//

import SwiftUI

extension ToolbarItemPlacement {
    /// The leading end of the document window's toolbar (`.topBarLeading` where it exists).
    static var stageLeading: ToolbarItemPlacement {
        #if os(macOS)
        .navigation
        #else
        .topBarLeading
        #endif
    }

    /// The trailing end of the document window's toolbar (`.topBarTrailing` where it exists).
    static var stageTrailing: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }
}

extension View {
    /// visionOS's glass backing; a material capsule on Mac and iPad, which have no glass background.
    @ViewBuilder
    func stageGlassBackground() -> some View {
        #if os(visionOS)
        glassBackgroundEffect()
        #else
        background(.regularMaterial, in: Capsule())
        #endif
    }
}

#if os(macOS)
/// File > "Nouveau depuis le rig de démo": the Mac has no document launch screen, so the demo rig
/// is offered from the File menu, next to File > New.
struct DemoDocumentCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .newItem) {
            NewDocumentButton("Nouveau depuis le rig de démo", for: StageFileDocument.self) {
                try StageFileDocument.demo()
            }
        }
    }
}
#endif
