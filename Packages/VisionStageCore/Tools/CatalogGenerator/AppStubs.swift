// Stand-ins for the Phase 0 app types that `CatalogSource/LibraryModels.swift` refers to, so the
// catalog generator can compile `ProductLibrary.swift` and `LibraryModels.swift` without
// pulling in SwiftUI/RealityKit. Only the names matter here; the generator never reads them.

struct StageElement {
    enum ElementType: String {
        case mainStage, screen, lighting, speaker, camera, truss, rigging, sfx, control, power, backline, table, chair
    }
}
