import Foundation
import simd
import Testing
@testable import VisionStageCore

private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tol: Double = 1e-9) -> Bool { simd_distance(a, b) <= tol }
private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { Swift.abs(a - b) <= tol }
private func P(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { SIMD3(x, y, z) }
private func axis(_ t: StageTransform, _ i: Int) -> SIMD3<Double> { t.matrix[i].xyz }

/// F34-sized 3 m box span (r = 0.02465, chord half-offset 0.12035).
private let f34 = TrussSection(kind: .box, length: 3, size: 0.29)
private let catalog = ProductCatalog.bundled

private func truss(_ name: String = "Truss", at t: StageTransform, length: Double = 3, profile: String = "F34",
                   layer: LayerID?) -> StageNode {
    StageNode(name: name, kind: .parametric(ParametricObject(typeID: .truss, parameters: [
        "length": .length(length), "profile": .string(profile),
    ])), transform: t, layerID: layer)
}

private func fixture(_ name: String = "Spot", productShape: CatalogShape = .movingHead, at t: StageTransform = .identity,
                     layer: LayerID?) -> StageNode {
    let product = catalog.products.first { $0.shape == productShape }!
    return StageNode(name: name, kind: .fixture(FixtureData(catalogProductID: product.id)), transform: t, layerID: layer)
}

private func settings(capture: Double = 0.3, release: Double = 0.6, grid: AlongTrussGrid = .step(0.25)) -> TrussSnapSettings {
    TrussSnapSettings(captureDistance: capture, releaseDistance: release, grid: grid)
}

@Suite("Truss snapping")
struct TrussSnappingTests {
    // MARK: Sections

    @Test func sectionsMatchTheRendererGeometry() {
        let r = f34.chordRadius
        #expect(near(r, 0.29 * 0.085))
        #expect(f34.chordOffsets.count == 4)
        #expect(f34.chordOffsets.filter { near($0.y, r) }.count == 2)          // two bottom chords
        #expect(f34.chordOffsets.filter { near($0.y, 0.29 - r) }.count == 2)   // two top chords
        #expect(f34.chordOffsets.allSatisfy { near(Swift.abs($0.x), 0.145 - r) })
        let tri = TrussSection(kind: .triangle, length: 2, size: 0.3)
        #expect(tri.chordOffsets.filter { near($0.y, tri.chordRadius) }.count == 2)
        #expect(tri.chordOffsets.contains { near($0.x, 0) && near($0.y, 0.3 * 0.87 - tri.chordRadius) })
        let ladder = TrussSection(kind: .ladder, length: 2, size: 0.3)
        #expect(ladder.chordOffsets.map(\.x) == [0, 0])
        #expect(f34.segmentCount == 10 && near(f34.segmentSpacing, 0.3))
    }

    @Test func resolvesCatalogProductsAndParameters() throws {
        // A catalog span placed as the app does (width, height, depth and length parameters).
        let box = try #require(catalog.products.first { $0.shape == .boxTruss })
        let section = try #require(TrussSection.resolve(StageNode(name: "s", kind: box.makeNodeKind()), catalog: catalog))
        #expect(section.kind == .box && near(section.length, box.width) && near(section.size, box.height))
        // Profile and length parameters win (the sample documents' spans).
        let sample = TrussSection.resolve(ParametricObject(typeID: .truss, parameters: ["length": .length(12), "profile": .string("F44")]),
                                          catalog: catalog)
        #expect(sample == TrussSection(kind: .box, length: 12, size: 0.39))
        if let tri = catalog.products.first(where: { $0.shape == .triangleTruss }) {
            #expect(TrussSection.resolve(StageNode(name: "t", kind: tri.makeNodeKind()), catalog: catalog)?.kind == .triangle)
        }
        // Towers, corner blocks and base plates are not spans; nor is a deck.
        for shape in [CatalogShape.trussTower, .cornerBlock, .basePlate] {
            if let p = catalog.products.first(where: { $0.shape == shape }) {
                #expect(TrussSection.resolve(StageNode(name: "x", kind: p.makeNodeKind()), catalog: catalog) == nil)
            }
        }
        #expect(TrussSection.resolve(ParametricObject(typeID: .deck), catalog: catalog) == nil)
    }

    // MARK: Straight spans

    @Test func hungFixtureSnapsUnderTheNearestBottomChord() throws {
        let trussID = NodeID()
        var index = TrussSnapIndex()
        let added = index.add(nodeID: trussID, world: StageTransform(translation: P(0, 0, 8)), section: f34)
        #expect(added)
        let half = 0.145 - f34.chordRadius
        // Near the +Y side, slightly low; 1.9 m from the start end → grid 2.0 m → x = +0.5.
        let snap = try #require(TrussSnapper.snap(.point(P(0.4, 0.05, 7.9)), in: index, mounting: .hung,
                                                  fixtureWorld: .identity, settings: settings()))
        #expect(snap.trussID == trussID)
        #expect(near(snap.point, P(0.5, half, 8)))           // the underside of the chord is the span's z = 0
        #expect(near(snap.distanceAlong, 2.0))
        #expect(near(snap.localTransform.translation, P(0.5, half, 0)))
        #expect(near(axis(snap.worldTransform, 2), P(0, 0, 1)))  // hung: Z up (F-07)
        #expect(near(snap.lineStart, P(-1.5, half, 8)) && near(snap.lineEnd, P(1.5, half, 8)))
        // The −Y side.
        let other = try #require(TrussSnapper.snap(.point(P(-0.2, -0.2, 7.95)), in: index, mounting: .hung,
                                                   fixtureWorld: .identity, settings: settings()))
        #expect(near(other.point, P(-0.25, -half, 8)))
        // Out of reach.
        #expect(TrussSnapper.snap(.point(P(0, 2, 8)), in: index, mounting: .hung, fixtureWorld: .identity, settings: settings()) == nil)
    }

    @Test func rotatedSpanKeepsFixtureAlongItAndFacingItsWay() throws {
        // A span turned 90° about Z: it runs along world Y.
        let world = StageTransform(translation: P(2, 3, 6), rotationAboutZDegrees: 90)
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: world, section: f34)
        let half = 0.145 - f34.chordRadius
        // A fixture facing world −Y: it keeps facing −Y (the span axis is +Y).
        let facing = StageTransform(rotation: simd_quatd(angle: -.pi / 2, axis: P(0, 0, 1)))
        let snap = try #require(TrussSnapper.snap(.point(P(2.1, 3.62, 5.9)), in: index, mounting: .hung,
                                                  fixtureWorld: facing, settings: settings()))
        // Local +Y of the span is world −X, so the +X side is the span's −Y chord.
        #expect(near(snap.point, P(2 + half, 3.5, 6)))
        #expect(near(axis(snap.worldTransform, 0), P(0, -1, 0)))
        #expect(near(axis(snap.worldTransform, 2), P(0, 0, 1)))
        #expect(near(snap.localTransform.translation, P(0.5, -half, 0)))
        // Applying the local transform under the span gives back the world transform.
        #expect((world * snap.localTransform).isApproximatelyEqual(to: snap.worldTransform))
    }

    @Test func rakedSpanHangsFixturesPlumbInRoll() throws {
        // A span pitched 20° up along its length.
        let world = StageTransform(translation: P(0, 0, 5), rotation: simd_quatd(angle: -20 * .pi / 180, axis: P(0, 1, 0)))
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: world, section: f34)
        let snap = try #require(TrussSnapper.snap(.point(P(0, 0, 4.9)), in: index, mounting: .hung,
                                                  fixtureWorld: .identity, settings: settings(grid: .free)))
        let z = axis(snap.worldTransform, 2)
        #expect(Swift.abs(z.y) < 1e-12)          // no roll
        #expect(z.z > 0.9)                       // up, tilted only with the rake
        #expect(Swift.abs(simd_dot(z, axis(snap.worldTransform, 0))) < 1e-12)
    }

    @Test func nearlyVerticalSpansAreSkipped() {
        var index = TrussSnapIndex()
        let leg = StageTransform(rotation: simd_quatd(angle: .pi / 2, axis: P(0, 1, 0)))
        let added = index.add(nodeID: NodeID(), world: leg, section: f34)
        #expect(!added)
        #expect(index.count == 0)
    }

    @Test func cornerPicksTheNearerSpanAndClampsToItsEnd() throws {
        // An L: span A along X from x = 0 to 3, span B along Y from y = 0 to 3, meeting at (3, 0).
        let a = NodeID(), b = NodeID()
        var index = TrussSnapIndex()
        index.add(nodeID: a, world: StageTransform(translation: P(1.5, 0, 8)), section: f34)
        index.add(nodeID: b, world: StageTransform(translation: P(3, 1.5, 8), rotationAboutZDegrees: 90), section: f34)
        let s = settings(capture: 0.3, grid: .free)
        let onB = try #require(TrussSnapper.snap(.point(P(3.1, 0.6, 8)), in: index, mounting: .hung, fixtureWorld: .identity, settings: s))
        #expect(onB.trussID == b)
        let onA = try #require(TrussSnapper.snap(.point(P(2.2, 0.1, 8)), in: index, mounting: .hung, fixtureWorld: .identity, settings: s))
        #expect(onA.trussID == a)
        // Past A's far end: clamped to its end.
        let wide = settings(capture: 0.8, grid: .step(0.25))
        let end = try #require(TrussSnapper.snap(.point(P(3.4, -0.6, 8)), in: index, mounting: .hung, fixtureWorld: .identity, settings: wide))
        #expect(end.trussID == a)
        #expect(near(end.distanceAlong, 3) && near(end.point.x, 3))
    }

    // MARK: Hung or standing

    @Test func mountingFollowsTheF07Rule() {
        let hung = fixture(layer: nil)
        #expect(TrussMounting.of(hung, world: .identity, catalog: catalog) == .hung)
        let flipped = StageTransform(rotation: simd_quatd(angle: .pi, axis: P(1, 0, 0)))
        #expect(TrussMounting.of(hung, world: flipped, catalog: catalog) == TrussMounting(mount: .standing, isFlipped: true))
        let hazer = fixture(productShape: .hazer, layer: nil)
        #expect(TrussMounting.of(hazer, world: .identity, catalog: catalog) == TrussMounting(mount: .standing, isFlipped: false))
    }

    @Test func standingFixturesGoOnTheTopChord() throws {
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: StageTransform(translation: P(0, 0, 2)), section: f34)
        let half = 0.145 - f34.chordRadius
        let flipped = StageTransform(rotation: simd_quatd(angle: .pi, axis: P(1, 0, 0)))
        let standing = TrussMounting(mount: .standing, isFlipped: true)
        let snap = try #require(TrussSnapper.snap(.point(P(0, 0.1, 2.35)), in: index, mounting: standing,
                                                  fixtureWorld: flipped, settings: settings()))
        #expect(near(snap.point, P(0, half, 2.29)))          // the top of the top chord
        #expect(axis(snap.worldTransform, 2).z < -0.999)     // still upside down: stands on its origin
        #expect(StageItems.isUpsideDown(snap.worldTransform))
        // Not hangable: stands upright.
        let upright = try #require(TrussSnapper.snap(.point(P(0, 0.1, 2.35)), in: index, mounting: TrussMounting(mount: .standing),
                                                     fixtureWorld: .identity, settings: settings()))
        #expect(axis(upright.worldTransform, 2).z > 0.999)
        // A hung fixture probing from above still goes under a bottom chord.
        let hung = try #require(TrussSnapper.snap(.point(P(0, 0.1, 2.35)), in: index, mounting: .hung,
                                                  fixtureWorld: .identity, settings: settings(capture: 0.5)))
        #expect(near(hung.point.z, 2))
    }

    @Test func rolledSpanStillHangsUnderItsLowestChords() throws {
        // A triangle span rolled upside down (apex down): the single chord is now the lowest.
        let tri = TrussSection(kind: .triangle, length: 2, size: 0.3)
        let rolled = StageTransform(translation: P(0, 0, 6), rotation: simd_quatd(angle: .pi, axis: P(1, 0, 0)))
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: rolled, section: tri)
        let span = try #require(index.spans.first)
        #expect(span.bottomChords.count == 1 && span.topChords.count == 2)
        let snap = try #require(TrussSnapper.snap(.point(P(0, 0, 5.6)), in: index, mounting: .hung,
                                                  fixtureWorld: .identity, settings: settings(capture: 0.3)))
        #expect(near(snap.point, P(0, 0, 6 - tri.height), 1e-9))
        #expect(axis(snap.worldTransform, 2).z > 0.999)
    }

    // MARK: Hysteresis and unsnap

    @Test func releaseIsWiderThanCapture() throws {
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: StageTransform(translation: P(0, 0, 8)), section: f34)
        let half = 0.145 - f34.chordRadius
        let s = settings(capture: 0.1, release: 0.2, grid: .free)
        let probe = { (d: Double) in SnapProbe.point(P(0, half, 8 - d)) }
        #expect(TrussSnapper.snap(probe(0.15), in: index, mounting: .hung, fixtureWorld: .identity, settings: s) == nil)
        let caught = try #require(TrussSnapper.snap(probe(0.05), in: index, mounting: .hung, fixtureWorld: .identity, settings: s))
        let held = TrussSnapper.snap(probe(0.15), in: index, mounting: .hung, fixtureWorld: .identity, settings: s, current: caught)
        #expect(held?.trussID == caught.trussID)
        #expect(TrussSnapper.snap(probe(0.25), in: index, mounting: .hung, fixtureWorld: .identity, settings: s, current: held) == nil)
    }

    @Test func heldSpanWinsOverANearerOneUntilReleased() throws {
        let a = NodeID(), b = NodeID()
        var index = TrussSnapIndex()
        index.add(nodeID: a, world: StageTransform(translation: P(0, 0, 8)), section: f34)
        index.add(nodeID: b, world: StageTransform(translation: P(0, 0.5, 8)), section: f34)
        let s = settings(capture: 0.15, release: 0.4, grid: .free)
        let onA = try #require(TrussSnapper.snap(.point(P(0, 0, 7.95)), in: index, mounting: .hung, fixtureWorld: .identity, settings: s))
        #expect(onA.trussID == a)
        // Between the two, a little nearer B: A is kept.
        let mid = TrussSnapper.snap(.point(P(0, 0.3, 7.95)), in: index, mounting: .hung, fixtureWorld: .identity, settings: s, current: onA)
        #expect(mid?.trussID == a)
        // Fresh (no current): B.
        #expect(TrussSnapper.snap(.point(P(0, 0.3, 7.95)), in: index, mounting: .hung, fixtureWorld: .identity, settings: s)?.trussID == b)
    }

    @Test func rayProbeCatchesWhatItPointsAt() throws {
        var index = TrussSnapIndex()
        let id = NodeID()
        index.add(nodeID: id, world: StageTransform(translation: P(0, 10, 8)), section: f34)
        let s = TrussSnapSettings(captureDistance: 0.02, captureAngle: 3 * .pi / 180, grid: .free)
        // From eye height at the origin, towards a point 10 cm beside the chord 12.8 m away.
        let target = P(0.6, 10 + 0.12 + 0.1, 8)
        let snap = try #require(TrussSnapper.snap(.ray(origin: P(0, 0, 1.6), direction: target - P(0, 0, 1.6)), in: index,
                                                  mounting: .hung, fixtureWorld: .identity, settings: s))
        #expect(snap.trussID == id)
        #expect(near(snap.point.x, 0.6, 0.05))
        // Pointing well away misses.
        #expect(TrussSnapper.snap(.ray(origin: P(0, 0, 1.6), direction: P(1, 0, 0)), in: index, mounting: .hung,
                                  fixtureWorld: .identity, settings: s) == nil)
    }

    // MARK: Grid

    @Test func alongTrussGrid() {
        #expect(near(AlongTrussGrid.step(0.25).snap(1.13, section: f34), 1.25))
        #expect(near(AlongTrussGrid.free.snap(1.13, section: f34), 1.13))
        #expect(near(AlongTrussGrid.lacing.snap(1.13, section: f34), 1.2))
        #expect(near(AlongTrussGrid.step(0.25).snap(-1, section: f34), 0))
        // A 2.9 m span on a 0.4 m grid: never past the far end.
        let odd = TrussSection(kind: .box, length: 2.9, size: 0.29)
        #expect(near(AlongTrussGrid.step(0.4).snap(2.85, section: odd), 2.8))
        #expect(near(AlongTrussGrid.step(0).snap(1.13, section: f34), 1.13))
    }

    // MARK: Display scale

    @Test func thresholdsFeelTheSameAtEveryScale() {
        for (scale, capture) in [(1.0 / 50, 1.5), (1.0 / 20, 0.6), (1.0, 0.03)] {
            let s = TrussSnapSettings.headset(displayScale: scale)
            #expect(near(s.captureDistance, capture, 1e-9))
            #expect(near(s.captureDistance * scale, TrussSnapSettings.headsetCaptureReal, 1e-12))
            #expect(near(s.releaseDistance * scale, TrussSnapSettings.headsetReleaseReal, 1e-12))
        }
        #expect(TrussSnapSettings.headset(displayScale: 10).captureDistance == TrussSnapSettings.minimumCapture)
        #expect(TrussSnapSettings.headset(displayScale: 0).captureDistance == 0.03)
        let v = TrussSnapSettings.viewport(radiansPerPoint: 0.001)
        #expect(near(v.captureAngle, 0.01) && near(v.releaseAngle, 0.02))
    }

    // MARK: Document: index, reparenting, undo

    /// A layer at 0.5 m elevation, a span at 8 m (scene root), a fixture on the floor.
    private func rig() throws -> (doc: StageDocument, truss: NodeID, fixture: NodeID) {
        var (doc, layer) = makeEmptyDoc()
        doc.layers[0].elevation = 0.5
        let t = try doc.add(truss(at: StageTransform(translation: P(0, 0, 8)), layer: layer))
        let f = try doc.add(fixture(at: StageTransform(translation: P(1, -3, 0)), layer: layer))
        return (doc, t, f)
    }

    @Test func indexFromADocumentSkipsHiddenAndExcludedNodes() throws {
        var (doc, t, f) = try rig()
        let index = TrussSnapIndex(document: doc, catalog: catalog, excluding: Set(doc.subtreeIDs(of: f)))
        #expect(index.count == 1)
        #expect(near(try #require(index.span(for: t)).world.translation, P(0, 0, 8.5)))   // layer elevation included
        #expect(TrussSnapIndex(document: doc, catalog: catalog, excluding: [t]).count == 0)
        try doc.updateNode(t) { $0.isVisible = false }
        #expect(TrussSnapIndex(document: doc, catalog: catalog).count == 0)
    }

    @Test func lockedSpansAreLeftOut() throws {
        var (doc, t, _) = try rig()
        try doc.updateNode(t) { $0.isLocked = true }
        #expect(TrussSnapIndex(document: doc, catalog: catalog).count == 0)
        #expect(TrussSnapIndex(document: doc, catalog: catalog, excludingLocked: false).count == 1)
        try doc.updateNode(t) { $0.isLocked = false }
        doc.layers[0].isLocked = true
        #expect(TrussSnapIndex(document: doc, catalog: catalog).count == 0)
        doc.layers[0].isLocked = false
        // Under a locked parent (a roof).
        let roof = try doc.add(StageNode(name: "Roof", kind: .parametric(ParametricObject(typeID: .roof)), layerID: doc.layers[0].id, isLocked: true))
        try doc.moveNode(t, to: .node(roof))
        #expect(TrussSnapIndex(document: doc, catalog: catalog).count == 0)
    }

    /// Drags the fixture as the app does: samples under one key, then the settle command.
    @MainActor
    private func drag(_ store: DocumentStore, _ id: NodeID, through probes: [SIMD3<Double>], settings s: TrussSnapSettings) throws -> TrussSnapResult? {
        let doc = store.document
        let frame = try #require(doc.parentFrame(of: id))
        let startWorld = frame * doc.node(id)!.transform
        let index = TrussSnapIndex(document: doc, catalog: catalog, excluding: Set(doc.subtreeIDs(of: id)))
        let mounting = TrussMounting.of(doc.node(id)!, world: startWorld, catalog: catalog)
        let key = UUID()
        var snap: TrussSnapResult?
        for p in probes {
            snap = TrussSnapper.snap(.point(p), in: index, mounting: mounting, fixtureWorld: startWorld, settings: s, current: snap)
            let world = snap?.worldTransform ?? StageTransform(translation: p)
            try store.apply(SetTransformsCommand.setTransform(frame.inverse * world, of: id), coalescingKey: key)
        }
        if let settle = TrussSnapper.settleCommand(for: id, snap: snap, in: store.document) {
            try store.apply(settle, coalescingKey: key)
        }
        store.endCoalescing()
        return snap
    }

    @MainActor
    @Test func snapReparentsUnderTheTrussInOneUndoStep() throws {
        let (doc, t, f) = try rig()
        let store = DocumentStore(document: doc)
        let snap = try #require(try drag(store, f, through: [P(1, -2, 4), P(0.6, -0.5, 8), P(0.6, 0.1, 8.45)], settings: settings()))
        #expect(store.undoCount == 1)
        let after = store.document
        #expect(after.node(f)?.parent == .node(t))
        #expect(after.node(f)?.transform == snap.localTransform)
        #expect(after.worldTransform(of: f)!.isApproximatelyEqual(to: snap.worldTransform, tolerance: 1e-9))
        #expect(after.validate().isEmpty)

        // Moving the truss carries the fixture.
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: P(2, 0, 8)), of: t))
        #expect(near(store.document.worldTransform(of: f)!.translation, snap.point + P(2, 0, 0)))
        try store.undo()

        // Undo restores the document exactly (parent, index, transform); redo replays it.
        try store.undo()
        #expect(store.document == doc)
        try store.redo()
        #expect(store.document == after)
    }

    @MainActor
    @Test func draggingAwayUnsnapsToTheSceneKeepingTheWorldTransform() throws {
        let (doc, t, f) = try rig()
        let store = DocumentStore(document: doc)
        _ = try drag(store, f, through: [P(0.6, 0.1, 8.45)], settings: settings())
        let snapped = store.document
        #expect(snapped.node(f)?.parent == .node(t))
        // Second drag: away from the truss.
        let away = try drag(store, f, through: [P(0.6, 0.1, 8.45), P(0.6, 2, 8.45), P(3, 4, 8.45)], settings: settings())
        #expect(away == nil)
        #expect(store.undoCount == 2)
        #expect(store.document.node(f)?.parent == .scene)
        #expect(store.document.worldTransform(of: f)!.isApproximatelyEqual(to: StageTransform(translation: P(3, 4, 8.45)), tolerance: 1e-9))
        try store.undo()
        #expect(store.document == snapped)
    }

    // MARK: Rigging points (DEMO-02)

    private func hoist(_ name: String = "Hoist", productID: String = "columbus-mckinnon-lodestar-1-t",
                       at t: StageTransform = .identity, layer: LayerID?) -> StageNode {
        let product = catalog.product(id: productID)!
        return product.makePlacedNode(name: name, position: t.translation, layerID: layer)
    }

    @Test func hoistsPickTheSpanOnTopCentred() throws {
        var index = TrussSnapIndex()
        index.add(nodeID: NodeID(), world: StageTransform(translation: P(0, 0, 8)), section: f34)
        // Every hoist is a pick, whatever its height (a placed hoist above 2.5 m is `hung`); a sling is not.
        let high = hoist(at: StageTransform(translation: P(0, 0, 9)), layer: nil)
        #expect(high.kind.parametric?.parameters["hung"]?.boolValue == true)
        #expect(TrussMounting.of(high, world: high.transform, catalog: catalog) == .pick)
        #expect(TrussMounting.isRiggingPoint(high, catalog: catalog))
        let sling = try #require(catalog.products.first { $0.shape == .spanset })
        #expect(!TrussMounting.isRiggingPoint(sling.makePlacedNode(position: .zero, layerID: nil), catalog: catalog))
        #expect(!TrussMounting.isRiggingPoint(fixture(layer: nil), catalog: catalog))

        // Probing near the +Y top chord still lands on the centre line, on top of the truss.
        let snap = try #require(TrussSnapper.snap(.point(P(1.1, 0.1, 8.4)), in: index, mounting: .pick,
                                                  fixtureWorld: .identity, settings: settings()))
        #expect(near(snap.point, P(1, 0, 8.29)))                  // grid 2.5 m from the start end; top of the chords
        #expect(axis(snap.worldTransform, 2).z > 0.999)            // upright: body above the hook
        #expect(near(snap.lineStart, P(-1.5, 0, 8.29)) && near(snap.lineEnd, P(1.5, 0, 8.29)))
        // Far from the truss: no snap.
        #expect(TrussSnapper.snap(.point(P(1, 3, 8.4)), in: index, mounting: .pick, fixtureWorld: .identity, settings: settings()) == nil)
        // A triangle truss has one top chord: the hook sits on it.
        var tri = TrussSnapIndex()
        let section = TrussSection(kind: .triangle, length: 2, size: 0.3)
        tri.add(nodeID: NodeID(), world: StageTransform(translation: P(0, 0, 5)), section: section)
        let apex = try #require(section.chordOffsets.max { $0.y < $1.y })
        let triSnap = try #require(TrussSnapper.snap(.point(P(0, 0, 5.4)), in: tri, mounting: .pick, fixtureWorld: .identity,
                                                     settings: settings()))
        #expect(near(triSnap.point, P(0, apex.x, 5 + apex.y + section.chordRadius)))
    }

    @MainActor
    @Test func hoistSnapReparentsUnderTheSpanInOneUndoStepAndCarriesTheLoad() throws {
        let (doc0, t, f) = try rig()
        var doc = doc0
        let h1 = try doc.add(hoist("Hoist 1", at: StageTransform(translation: P(-3, -4, 0)), layer: doc.layers[0].id))
        let h2 = try doc.add(hoist("Hoist 2", at: StageTransform(translation: P(3, -4, 0)), layer: doc.layers[0].id))
        let store = DocumentStore(document: doc)
        // Span at 8.5 m world (layer elevation 0.5): its top is at 8.79.
        let s1 = try #require(try drag(store, h1, through: [P(-2, -2, 6), P(-1.4, 0.05, 8.85)], settings: settings()))
        #expect(store.undoCount == 1)
        #expect(store.document.node(h1)?.parent == .node(t))
        #expect(near(store.document.worldTransform(of: h1)!.translation, P(-1.5, 0, 8.79), 1e-9))
        #expect(near(s1.point, P(-1.5, 0, 8.79), 1e-9))
        try store.undo()
        #expect(store.document == doc)
        try store.redo()
        _ = try #require(try drag(store, h2, through: [P(1.6, -0.1, 8.9)], settings: settings()))
        // The fixture hangs under the span too: the two hoists share its weight.
        _ = try #require(try drag(store, f, through: [P(0.1, 0.1, 8.45)], settings: settings()))
        let rigging = RiggingAnalysis(document: store.document, catalog: catalog)
        #expect(rigging.runs.count == 1 && rigging.runs[0].pointIDs.count == 2)
        // The sample span has no catalog weight, so the fixture is the whole load, split evenly.
        let spot = try #require(catalog.products.first { $0.shape == .movingHead })
        #expect(near(rigging.runs[0].attachedWeight, spot.weight, 1e-9))
        #expect(rigging.points.allSatisfy { near($0.continuousLoad, spot.weight / 2, 1e-6) && $0.status.severity != .red })
        // Dragged off: back to the top of the scene, where it was dropped.
        _ = try drag(store, h1, through: [P(-1.5, 0, 8.79), P(-1.5, -3, 8.79)], settings: settings())
        #expect(store.document.node(h1)?.parent == .scene)
    }

    @Test func fixturesInOrdinaryGroupsStayThere() throws {
        var (doc, layer) = makeEmptyDoc()
        let g = try doc.add(group("Floor", layer: layer))
        let f = try doc.add(fixture(layer: layer), under: g)
        #expect(TrussSnapper.settleCommand(for: f, snap: nil, in: doc) == nil)
        #expect(TrussSnapper.settleCommand(for: NodeID(), snap: nil, in: doc) == nil)
    }

    // MARK: Scale (F-10 stress rigs)

    @Test(arguments: [2_000, 10_000])
    func stressRigQueriesStayFast(objects: Int) throws {
        let doc = try StressDocuments.make(.trussHeavy, objects: objects)
        let clock = ContinuousClock()
        let fixtureID = try #require(doc.fixtures().first?.node.id)
        var index = TrussSnapIndex()
        let build = clock.measure {
            index = TrussSnapIndex(document: doc, catalog: catalog, excluding: Set(doc.subtreeIDs(of: fixtureID)))
        }
        #expect(index.count > objects / 3)
        // 1,000 samples sweeping across the grid at trim height, as a drag would.
        let s = TrussSnapSettings.headset(displayScale: 1.0 / 20)
        var snap: TrussSnapResult?
        var hits = 0
        let samples = 1_000
        let query = clock.measure {
            for i in 0..<samples {
                let p = P(-12 + 24 * Double(i) / Double(samples), -6 + 0.013 * Double(i % 997), 7.9)
                snap = TrussSnapper.snap(.point(p), in: index, mounting: .hung, fixtureWorld: .identity, settings: s, current: snap)
                if snap != nil { hits += 1 }
            }
        }
        #expect(hits > 0)
        let perSample = query / samples
        print("truss snap, trussHeavy \(objects): \(index.count) spans, index \(build), \(perSample) per sample (\(hits)/\(samples) snapped)")
        #expect(build < .seconds(2))
        #expect(perSample < .milliseconds(2))
    }
}
