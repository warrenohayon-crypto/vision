import Foundation
import simd
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport
import VisionStageRender

/// The renderer's input for one still: the geometry as GLB bytes and the scene description.
public struct RenderJobInput: Sendable {
    public var glb: Data
    public var description: RenderSceneDescription
}

/// Turns a document, a camera and settings into a ``RenderJobInput`` (card X1-01).
///
/// - **Geometry** is the I-07 export: ``ExportSceneBuilder`` with the renderer's product models
///   (``RenderedProductGeometry``), so the render shows the same truss, decks and fixtures as the
///   3D view. Hidden nodes, layers and classes are left out. Materials get unique names
///   (`VS<n> <name>`) so the helper can find each in the GLB and set its principled surface.
/// - **Lights:** every visible fixture whose product throws light becomes one spot light per beam
///   the 3D view draws for it (same apex and direction). Photometrics come from the fixture's GDTF
///   beam when there is one (beam and field angle, lumens, colour temperature); otherwise the 3D
///   view's cone angle and an output estimated from the catalog's electrical power, flagged as
///   estimated. A fixture's own colour (CIE xy) tints it. Document light sources map directly.
///   Three studio area lights (key, fill, back) light the set; there is no sky or HDRI.
/// - **Haze** (optional) is a homogeneous volume box around the set.
public struct RenderSceneBuilder: Sendable {
    public var catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    /// Product shapes that throw a beam (lasers, hazers and SFX plumes are not lights).
    static let lightShapes: Set<CatalogShape> = [
        .movingHead, .movingHeadWash, .movingBar, .parCan, .ledPar, .ledBatten, .strobe, .blinder,
        .profileSpot, .fresnel, .followspot, .tube, .panel,
    ]

    /// Metres between the emitter and the fixture's own geometry (see ``emitterPosition``).
    static let emitterClearance = 0.05

    public enum BuildError: Error, LocalizedError, Equatable {
        case emptyScene
        public var errorDescription: String? {
            switch self {
            case .emptyScene: "There is nothing to render: the document has no visible 3D geometry."
            }
        }
    }

    public func build(document: StageDocument, camera: RenderCamera, settings: RenderSettings) throws -> RenderJobInput {
        let settings = settings.clamped
        var notes: [String] = []

        // Geometry (model space), via the I-07 export path.
        var report = ExportReport(formatID: "glb", sourceName: "render")
        let builder = ExportSceneBuilder(document: document, scope: .document, includeHidden: false,
                                         products: RenderedProductGeometry(catalog: catalog))
        var scene = try builder.build(report: &report)
        guard let bounds = scene.bounds, scene.placedTriangleCount > 0 else { throw BuildError.emptyScene }
        notes += report.notes.filter { $0.severity == .warning }.map(\.text)

        // Unique material names, and their principled surfaces.
        var materials: [RenderSceneDescription.Material] = []
        for i in scene.materials.indices {
            let m = scene.materials[i]
            let name = String(format: "VS%03d %@", i, m.name)
            scene.materials[i].name = name
            materials.append(Self.principled(m, name: name, settings: settings))
        }
        let glb = GLTFSceneWriter.glb(scene.converted(to: .gltf))

        // Lights.
        var lights: [RenderSceneDescription.Light] = []
        let fixtureLights = fixtureLights(in: document, settings: settings, ownBounds: Self.ownBounds(scene))
        lights += fixtureLights.lights
        notes += fixtureLights.notes
        lights += lightSources(in: document, settings: settings)
        lights += Self.studioLights(bounds: bounds, lux: settings.studioLux)

        var haze: RenderSceneDescription.Haze?
        if settings.hazeDensity > 0 {
            haze = .init(min: (bounds.min - SIMD3(3, 3, 0)).array,
                         max: (bounds.max + SIMD3(3, 3, 3)).array,
                         density: settings.hazeDensity, anisotropy: 0.4)
        }

        let description = RenderSceneDescription(
            geometryFile: "scene.glb", outputFile: "render.png", settings: settings,
            camera: .init(matrix: Self.columnMajor(camera.worldMatrix), position: camera.position.array,
                          forward: camera.forward.array, up: camera.up.array,
                          verticalFieldOfView: camera.verticalFieldOfView),
            materials: materials, lights: lights, haze: haze,
            background: [0.004, 0.004, 0.006], backgroundStrength: 1,
            boundsMin: bounds.min.array, boundsMax: bounds.max.array, notes: notes)
        return RenderJobInput(glb: glb, description: description)
    }

