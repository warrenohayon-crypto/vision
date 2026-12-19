import Foundation
import Testing
import VisionStageCore // deliberately NOT @testable: this is the API the app sees.

@Suite("Units and snapping public API")
struct UnitsSnappingPublicAPITests {
    @Test func parseAndFormatWithPublicAPIOnly() throws {
        let units = DocumentUnits(displayUnit: .feetInches, displayPrecision: 16)
        let metres = try units.parseLength("12' 6 1/2\"")
        #expect(units.format(metres) == "12'-6 1/2\"")

        let parser = StageLengthParser(options: StageLengthParser.Options(defaultUnit: .millimeter, decimalMark: .comma, bareFeetInchesValue: .feet))
        #expect(try parser.metres(from: "3,5 m") == 3.5)
        #expect(try StageLengthParser.metres(from: "350cm") == 3.5)
        do {
            _ = try StageLengthParser.metres(from: "3,500")
            Issue.record("expected an error")
        } catch {
            #expect(error == .ambiguousSeparator("3,500", position: 0))
            #expect(!error.description.isEmpty)
        }

        var options = StageLengthFormatter.Options(unit: .meter, decimals: 2)
        options.decimalMark = .comma
        options.trimsTrailingZeros = true
        options.feetInchesStyle = .spaced
        options.showsZeroFeet = false
        options.showsZeroInches = false
        options.showsUnitSymbol = true
        options.spaceBeforeSymbol = false
        options.inchDenominator = 32
        let formatter = StageLengthFormatter(options: options)
        #expect(formatter.string(fromMetres: 3.5) == "3,5m")
        #expect(formatter.quantum > 0)
        #expect(LengthUnit.feetInches.metres(fromValue: 1) == LengthMath.metres(fromFeet: 1))
    }

    @Test func snapWithPublicAPIOnly() {
        let owner = NodeID()
        var primitives: [SnapPrimitive] = [
            .segment(SIMD3(0, 0, 0), SIMD3(2, 0, 0), owner: owner),
            .arc(SnapArc(center: .zero, normal: SIMD3(0, 0, 1), radius: 1, startDirection: SIMD3(1, 0, 0), sweep: .pi), owner: owner),
            .marker(SIMD3(5, 5, 0), kind: .center),
            .triangle(SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            SnapPrimitive(.curve([SIMD3(0, 0, 0), SIMD3(1, 1, 0)])),
        ]
        primitives += SnapPrimitive.primitives(for: Curve2D.circle(center: SIMD2(3, 3), radius: 1), transform: .identity, owner: owner)
        primitives += SnapPrimitive.primitives(for: StageMesh(name: "T", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                                                              parts: [.init(indices: [0, 1, 2])]))
        var settings = SnapSettings(enabledKinds: Set(SnapKind.allCases), tolerance: 0.1, angularTolerance: nil,
                                    grid: SnapGrid(origin: .zero, uAxis: SIMD3(1, 0, 0), vAxis: SIMD3(0, 1, 0), spacing: SIMD2(0.5, 0.5)),
                                    alongLineStep: 0.25, ranking: .priorityThenDistance, priority: SnapKind.allCases,
                                    maxCandidates: 8, intersectionTolerance: 1e-6)
        settings.tolerance = 0.2
        let candidates = SnapEngine.candidates(for: .point(SIMD3(1.98, 0.01, 0)), in: primitives, settings: settings)
        #expect(candidates.first?.kind == .endpoint)
        #expect(candidates.first?.sources.contains(0) == true)
        let best = SnapEngine.bestCandidate(for: .ray(origin: SIMD3(0.2, 0.2, 3), direction: SIMD3(0, 0, -1)), in: primitives,
                                            settings: SnapSettings(enabledKinds: [.face], tolerance: 0.01))
        #expect(best?.normal != nil && best?.angularDistance != nil)
        #expect(SnapSettings.coarse.angularTolerance != nil)
        #expect(SnapSettings.precise().tolerance == 0.005)
        let candidate = SnapCandidate(kind: .grid, point: .zero, distance: 0)
        #expect(candidate.sources.isEmpty && candidate.distanceAlong == nil)
        #expect(SnapGrid(spacing: 1).nearestNode(to: SIMD3(0.6, 0.4, 0)) == SIMD3(1, 0, 0))
        #expect(SnapMath.closestPointOnSegment(SIMD3(1, 1, 0), .zero, SIMD3(2, 0, 0)).point == SIMD3(1, 0, 0))
    }

    /// D5-01: what the 3D drag uses to snap a fixture to a truss, with the public API only.
    @MainActor
    @Test func trussSnappingWithPublicAPIOnly() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Rigging")
        doc.layers = [layer]
        let trussID = try doc.add(StageNode(name: "Truss", kind: .parametric(ParametricObject(typeID: .truss, parameters: [
            "length": .length(3), "profile": .string("F34"),
        ])), transform: StageTransform(translation: SIMD3(0, 0, 6)), layerID: layer.id))
        let fixtureID = try doc.add(StageNode(name: "Spot", kind: .fixture(FixtureData()), layerID: layer.id))
        let world = try #require(doc.parentFrame(of: fixtureID)) * doc.node(fixtureID)!.transform
        let index = TrussSnapIndex(document: doc, catalog: .bundled, excluding: Set(doc.subtreeIDs(of: fixtureID)))
        #expect(index.count == 1 && index.span(for: trussID)?.section.kind == .box)
        let mounting = TrussMounting.of(doc.node(fixtureID)!, world: world, catalog: .bundled)
        #expect(mounting.mount == .hung)
        let snap = try #require(TrussSnapper.snap(.point(SIMD3(0.1, 0, 5.9)), in: index, mounting: mounting, fixtureWorld: world,
                                                  settings: .headset(displayScale: 1.0 / 20, grid: .lacing)))
        #expect(snap.trussID == trussID && snap.point.z == 6 && snap.lineStart != snap.lineEnd)
        let store = DocumentStore(document: doc)
        let settle = try #require(TrussSnapper.settleCommand(for: fixtureID, snap: snap, in: doc))
        try store.apply(settle)
        #expect(store.document.node(fixtureID)?.parent == .node(trussID))
        #expect(TrussSection(kind: .ladder, length: 2, size: 0.3).chordOffsets.count == 2)
        #expect(TrussSection.profileSize(named: "f44") == 0.39)
        #expect(AlongTrussGrid.step(0.5).snap(0.7, section: TrussSection(kind: .box, length: 2, size: 0.29)) == 0.5)
        #expect(TrussSnapSettings.viewport(radiansPerPoint: 0.001).captureDistance == TrussSnapSettings.minimumCapture)
    }
}
