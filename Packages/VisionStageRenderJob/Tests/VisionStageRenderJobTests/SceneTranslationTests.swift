import Foundation
import simd
import Testing
import VisionStageCore
import VisionStageInterchange
import VisionStageMeshImport
@testable import VisionStageRenderJob

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }
private func close(_ a: [Double], _ b: [Double], _ tolerance: Double = 1e-6) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
}
private func vec(_ a: [Double]) -> SIMD3<Double> { SIMD3(a[0], a[1], a[2]) }

/// The JSON chunk of a GLB.
private func glbJSON(_ glb: Data) throws -> [String: Any] {
    #expect(glb.prefix(4) == Data("glTF".utf8))
    let length = Int(glb[12]) | Int(glb[13]) << 8 | Int(glb[14]) << 16 | Int(glb[15]) << 24
    let json = glb.subdata(in: 20..<(20 + length))
    return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
}

@Suite struct CameraTests {
    @Test func stageSpacePoseBecomesModelSpace() {
        // The 3D view's default: on stage +Z (the audience, model −Y), 5 m up, looking toward −Z.
        let c = RenderCamera(stagePosition: [1, 5, 10], stageForward: [0, 0, -1], stageUp: [0, 1, 0],
                             verticalFieldOfView: 50)
        #expect(close(c.position.array, [1, -10, 5]))
        #expect(close(c.forward.array, [0, 1, 0]))   // toward the back of the stage (model +Y)
        #expect(close(c.up.array, [0, 0, 1]))
        #expect(close(c.right.array, [1, 0, 0]))
    }

    @Test func worldMatrixLooksAlongMinusZWithYUp() {
        let c = RenderCamera(position: [0, -20, 6], lookingAt: [0, 0, 2])
        let m = c.worldMatrix
        let minusZ = -SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        #expect(close(minusZ.array, c.forward.array))
        #expect(close(SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z).array, c.up.array))
        #expect(close(SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z).array, [0, -20, 6]))
        #expect(close(simd_dot(c.up, c.forward), 0))
        #expect(c.up.z > 0)
    }

    @Test func straightDownViewStillHasAnUpVector() {
        let c = RenderCamera(position: [0, 0, 30], lookingAt: .zero)
        #expect(close(c.forward.array, [0, 0, -1]))
        #expect(close(simd_length(c.up), 1))
        #expect(close(simd_dot(c.up, c.forward), 0))
    }

    @Test func framingSeesTheBoxFromTheAudience() {
        let c = RenderCamera.framing(min: [-10, -5, 0], max: [10, 5, 12], aspect: 16.0 / 9)
        #expect(c.position.y < -5)          // in front (audience side)
        #expect(c.position.z > 6)           // above the centre
        #expect(c.forward.y > 0)
    }
}

@Suite struct PhotometryTests {
    @Test func solidAngles() {
        #expect(close(Photometry.solidAngle(fullAngleDegrees: 180), 2 * .pi, 1e-3))
        #expect(close(Photometry.solidAngle(fullAngleDegrees: 20), 2 * .pi * (1 - cos(10 * .pi / 180)), 1e-9))
    }

    @Test func spotPowerIsCycles4PiIntensityOver683() {
        // 10,000 lm in a 20° cone is about 104,700 cd; Cycles power = 4π·I/683 ≈ 1,926 W.
        let p = Photometry.spotPower(lumens: 10_000, fullAngleDegrees: 20)
        #expect(close(p, 4 * .pi * (10_000 / Photometry.solidAngle(fullAngleDegrees: 20)) / 683, 1e-6))
        #expect(p > 1_900 && p < 1_950)
        // Twice the lumens, twice the power; a wider cone spreads the same lumens: less power.
        #expect(close(Photometry.spotPower(lumens: 20_000, fullAngleDegrees: 20), 2 * p, 1e-6))
        #expect(Photometry.spotPower(lumens: 10_000, fullAngleDegrees: 40) < p)
    }

