// Stand-ins for the app types that `VisionStage/LibraryModels.swift` refers to, so the catalog
// generator can compile the app's real `ProductLibrary.swift` and `LibraryModels.swift` without
// pulling in SwiftUI/RealityKit. Only the names matter here; the generator never reads them.

struct StageElement {
    enum ElementType: String {
        case mainStage, screen, lighting, speaker, camera, truss, rigging, sfx, control, power, backline, table, chair
    }
}