    /// The model-space bounds of what would be rendered (for framing a default camera).
    public func bounds(of document: StageDocument) throws -> (min: SIMD3<Double>, max: SIMD3<Double>)? {
        var report = ExportReport(formatID: "glb", sourceName: "render")
        return try ExportSceneBuilder(document: document, products: RenderedProductGeometry(catalog: catalog))
            .build(report: &report).bounds
    }

    // MARK: Materials

    static func principled(_ m: ExportScene.Material, name: String, settings: RenderSettings) -> RenderSceneDescription.Material {
        let emission = m.emissive.flatMap { e -> [Double]? in
            let c = [e.red, e.green, e.blue]
            return c.max() ?? 0 > 0 ? c : nil
        }
        return .init(name: name,
                     baseColor: [m.baseColor.red, m.baseColor.green, m.baseColor.blue],
                     metallic: min(max(m.metallic, 0), 1), roughness: min(max(m.roughness, 0), 1),
                     alpha: min(max(m.baseColor.alpha, 0), 1),
                     emissionColor: emission, emissionStrength: emission == nil ? 0 : settings.emissionStrength,
                     doubleSided: m.doubleSided)
    }

    // MARK: Fixtures

    func fixtureLights(in document: StageDocument, settings: RenderSettings, ownBounds: [NodeID: Box] = [:])
        -> (lights: [RenderSceneDescription.Light], notes: [String]) {
        let products = ProductGeometry(catalog: catalog)
        let world = document.worldTransforms()
        var lights: [RenderSceneDescription.Light] = []
        var estimated = 0, unlit = 0
        for id in document.visibleSceneNodeIDs() {
            guard let node = document.node(id), case .fixture(let f) = node.kind, let w = world[id] else { continue }
            let product = f.catalogProductID.flatMap { catalog.product(id: $0) }
            if let product, !Self.lightShapes.contains(product.shape) { continue }
            var gdtfBeam: GDTFBeam?
            if let ref = f.gdtf, let type: GDTFFixtureType = document.fixtureTypes[ref.fixtureTypeID] {
                gdtfBeam = type.details?.beams.first
            }

            // Where the beams leave and where they point, in the node's frame.
            var hints: [(apex: SIMD3<Double>, direction: SIMD3<Double>, cone: Double?, color: [Double]?)] =
                products.beams(for: node, in: document).map { h in
                    (SIMD3<Double>(h.apex), SIMD3<Double>(h.direction),
                     h.length > 0 ? 2 * atan(Double(h.radius) / Double(h.length)) * 180 / .pi : nil,
                     Photometry.linearFromSRGB([h.color.red, h.color.green, h.color.blue]))
                }
            if hints.isEmpty, product == nil || !f.geometry.isEmpty {
                // GDTF or imported geometry: the beam leaves the origin along local −Z (GDTF).
                hints = [(.zero, [0, 0, -1], nil, nil)]
            }
            if hints.isEmpty { unlit += 1; continue }

            let isEstimate = gdtfBeam == nil
            if isEstimate { estimated += 1 }
            let fixtureLumens: Double = gdtfBeam?.luminousFlux ?? Photometry.estimatedLumens(electricalWatts: product?.power)
            let lumens = fixtureLumens * settings.fixtureIntensity / Double(hints.count)
            for (i, hint) in hints.enumerated() {
                let beamAngle = gdtfBeam?.beamAngle ?? hint.cone ?? 25
                let fieldAngle = max(gdtfBeam?.fieldAngle ?? beamAngle * 1.3, beamAngle)
                // The fixture's own colour, else its GDTF lamp's colour temperature, else the 3D
                // view's beam tint (class colour or the default warm white).
                let color: [Double] = f.color.map(Photometry.linearRGB)
                    ?? gdtfBeam.map { Photometry.linearRGB(kelvin: $0.colorTemperature) }
                    ?? hint.color ?? Photometry.linearRGB(kelvin: 6500)
                let direction = simd_normalize((w.matrix * SIMD4(hint.direction, 0)).xyz)
                let apex = (w.matrix * SIMD4(hint.apex, 1)).xyz
                let position = Self.emitterPosition(apex: apex, direction: direction, ownBounds: ownBounds[id])
                guard position.x.isFinite, direction.x.isFinite else { continue }
                let label = node.name.isEmpty ? (f.fixtureID ?? "Fixture") : node.name
                lights.append(.init(
                    name: hints.count > 1 ? "\(label) beam \(i + 1)" : label, kind: .spot, role: .fixture,
                    position: position.array, direction: direction.array, color: Self.normalised(color),
                    power: Photometry.spotPower(lumens: lumens, fullAngleDegrees: beamAngle),
                    spotAngle: fieldAngle, spotBlend: min(max(1 - beamAngle / fieldAngle, 0.1), 1),
                    size: min(max(gdtfBeam?.beamRadius ?? 0.05, 0.005), 0.5), castsShadows: true,
                    estimated: isEstimate, sourceNodeID: id.uuidString))
            }
        }
        var notes: [String] = []
        if estimated > 0 {
            notes.append("\(estimated) fixture(s) have no GDTF photometrics: their beam angle comes from the 3D view and their output is estimated from the catalog power.")
        }
        if unlit > 0 { notes.append("\(unlit) fixture(s) have no beam in the 3D view and give no light.") }
        notes.append("Fixtures render at full output, open white or their own colour: dimmer, pan/tilt, zoom and gobos are not modelled yet.")
        return (lights, notes)
    }