    @Test func colours() {
        // D65 white point is white.
        #expect(close(Photometry.linearRGB(CIEColor(x: 0.3127, y: 0.3290)), [1, 1, 1], 0.02))
        // A saturated red gel stays red.
        let red = Photometry.linearRGB(CIEColor(x: 0.64, y: 0.33))
        #expect(close(red[0], 1, 1e-6) && red[1] < 0.05 && red[2] < 0.05)
        // Tungsten is warm, 6500 K is near white.
        let tungsten = Photometry.linearRGB(kelvin: 3200)
        #expect(tungsten[0] == 1 && tungsten[2] < 0.5)
        let daylight = Photometry.linearRGB(kelvin: 6500)
        #expect(daylight.allSatisfy { $0 > 0.9 })
    }

    @Test func lumenEstimate() {
        #expect(Photometry.estimatedLumens(electricalWatts: nil) == 10_000)
        #expect(Photometry.estimatedLumens(electricalWatts: 470) == 14_100)
        #expect(Photometry.estimatedLumens(electricalWatts: 5) == 1_000)
    }
}

@Suite struct SceneTranslationTests {
    let camera = RenderCamera(position: [0, -30, 8], lookingAt: [0, 0, 4])

    @Test func festivalDemoTranslates() throws {
        let doc = try SampleDocuments.festivalDemo()
        let input = try RenderSceneBuilder().build(document: doc, camera: camera, settings: RenderSettings())
        let d = input.description

        // Geometry: a GLB whose materials are exactly the description's, by unique name.
        let gltf = try glbJSON(input.glb)
        let glbMaterialNames = Set(((gltf["materials"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
        let names = d.materials.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(!glbMaterialNames.isEmpty)
        #expect(glbMaterialNames.isSubset(of: Set(names)))
        #expect(names.allSatisfy { $0.hasPrefix("VS") })
        // glTF is Y up: the GLB's accessor bounds are not the model's Z-up bounds, but the
        // description's bounds are model space (the stage is wider than deep, and stands on z ≈ 0).
        #expect(d.boundsMin[2] > -2 && d.boundsMax[2] > 5)

        // Materials: principled values in range; the LED walls are emissive.
        for m in d.materials {
            #expect((0...1).contains(m.metallic) && (0...1).contains(m.roughness) && (0...1).contains(m.alpha))
            #expect(m.baseColor.count == 3)
        }
        #expect(d.materials.contains { $0.emissionColor != nil && $0.emissionStrength == RenderSettings().emissionStrength })

        // Fixtures: lights in the rig, pointing down, warm-white or coloured, estimated (no GDTF).
        let fixtures = d.lights.filter { $0.role == .fixture }
        // 6 MegaPointe + 6 Aura + 6 Sharpy overhead, 4 X4 bars, 2 followspots. The blinders and the
        // Atomic strobe have no beam cone in the 3D view (their glow is emissive), the hazer is no light.
        #expect(fixtures.count == 24)
        for l in fixtures {
            #expect(l.kind == .spot)
            #expect(l.estimated)
            #expect(l.power > 0 && l.power.isFinite)
            #expect((1...179).contains(l.spotAngle ?? 0))
            #expect(close(simd_length(vec(l.direction)), 1, 1e-6))
            #expect(l.color.max() == 1)
        }
        // The overhead fixtures (8.5 m trims in the demo) hang and point down.
        let overhead = fixtures.filter { $0.position[2] > 6 }
        #expect(overhead.count == 18)
        #expect(overhead.allSatisfy { $0.direction[2] < -0.5 })
        // Every emitter is outside its own fixture's geometry, or the body shadows it entirely.
        var report = ExportReport(formatID: "glb", sourceName: "t")
        let scene = try ExportSceneBuilder(document: doc, products: RenderedProductGeometry()).build(report: &report)
        let own = RenderSceneBuilder.ownBounds(scene)
        for l in fixtures {
            let id = try #require(l.sourceNodeID.flatMap(UUID.init(uuidString:)).map(NodeID.init))
            let box = try #require(own[id], "no geometry for \(l.name)")
            #expect(!box.contains(vec(l.position)), "\(l.name) emitter inside its body")
        }
        // Lasers, the hazer and SFX do not become lights.
        #expect(!fixtures.contains { $0.name.localizedCaseInsensitiveContains("hazer") })

        // Studio lights and haze.
        #expect(d.lights.filter { $0.role == .studio }.count == 3)
        let haze = try #require(d.haze)
        #expect(zip(haze.min, d.boundsMin).allSatisfy { $0 <= $1 } && zip(haze.max, d.boundsMax).allSatisfy { $0 >= $1 })
        #expect(d.notes.contains { $0.contains("estimated") })

        // Camera written as given, and the JSON round-trips.
        #expect(close(d.camera.position, [0, -30, 8]))
        #expect(close(d.camera.verticalFieldOfView, 50))
        #expect(try RenderSceneDescription.decode(d.jsonData()) == d)
    }

    @Test func hiddenLayerFixturesGiveNoLight() throws {
        var doc = try SampleDocuments.festivalDemo()
        let all = try RenderSceneBuilder().build(document: doc, camera: camera, settings: RenderSettings())
        for i in doc.layers.indices { doc.layers[i].isVisible = doc.layers[i].name != "Stage" }
        let some = try RenderSceneBuilder().build(document: doc, camera: camera, settings: RenderSettings())
        #expect(some.description.lights.filter { $0.role == .fixture }.count
                < all.description.lights.filter { $0.role == .fixture }.count)
    }

    @Test func gdtfPhotometricsAreUsed() throws {
        var doc = StageDocument()
        let beam = GDTFBeam(beamType: "Spot", beamAngle: 10, fieldAngle: 20, beamRadius: 0.08,
                            luminousFlux: 20_000, colorTemperature: 3200)
        let type = GDTFFixtureType(name: "Spot", manufacturer: "Test", fileName: "Test@Spot.gdtf",
                                   details: GDTFFixtureDetails(geometries: [
                                       GDTFGeometryNode(type: "Geometry", name: "Body", children: [
                                           GDTFGeometryNode(type: "Beam", name: "Beam", beam: beam)])]))
        _ = doc.fixtureTypes.upsert(type)
        let node = StageNode(name: "Spot 1", kind: .fixture(FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id))),
                             transform: StageTransform(translation: [2, 3, 6]))
        try doc.insert(node)
        // Something to render besides the fixture.
        try doc.insert(StageNode(name: "Deck", kind: .parametric(ParametricObject(typeID: .deck))))

        let d = try RenderSceneBuilder().build(document: doc, camera: camera,
                                               settings: RenderSettings(fixtureIntensity: 0.5)).description
        let light = try #require(d.lights.first { $0.role == .fixture })
        #expect(!light.estimated)
        #expect(light.spotAngle == 20)                       // the cone is the field angle…
        #expect(close(light.spotBlend ?? 0, 0.5))            // …softened from the 10° beam angle
        #expect(close(light.power, Photometry.spotPower(lumens: 10_000, fullAngleDegrees: 10), 1e-6))
        #expect(close(light.color, Photometry.linearRGB(kelvin: 3200)))
        #expect(close(light.size, 0.08))
        #expect(light.sourceNodeID == node.id.uuidString)
        #expect(light.direction[2] < -0.5)
        #expect(simd_distance(vec(light.position), [2, 3, 6]) < 1)
        // The GDTF fixture's beam starts at its origin, inside its body: the emitter is below it.
        var report = ExportReport(formatID: "glb", sourceName: "t")
        let scene = try ExportSceneBuilder(document: doc, products: RenderedProductGeometry()).build(report: &report)
        let box = try #require(RenderSceneBuilder.ownBounds(scene)[node.id])
        #expect(!box.contains(vec(light.position)))
        #expect(light.position[2] < box.min[2])
        #expect(!d.notes.contains { $0.contains("no GDTF photometrics") })
    }

    @Test func fixtureColourTintsTheLight() throws {
        var doc = StageDocument()
        let product = try #require(ProductCatalog.bundled.product(id: "robe-megapointe"))
        let red = CIEColor(x: 0.64, y: 0.33)
        try doc.insert(product.makePlacedNode(position: [0, 0, 8], layerID: nil, color: red))
        let d = try RenderSceneBuilder().build(document: doc, camera: camera, settings: RenderSettings()).description
        let light = try #require(d.lights.first { $0.role == .fixture })
        #expect(close(light.color, Photometry.linearRGB(red)))
        #expect(light.estimated)
        // The catalog says 670 W for the MegaPointe → 20,100 lm estimate, spread over its beams.
        let beams = d.lights.filter { $0.role == .fixture }.count
        let beamAngle = try #require(light.spotAngle) / 1.3
        let expected = Photometry.spotPower(lumens: Photometry.estimatedLumens(electricalWatts: product.power) / Double(beams), fullAngleDegrees: beamAngle)
        #expect(abs(light.power / expected - 1) < 1e-6, "\(light.power) vs \(expected), \(beams) beam(s)")
    }

    @Test func lightSourcesMapDirectly() throws {
        var doc = StageDocument()
        try doc.insert(StageNode(name: "Deck", kind: .parametric(ParametricObject(typeID: .deck))))
        let spot = LightSource(type: .spot, color: StageColor(red: 0, green: 0, blue: 0.5), intensity: 5_000,
                               beamAngle: 30, fieldAngle: 40, castsShadows: true)
        try doc.insert(StageNode(name: "Key", kind: .lightSource(spot), transform: StageTransform(translation: [0, -5, 5])))
        try doc.insert(StageNode(name: "Bulb", kind: .lightSource(LightSource(type: .point, intensity: 683))))
        let d = try RenderSceneBuilder().build(document: doc, camera: camera, settings: RenderSettings()).description
        let key = try #require(d.lights.first { $0.name == "Key" })
        #expect(key.kind == .spot && key.role == .lightSource)
        #expect(close(key.color, [0, 0, 1]))
        #expect(key.spotAngle == 40)
        #expect(close(key.power, Photometry.spotPower(lumens: 5_000, fullAngleDegrees: 30)))
        #expect(close(key.position, [0, -5, 5]))
        #expect(close(key.direction, [0, 0, -1]))
        let bulb = try #require(d.lights.first { $0.name == "Bulb" })
        #expect(bulb.kind == .point && close(bulb.power, 1))
    }

    @Test func settingsControlHazeAndStudioLights() throws {
        let doc = try SampleDocuments.festivalDemo()
        let off = RenderSettings(width: 99_999, samples: 0, hazeDensity: 0, studioLux: 0)
        let d = try RenderSceneBuilder().build(document: doc, camera: camera, settings: off).description
        #expect(d.haze == nil)
        #expect(!d.lights.contains { $0.role == .studio })
        #expect(d.settings.width == 8192 && d.settings.samples == 1)  // clamped
    }

    @Test func emitterLeavesTheBox() {
        let box = RenderSceneBuilder.Box(min: [-0.2, -0.2, -0.6], max: [0.2, 0.2, 0])
        let p = RenderSceneBuilder.emitterPosition(apex: [0, 0, -0.1], direction: [0, 0, -1], ownBounds: box)
        #expect(close(p.array, [0, 0, -0.65]))
        let outside = RenderSceneBuilder.emitterPosition(apex: [0, 0, -1], direction: [0, 0, -1], ownBounds: box)
        #expect(close(outside.array, [0, 0, -1.05]))
        let tilted = RenderSceneBuilder.emitterPosition(apex: .zero, direction: simd_normalize([1, 0, -1]), ownBounds: box)
        #expect(!box.contains(tilted))
    }

    @Test func emptyDocumentIsAnError() {
        #expect(throws: RenderSceneBuilder.BuildError.emptyScene) {
            try RenderSceneBuilder().build(document: StageDocument(), camera: camera, settings: RenderSettings())
        }
    }
}
