import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("Units, axes and recentring")
struct NormalizationTests {
    // MARK: Conversion

    @Test func yUpBecomesZUp() {
        let c = CoordinateConversion(from: .gltf)
        // glTF up (+Y) becomes model up (+Z); glTF front (+Z) becomes model −Y.
        expectClose(c.point(SIMD3(0, 1, 0)), SIMD3(0, 0, 1))
        expectClose(c.point(SIMD3(0, 0, 1)), SIMD3(0, -1, 0))
        expectClose(c.point(SIMD3(1, 2, 3)), SIMD3(1, -3, 2))
        #expect(abs(CoordinateConversion.yUpToZUp.determinant - 1) < 1e-12)
    }

    @Test func yUpImportIsTheInverseOfTheRenderersRotation() {
        // F-07 renders model (x, y, z) as RealityKit (x, z, −y). A Y-up source point must come
        // back unchanged after import + render.
        let render: (SIMD3<Double>) -> SIMD3<Double> = { SIMD3($0.x, $0.z, -$0.y) }
        let c = CoordinateConversion(from: .gltf)
        for p in [SIMD3<Double>(1, 2, 3), SIMD3(-4, 0.5, 9), SIMD3(0, 0, -1)] {
            expectClose(render(c.point(p)), p)
        }
    }

    @Test func unitsScalePointsAndLengths() {
        let mm = CoordinateConversion(from: .mvrScene)
        expectClose(mm.point(SIMD3(1000, 2000, 500)), SIMD3(1, 2, 0.5))
        #expect(mm.length(250) == 0.25)
        let inches = CoordinateConversion(from: SourceSpace(unit: .inch, upAxis: .z), additionalScale: 2)
        #expect(abs(inches.length(10) - 0.508) < 1e-12)
    }

