import Foundation
import simd

/// What the user picks for one still render (card X1-01).
public struct RenderSettings: Sendable, Hashable, Codable {
    /// Output size in pixels.
    public var width: Int
    public var height: Int
    /// Path-tracing samples per pixel.
    public var samples: Int
    /// OpenImageDenoise on the result (on the GPU where Cycles supports it).
    public var denoise: Bool
    /// Homogeneous haze around the stage so beams show, as a volume scattering density per metre
    /// (0 = no haze). Haze roughly doubles render time.
    public var hazeDensity: Double
    /// Multiplier on every fixture's light output (1 = the estimated real output).
    public var fixtureIntensity: Double
    /// The studio (work) lights' illuminance at the stage centre, in lux (0 = off). They light the
    /// set so it reads even where no fixture points.
    public var studioLux: Double
    /// Emission strength for emissive materials (LED walls), in Cycles units (1 = displays as white).
    public var emissionStrength: Double
    /// Photographic exposure in stops (Cycles film exposure).
    public var exposure: Double

    public init(width: Int = 1920, height: Int = 1080, samples: Int = 128, denoise: Bool = true,
                hazeDensity: Double = 0.02, fixtureIntensity: Double = 1, studioLux: Double = 300,
                emissionStrength: Double = 1.5, exposure: Double = 0) {
        self.width = width; self.height = height; self.samples = samples; self.denoise = denoise
        self.hazeDensity = hazeDensity; self.fixtureIntensity = fixtureIntensity; self.studioLux = studioLux
        self.emissionStrength = emissionStrength; self.exposure = exposure
    }

    /// The settings with every value in a range the helper accepts.
    public var clamped: RenderSettings {
        var s = self
        s.width = min(max(width, 16), 8192)
        s.height = min(max(height, 16), 8192)
        s.samples = min(max(samples, 1), 16384)
        s.hazeDensity = min(max(hazeDensity.isFinite ? hazeDensity : 0, 0), 1)
        s.fixtureIntensity = min(max(fixtureIntensity.isFinite ? fixtureIntensity : 1, 0), 100)
        s.studioLux = min(max(studioLux.isFinite ? studioLux : 0, 0), 100_000)
        s.emissionStrength = min(max(emissionStrength.isFinite ? emissionStrength : 1, 0), 1000)
        s.exposure = min(max(exposure.isFinite ? exposure : 0, -10), 10)
        return s
    }

    public var aspect: Double { Double(width) / Double(max(height, 1)) }
}

/// A perspective camera in model space (metres, Z up), looking along `forward` with `up` roughly up.
public struct RenderCamera: Sendable, Hashable, Codable {
    public var position: SIMD3<Double>
    /// Unit view direction.
    public var forward: SIMD3<Double>
    /// Unit up direction, perpendicular to `forward`.
    public var up: SIMD3<Double>
    /// Vertical field of view in degrees (the image height spans this angle whatever the aspect).
    public var verticalFieldOfView: Double

    /// A camera at `position` looking at `target`, with `worldUp` (default +Z) kept up. When the view is
    /// straight up or down, +Y is used as the up hint instead.
    public init(position: SIMD3<Double>, lookingAt target: SIMD3<Double>, worldUp: SIMD3<Double> = [0, 0, 1],
                verticalFieldOfView: Double = 50) {
        self.position = position
        var f = target - position
        if simd_length(f) < 1e-9 { f = [0, 1, 0] }
        f = simd_normalize(f)
        var hint = worldUp
        if abs(simd_dot(simd_normalize(hint), f)) > 0.999 { hint = [0, 1, 0] }
        let right = simd_normalize(simd_cross(f, hint))
        self.forward = f
        self.up = simd_normalize(simd_cross(right, f))
        self.verticalFieldOfView = verticalFieldOfView
    }

    /// From a pose in the app's stage space (RealityKit axes: Y up; stage (x, y, z) is model (x, −z, y)),
    /// as the Mac and iPad 3D view's `OrbitCamera` holds it: `position`, the camera's forward and up.
    public init(stagePosition p: SIMD3<Float>, stageForward f: SIMD3<Float>, stageUp u: SIMD3<Float>,
                verticalFieldOfView: Double) {
        func model(_ v: SIMD3<Float>) -> SIMD3<Double> { SIMD3(Double(v.x), -Double(v.z), Double(v.y)) }
        self.position = model(p)
        self.forward = simd_normalize(model(f))
        self.up = simd_normalize(model(u))
        self.verticalFieldOfView = verticalFieldOfView
    }

    public var right: SIMD3<Double> { simd_normalize(simd_cross(forward, up)) }

    /// The camera's world matrix with the usual camera convention (looks along local −Z, +Y up),
    /// which is what Cycles and glTF cameras use.
    public var worldMatrix: simd_double4x4 {
        let back = -forward
        return simd_double4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(position, 1)))
    }
}
