import Foundation
import simd
import VisionStageInterchange

/// The mesh loaders this build has, for the app to register at launch. I-06.
///
/// ```swift
/// var registry = FormatRegistry()
/// MeshImportLoaders.register(in: &registry)            // USD, OBJ, STL, PLY, glTF, FBX, 3DS, DAE (+ I-07 exporters)
/// let loaders = MeshImportLoaders.loaderSet            // for the MVR importer's embedded meshes
/// ```
public enum MeshImportLoaders {
    /// Every loader compiled in: Model I/O always; GLTFKit2 and Assimp when their XCFrameworks
    /// were in `Vendor/` at build time.
    public static var all: [any MeshSceneLoader] {
        var loaders: [any MeshSceneLoader] = [ModelIOSceneLoader()]
        #if VS_HAS_GLTFKIT2
        loaders.append(GLTFSceneLoader())
        #endif
        #if VS_HAS_ASSIMP
        loaders.append(AssimpSceneLoader())
        #endif
        return loaders
    }

    public static var loaderSet: MeshLoaderSet { MeshLoaderSet(all) }

    public static var hasGLTF: Bool {
        #if VS_HAS_GLTFKIT2
        true
        #else
        false
        #endif
    }

    public static var hasAssimp: Bool {
        #if VS_HAS_ASSIMP
        true
        #else
        false
        #endif
    }

    /// Registers one ``MeshSceneImporter`` per loader, and the generic 3D exporters
    /// (``MeshExporters``: GLB, glTF, USDZ, OBJ, STL), so the app's export picker lists them.
    public static func register(in registry: inout FormatRegistry) {
        for loader in all { registry.register(MeshSceneImporter(loader: loader)) }
        MeshExporters.register(in: &registry)
    }
}

enum MatrixConversion {
    static func double(_ m: simd_float4x4) -> simd_double4x4 {
        simd_double4x4(columns: (SIMD4<Double>(m.columns.0), SIMD4<Double>(m.columns.1), SIMD4<Double>(m.columns.2), SIMD4<Double>(m.columns.3)))
    }
}
