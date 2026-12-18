// VisionStageCore
//
// Platform-neutral core of VisionStage. Allowed imports: Foundation, simd,
// Spatial. Never RealityKit, SwiftUI or UIKit.

import Foundation

/// Package-wide constants. (Not named `VisionStageCore`: an enum with the module's name would
/// shadow the module and make `VisionStageCore.StageDocument` unusable for disambiguation.)
public enum CorePackage {
    /// Version of the core package API. Bumped by hand when the public model changes shape.
    public static let version = "0.2.0"
}