    @Test func transformsAreConjugatedSoScaleStaysInTheTranslation() {
        let c = CoordinateConversion(from: SourceSpace(unit: .millimetre, upAxis: .y))
        let t = StageTransform(translation: SIMD3(100, 200, 300), rotation: simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(1, 1, 0))))
        let converted = c.transform(t)
        // The basis stays orthonormal: no unit scale leaks into it.
        expectClose(converted.scale, SIMD3(1, 1, 1), tolerance: 1e-12)
        // The translation is the converted point.
        expectClose(converted.translation, c.point(SIMD3(100, 200, 300)), tolerance: 1e-12)
    }

    @Test func hierarchyConvertedLevelByLevelMatchesConvertedWorldPoints() {
        let c = CoordinateConversion(from: SourceSpace(unit: .centimetre, upAxis: .y))
        let parent = StageTransform(translation: SIMD3(100, 50, -20), rotation: simd_quatd(angle: 1.1, axis: SIMD3(0, 1, 0)),
                                    scale: SIMD3(1, 2, 1))
        let child = StageTransform(translation: SIMD3(10, 0, 5), rotation: simd_quatd(angle: -0.4, axis: SIMD3(1, 0, 0)))
        let vertex = SIMD3<Double>(3, 4, 5)
        let sourceWorld = (parent * child).apply(toPoint: vertex)
        let modelWorld = (c.transform(parent) * c.transform(child)).apply(toPoint: c.point(vertex))
        expectClose(modelWorld, c.point(sourceWorld), tolerance: 1e-9)
    }

    @Test func meshConversionRotatesNormalsAndKeepsThemUnitLength() {
        let c = CoordinateConversion(from: SourceSpace(unit: .millimetre, upAxis: .y))
        let mesh = StageMesh(name: "m", positions: [SIMD3(0, 1000, 0)], normals: [SIMD3(0, 1, 0)],
                             parts: [StageMesh.Part(indices: [])])
        let out = c.mesh(mesh)
        #expect(simd_length(SIMD3<Double>(out.positions[0]) - SIMD3(0, 0, 1)) < 1e-6)
        #expect(simd_length(SIMD3<Double>(out.normals[0]) - SIMD3(0, 0, 1)) < 1e-6)
    }

    @Test func inverseRoundTripsForExporters() {
        let c = CoordinateConversion(from: SourceSpace(unit: .foot, upAxis: .y), additionalScale: 1.5)
        let p = SIMD3<Double>(1.25, -7, 3)
        expectClose(c.inverse.point(c.point(p)), p, tolerance: 1e-12)
        let t = StageTransform(translation: SIMD3(1, 2, 3), rotationAboutZDegrees: 30)
        #expect(c.inverse.transform(c.transform(t)).isApproximatelyEqual(to: t, tolerance: 1e-12))
        #expect(CoordinateConversion.identity.isIdentity)
        expectClose(c.after(c.inverse).point(p), p, tolerance: 1e-12)
    }

    // MARK: Options

    @Test func overrideBeatsFileBeatsFallback() {
        let fallback = SourceSpace(unit: .metre, upAxis: .z)
        let plain = ImportOptions()
        let fromFile = plain.resolveSourceSpace(fileUnit: .millimetre, fileUpAxis: .y, fallback: fallback)
        #expect(fromFile.space == SourceSpace(unit: .millimetre, upAxis: .y))
        #expect(fromFile.unitOrigin == .file && fromFile.upAxisOrigin == .file)
        #expect(fromFile.notes.allSatisfy { $0.severity == .info })

        let assumed = plain.resolveSourceSpace(fileUnit: nil, fileUpAxis: nil, fallback: fallback)
        #expect(assumed.space == fallback)
        #expect(assumed.unitOrigin == .assumed && assumed.upAxisOrigin == .assumed)
        #expect(assumed.notes.filter { $0.severity == .warning }.count == 2)

        let overridden = ImportOptions(unitOverride: .inch, upAxisOverride: .z, additionalScale: 2)
            .resolveSourceSpace(fileUnit: .millimetre, fileUpAxis: .y, fallback: fallback)
        #expect(overridden.space == SourceSpace(unit: .inch, upAxis: .z))
        #expect(overridden.unitOrigin == .override && overridden.upAxisOrigin == .override)
        #expect(abs(overridden.conversion.scale - 0.0508) < 1e-12)
        #expect(overridden.notes.contains { $0.text.contains("×2") })
    }

    @Test func linearUnitsAndSettings() {
        #expect(LinearUnit(LengthUnit.feetInches) == .foot)
        #expect(LinearUnit(LengthUnit.millimeter).metresPerUnit == 0.001)
        let options = ImportOptions(formatSettings: ["mvr.loadGDTFGeometry": "YES", "x": "maybe"])
        #expect(options.boolSetting("mvr.loadGDTFGeometry") == true)
        #expect(options.boolSetting("x") == nil)
        #expect(options.boolSetting("missing") == nil)
    }

    // MARK: Fragment normalization

    @Test func fragmentNormalizerKeepsWorldGeometryConsistent() throws {
        // Build in Y-up centimetres: a parent at (100, 0, 0) cm, a child 50 cm up (+Y), a 100 cm cube.
        var doc = StageDocument()
        let layer = DesignLayer(name: "L", elevation: 250)
        doc.layers = [layer]
        let meshID = MeshID()
        doc.meshes.upsert(FakeImporter.boxMesh(id: meshID, size: SIMD3(100, 100, 100)))
        let parent = try doc.add(StageNode(name: "P", kind: .group, transform: StageTransform(translation: SIMD3(100, 0, 0)), layerID: layer.id))
        let child = try doc.add(StageNode(name: "C", kind: .geometry(.mesh(MeshReference(meshID: meshID))),
                                          transform: StageTransform(translation: SIMD3(0, 50, 0)), layerID: layer.id), under: parent)
        let c = CoordinateConversion(from: SourceSpace(unit: .centimetre, upAxis: .y))
        let summary = try FragmentNormalizer.convert(&doc, using: c)
        #expect(summary.nodes == 2 && summary.meshes == 1 && summary.geometryItems == 1 && summary.layers == 1)
        #expect(summary.untouchedPayloads == 0)
        #expect(doc.layers[0].elevation == 2.5)
        // Child origin: (1, 0, 0.5) m plus 2.5 m layer elevation.
        expectClose(try #require(doc.worldTransform(of: child)).translation, SIMD3(1, 0, 3))
        // The cube's far corner (100, 100, 100) cm Y-up becomes (1, -1, 1) m Z-up.
        let bounds = try #require(doc.meshes[meshID]?.bounds)
        #expect(simd_length(SIMD3<Double>(bounds.max) - SIMD3(1, 0, 1)) < 1e-6)
        #expect(simd_length(SIMD3<Double>(bounds.min) - SIMD3(0, -1, 0)) < 1e-6)
        #expect(doc.validate().isEmpty)
    }

    @Test func fragmentNormalizerCountsPayloadsItCannotConvert() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer]
        try doc.add(StageNode(name: "Text", kind: .annotation(Annotation(text: "hi")), layerID: layer.id))
        try doc.add(StageNode(name: "Deck", kind: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(2)])),
                              layerID: layer.id))
        let summary = try FragmentNormalizer.convert(&doc, using: CoordinateConversion(from: .mvrScene))
        #expect(summary.untouchedPayloads == 2)
        let identity = try FragmentNormalizer.convert(&doc, using: .identity)
        #expect(identity.nodes == 0)
    }

    // MARK: Recentring

    @Test func packRecentresLargeCoordinatesInDouble() {
        let far = SIMD3<Double>(512_345.678, 6_789_012.345, 12)
        let positions = [far, far + SIMD3(0.001, 0, 0), far + SIMD3(0, 0.002, 0.5)]
        let (local, offset) = MeshRecentring.pack(positions, threshold: 100)
        for (p, l) in zip(positions, local) {
            // Sub-millimetre detail survives (it would not in Float at 6.8 km).
            expectClose(SIMD3<Double>(l) + offset, p, tolerance: 1e-6)
        }
        let near = MeshRecentring.pack([SIMD3(1, 2, 3), SIMD3(2, 3, 4)], threshold: 100)
        #expect(near.offset == .zero)
        #expect(MeshRecentring.pack([]).positions.isEmpty)
    }

    @Test func recentreMeshesCompensatesEveryUseIncludingSymbols() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer]
        let meshID = MeshID()
        let base = SIMD3<Float>(5000, 3000, 10)
        doc.meshes.upsert(StageMesh(id: meshID, name: "venue", positions: [base, base + SIMD3(2, 0, 0), base + SIMD3(0, 2, 2)],
                                    parts: [StageMesh.Part(indices: [0, 1, 2])]))
        let ref = MeshReference(meshID: meshID)
        let itemTransform = StageTransform(translation: SIMD3(1, 0, 0), rotationAboutZDegrees: 90)
        let a = try doc.add(StageNode(name: "A", kind: .geometry(FreeGeometry(items: [.mesh(ref, transform: itemTransform)])), layerID: layer.id))
        let b = try doc.add(StageNode(name: "B", kind: .fixture(FixtureData(geometry: [.mesh(ref)])), layerID: layer.id))
        let symbol = SymbolDefinition(name: "S")
        try doc.addSymbol(symbol)
        let content = StageNode(name: "SC", kind: .focusPoint(FocusPoint(geometry: [.mesh(ref)])))
        try doc.insert(content, into: .symbol(symbol.id))

        func worldVertices(_ d: StageDocument, _ id: NodeID) throws -> [SIMD3<Double>] {
            let node = try #require(d.node(id))
            let world = d.worldTransform(of: id) ?? .identity
            let item = try #require(node.kind.geometryItems.first)
            let mesh = try #require(d.meshes[meshID])
            return mesh.positions.map { (world * item.transform).apply(toPoint: SIMD3<Double>($0)) }
        }
        let before = try [a, b, content.id].map { try worldVertices(doc, $0) }
        let offsets = try MeshRecentring.recentreMeshes(in: &doc, threshold: 100)
        #expect(offsets.count == 1)
        let bounds = try #require(doc.meshes[meshID]?.bounds)
        #expect(simd_length(SIMD3<Double>(bounds.min + bounds.max) / 2) < 1e-3)
        let after = try [a, b, content.id].map { try worldVertices(doc, $0) }
        for (x, y) in zip(before.joined(), after.joined()) { expectClose(x, y, tolerance: 1e-3) }
        #expect(doc.validate().isEmpty)
        // A second pass finds nothing to do.
        #expect(try MeshRecentring.recentreMeshes(in: &doc, threshold: 100).isEmpty)
    }

    @Test func boundsIncludeSymbolsAndGeometryLessNodes() throws {
        let doc = try SampleFragment.make()
        let b = try #require(DocumentBounds.sceneBounds(of: doc))
        // Speaker instance at x = −5 with a 2 m wide box; truss B at x = 3 on a 6 m layer.
        #expect(b.min.x == -5)
        #expect(b.max.x == 3)
        #expect(b.max.z == 6)
        #expect(DocumentBounds.sceneBounds(of: StageDocument()) == nil)
    }
}