    /// A world-space axis-aligned box.
    struct Box: Equatable {
        var min: SIMD3<Double>, max: SIMD3<Double>
        func contains(_ p: SIMD3<Double>) -> Bool { all(p .>= min) && all(p .<= max) }
    }

    /// The world bounds of each document node's own geometry in the export scene (its meshes and
    /// its helper nodes' meshes, not those of document children).
    static func ownBounds(_ scene: ExportScene) -> [NodeID: Box] {
        var out: [NodeID: Box] = [:]
        func visit(_ i: Int, _ parent: simd_double4x4, owner: NodeID?, depth: Int) {
            guard depth < 1024 else { return }
            let node = scene.nodes[i]
            let world = parent * node.transform
            let owner = node.sourceID ?? owner
            if let m = node.mesh, let owner {
                for p in scene.meshes[m].positions {
                    let q = (world * SIMD4(SIMD3<Double>(p), 1)).xyz
                    if var b = out[owner] { b.min = simd_min(b.min, q); b.max = simd_max(b.max, q); out[owner] = b }
                    else { out[owner] = Box(min: q, max: q) }
                }
            }
            for c in node.children { visit(c, world, owner: owner, depth: depth + 1) }
        }
        for r in scene.roots { visit(r, matrix_identity_double4x4, owner: nil, depth: 0) }
        return out
    }

    /// Where a fixture's light goes: where its beam leaves the fixture's own geometry (plus a
    /// little clearance). The 3D view's beam apex, or a GDTF fixture's origin, is often inside the
    /// body, which would then shadow the light completely. The box is axis-aligned in world space, so
    /// for a tilted fixture the emitter can sit a few centimetres further out than the lens.
    static func emitterPosition(apex: SIMD3<Double>, direction d: SIMD3<Double>, ownBounds box: Box?) -> SIMD3<Double> {
        guard let box, box.contains(apex) else { return apex + d * emitterClearance }
        // Exit distance of the ray apex + t·d from the box.
        var exit = Double.infinity
        for axis in 0..<3 where abs(d[axis]) > 1e-9 {
            let bound = d[axis] > 0 ? box.max[axis] : box.min[axis]
            exit = Swift.min(exit, (bound - apex[axis]) / d[axis])
        }
        guard exit.isFinite, exit >= 0 else { return apex + d * emitterClearance }
        return apex + d * (exit + emitterClearance)
    }

    // MARK: Light sources

