import Foundation
import simd

/// Everything the render helper needs besides the geometry: written as `scene.json` next to
/// `scene.glb`. Renderer-neutral on purpose (model space, physical units where we have them), so
/// the Blender driver script used now and a future embedded Cycles helper (R-08 §8) read the same
/// description.
///
/// **Spaces.** Everything here is in model space: metres, right-handed, Z up. The GLB is in glTF
/// space (Y up) as the glTF specification requires; a glTF importer that converts to Z up
/// (Blender's does: glTF (x, y, z) → (x, −z, y)) puts the geometry back in model space.
public struct RenderSceneDescription: Sendable, Codable, Equatable {
    /// Bumped when a field changes meaning; the driver script refuses versions it doesn't know.
    public static let currentFormatVersion = 1

    public var formatVersion: Int = Self.currentFormatVersion
    /// The GLB's file name, next to the JSON.
    public var geometryFile: String
    /// The PNG to write (absolute path, filled in by the job runner).
    public var outputFile: String
    public var settings: RenderSettings
    public var camera: Camera
    public var materials: [Material]
    public var lights: [Light]
    public var haze: Haze?
    /// World background colour (linear RGB) and strength. Dark: there is no sky or HDRI.
    public var background: [Double]
    public var backgroundStrength: Double
    /// Model-space bounds of the geometry (min, max), for the helper's own sanity checks.
    public var boundsMin: [Double]
    public var boundsMax: [Double]
    /// Human-readable notes on what was estimated or left out (shown in the app).
    public var notes: [String]

    public struct Camera: Sendable, Codable, Equatable {
        /// Column-major 4×4 world matrix: the camera looks along its local −Z with +Y up.
        public var matrix: [Double]
        public var position: [Double]
        public var forward: [Double]
        public var up: [Double]
        /// Vertical field of view, degrees.
        public var verticalFieldOfView: Double
    }

    /// A principled (Disney/OpenPBR-style) surface: what Cycles' Principled BSDF takes. Matched to
    /// the GLB's materials by `name`, which is unique.
    public struct Material: Sendable, Codable, Equatable {
        public var name: String
        /// Linear RGB.
        public var baseColor: [Double]
        public var metallic: Double
        public var roughness: Double
        /// 1 = opaque.
        public var alpha: Double
        /// Linear RGB, or nil.
        public var emissionColor: [Double]?
        public var emissionStrength: Double
        public var doubleSided: Bool
    }

    public struct Light: Sendable, Codable, Equatable {
        public enum Kind: String, Sendable, Codable { case spot, point, area, sun }
        public enum Role: String, Sendable, Codable {
            /// A document fixture's beam.
            case fixture
            /// A document light source node.
            case lightSource
            /// A default studio (work) light added for the render.
            case studio
        }
        public var name: String
        public var kind: Kind
        public var role: Role
        /// Model space.
        public var position: [Double]
        /// Unit direction the light points (spot, area, sun).
        public var direction: [Double]
        /// Linear RGB, max component 1.
        public var color: [Double]
        /// Cycles light power in watts (spot and point lights: as if radiating in all directions,
        /// Cycles' convention; area: total emitted; sun: irradiance in W/m²).
        public var power: Double
        /// Full cone angle in degrees (spot).
        public var spotAngle: Double?
        /// Cycles spot blend, 0…1: the soft edge (field angle wider than beam angle).
        public var spotBlend: Double?
        /// Emitter radius (spot, point) or edge length (area), metres.
        public var size: Double
        public var castsShadows: Bool
        /// The light's photometric data was estimated (no GDTF beam): shown as a note.
        public var estimated: Bool
        /// The document node, when there is one.
        public var sourceNodeID: String?
    }

    public struct Haze: Sendable, Codable, Equatable {
        /// Box corners, model space.
        public var min: [Double]
        public var max: [Double]
        /// Scattering density per metre.
        public var density: Double
        /// Henyey–Greenstein anisotropy (forward scattering makes beams pop toward the camera).
        public var anisotropy: Double
    }
}

extension RenderSceneDescription {
    /// Stable JSON (sorted keys), what the helper reads.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> RenderSceneDescription {
        try JSONDecoder().decode(RenderSceneDescription.self, from: data)
    }
}

extension SIMD3 where Scalar == Double {
    var array: [Double] { [x, y, z] }
}