    func lightSources(in document: StageDocument, settings: RenderSettings) -> [RenderSceneDescription.Light] {
        let world = document.worldTransforms()
        var lights: [RenderSceneDescription.Light] = []
        for id in document.visibleSceneNodeIDs() {
            guard let node = document.node(id), case .lightSource(let l) = node.kind, let w = world[id] else { continue }
            let position = (w.matrix * SIMD4(0, 0, 0, 1)).xyz
            let direction = simd_normalize((w.matrix * SIMD4(0, 0, -1, 0)).xyz)
            let color = Self.normalised([l.color.red, l.color.green, l.color.blue])
            let lumens = l.intensity * settings.fixtureIntensity
            var light = RenderSceneDescription.Light(
                name: node.name.isEmpty ? "Light" : node.name, kind: .point, role: .lightSource,
                position: position.array, direction: direction.array, color: color,
                power: Photometry.pointPower(lumens: lumens), spotAngle: nil, spotBlend: nil, size: 0.05,
                castsShadows: l.castsShadows, estimated: false, sourceNodeID: id.uuidString)
            switch l.type {
            case .point: break
            case .spot:
                let beam = l.beamAngle ?? 30
                let field = max(l.fieldAngle ?? beam * 1.3, beam)
                light.kind = .spot
                light.spotAngle = field
                light.spotBlend = min(max(1 - beam / field, 0.1), 1)
                light.power = Photometry.spotPower(lumens: lumens, fullAngleDegrees: beam)
            case .directional:
                light.kind = .sun
                light.power = lumens / Photometry.lumensPerWatt  // intensity read as lux on a 1 m² target
            case .area:
                light.kind = .area
                light.size = 1
                light.power = Photometry.pointPower(lumens: lumens) * .pi
            }
            lights.append(light)
        }
        return lights
    }

    // MARK: Studio lights

    /// Key, fill and back area lights around the set's bounds (front is model −Y, the audience side).
    static func studioLights(bounds: (min: SIMD3<Double>, max: SIMD3<Double>), lux: Double) -> [RenderSceneDescription.Light] {
        guard lux > 0 else { return [] }
        let centre = (bounds.min + bounds.max) / 2
        let extent = bounds.max - bounds.min
        let radius = max(simd_length(extent) / 2, 1)
        let distance = radius * 1.6 + 4
        let size = max(radius * 0.6, 2)
        let setups: [(String, SIMD3<Double>, Double)] = [
            ("Studio key", [-0.55, -1, 0.6], 1),
            ("Studio fill", [0.8, -0.9, 0.45], 0.35),
            ("Studio back", [0.1, 1, 1.1], 0.5),
        ]
        return setups.map { name, offset, share in
            let position = centre + simd_normalize(offset) * distance
            return .init(name: name, kind: .area, role: .studio, position: position.array,
                         direction: simd_normalize(centre - position).array, color: [1, 0.97, 0.92],
                         power: Photometry.areaPower(lux: lux * share, distance: distance), spotAngle: nil,
                         spotBlend: nil, size: size, castsShadows: true, estimated: false, sourceNodeID: nil)
        }
    }

    // MARK: Helpers

    static func normalised(_ c: [Double]) -> [Double] {
        let m = c.max() ?? 0
        return m > 1e-6 ? c.map { max($0, 0) / m } : [1, 1, 1]
    }

    static func columnMajor(_ m: simd_double4x4) -> [Double] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }
}

extension RenderCamera {
    /// A camera that shows the whole box from the audience side (model −Y), a little above, the way
    /// the 3D view first frames a document.
    public static func framing(min lo: SIMD3<Double>, max hi: SIMD3<Double>, aspect: Double,
                               yawDegrees: Double = 0, pitchDegrees: Double = 25,
                               verticalFieldOfView: Double = 50) -> RenderCamera {
        let centre = (lo + hi) / 2
        let yaw = yawDegrees * .pi / 180, pitch = pitchDegrees * .pi / 180
        let direction = SIMD3(sin(yaw) * cos(pitch), -cos(yaw) * cos(pitch), sin(pitch))
        let probe = RenderCamera(position: centre + direction, lookingAt: centre, verticalFieldOfView: verticalFieldOfView)
        // As the 3D view's `OrbitCamera.framing`: back off until every corner is inside the view.
        let tanV = tan(verticalFieldOfView * .pi / 360) / 1.05
        let tanH = tanV * max(aspect, 0.1)
        var distance = 1.0
        for x in [lo.x, hi.x] { for y in [lo.y, hi.y] { for z in [lo.z, hi.z] {
            let c = SIMD3(x, y, z) - centre
            let depth = simd_dot(c, probe.forward)
            distance = max(distance, abs(simd_dot(c, probe.right)) / tanH - depth, abs(simd_dot(c, probe.up)) / tanV - depth)
        } } }
        return RenderCamera(position: centre + direction * distance, lookingAt: centre,
                            verticalFieldOfView: verticalFieldOfView)
    }
}

extension SIMD4 where Scalar == Double {
    var xyz: SIMD3<Double> { SIMD3(x, y, z) }
}
