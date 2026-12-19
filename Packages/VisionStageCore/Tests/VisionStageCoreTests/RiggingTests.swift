import Foundation
import simd
import Testing
@testable import VisionStageCore

private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { Swift.abs(a - b) <= tol }
private func near(_ a: [Double], _ b: [Double], _ tol: Double = 1e-6) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { near($0, $1, tol) }
}
private typealias PL = BeamStatics.PointLoad
private typealias UDL = BeamStatics.DistributedLoad

/// Hand-calculated beam cases (card P1-02). Each expected value is worked out in the comment.
@Suite("Beam statics")
struct BeamStaticsTests {
    @Test func simplySupportedLeverRule() {
        // L = 4, P = 100 at x = 1: R0 = 100·3/4 = 75, R1 = 100·1/4 = 25.
        // Plus w = 10 over the whole span: 40 total, 20 each. → 95, 45.
        let r = BeamStatics.solve(supports: [0, 4], points: [PL(position: 1, force: 100)],
                                  distributed: [UDL(start: 0, end: 4, intensity: 10)])
        #expect(r.kind == .simplySupported)
        #expect(near(r.reactions, [95, 45]))
        #expect(near(r.segmentReactions, [95, 45]))
        #expect(near(r.designReactions, [95, 45]))
        #expect(!r.hasUplift)
        // Supports given out of order keep the caller's order.
        let swapped = BeamStatics.solve(supports: [4, 0], points: [PL(position: 1, force: 100)], distributed: [])
        #expect(near(swapped.reactions, [25, 75]))
    }

    @Test func cantileverOverhang() {
        // Supports at 0 and 3, beam 0…4 with w = 5 (20 at x = 2): R1 = 20·2/3 = 13.333, R0 = 6.667.
        let a = BeamStatics.solve(supports: [0, 3], points: [], distributed: [UDL(start: 0, end: 4, intensity: 5)])
        let expectedA: [Double] = [20.0 / 3, 40.0 / 3]
        #expect(near(a.reactions, expectedA))
        // Add 30 at the tip (x = 4): R1 += 30·4/3 = 40, R0 −= 30·1/3 = 10 → −3.333 (uplift), 53.333.
        let b = BeamStatics.solve(supports: [0, 3], points: [PL(position: 4, force: 30)],
                                  distributed: [UDL(start: 0, end: 4, intensity: 5)])
        let expectedB: [Double] = [20.0 / 3 - 10, 40.0 / 3 + 40]
        #expect(near(b.reactions, expectedB))
        #expect(b.hasUplift)
        // The cut-at-supports model gives the same answer with two supports.
        #expect(near(b.segmentReactions, b.reactions))
        #expect(near(b.reactions.reduce(0, +), 50))
    }

    @Test func threePointContinuousUniformLoad() {
        // Two equal spans L = 3, w = 10 (wL = 30): continuous 3/8, 10/8, 3/8 wL = 11.25, 37.5, 11.25.
        // Cut at the supports: 15, 30, 15. Design = max: 15, 37.5, 15.
        let r = BeamStatics.solve(supports: [0, 3, 6], points: [], distributed: [UDL(start: 0, end: 6, intensity: 10)])
        #expect(r.kind == .continuous)
        #expect(near(r.reactions, [11.25, 37.5, 11.25]))
        #expect(near(r.segmentReactions, [15, 30, 15]))
        #expect(near(r.designReactions, [15, 37.5, 15]))
        // Support moment −wL²/8 = −11.25.
        #expect(near(r.supportMoments[1], -11.25))
    }

    @Test func threePointContinuousPointLoad() {
        // P at mid first span of two equal spans: 13/32 P, 22/32 P, −3/32 P (beam tables).
        let P = 320.0
        let r = BeamStatics.solve(supports: [0, 4, 8], points: [PL(position: 2, force: P)], distributed: [])
        #expect(near(r.reactions, [130, 220, -30]))
        #expect(r.hasUplift)
        #expect(near(r.segmentReactions, [160, 160, 0]))
        #expect(near(r.designReactions, [160, 220, 0]))
    }

    @Test func continuousWithOverhangs() {
        // Supports 1, 4, 7 on a beam 0…8, w = 10. End moments M0 = M2 = −10·1·0.5 = −5.
        // Three-moment: −5·3 + 2·M1·6 − 5·3 = −(2 · 10·3³/4) = −135 → M1 = −8.75.
        // R0 = 10 (overhang) + 15 + (−8.75 + 5)/3 = 23.75; R1 = 2·(15 + 1.25) = 32.5; R2 = 23.75.
        let r = BeamStatics.solve(supports: [1, 4, 7], points: [], distributed: [UDL(start: 0, end: 8, intensity: 10)])
        #expect(near(r.supportMoments, [-5, -8.75, -5]))
        #expect(near(r.reactions, [23.75, 32.5, 23.75]))
        #expect(near(r.reactions.reduce(0, +), 80))
        // Cut at the supports, each cantilever stays with its end bay: R0 = 10 + 5/3 + 15,
        // R1 = 15 + 15 − 2·5/3, R2 = R0 → 80/3 each.
        #expect(near(r.segmentReactions, [80.0 / 3, 80.0 / 3, 80.0 / 3]))
    }

    @Test func fourPointContinuousUniformLoad() {
        // Three equal spans L = 2, w = 5 (wL = 10): beam tables give 0.4, 1.1, 1.1, 0.4 wL.
        // Three-moment: 2·M1·4 + M2·2 = −2·(5·8/4) and symmetric → M1 = M2 = −wL²/10 = −2.
        let r = BeamStatics.solve(supports: [0, 2, 4, 6], points: [], distributed: [UDL(start: 0, end: 6, intensity: 5)])
        #expect(near(r.reactions, [4, 11, 11, 4]))
        #expect(near(r.supportMoments, [0, -2, -2, 0]))
        // Unequal: P = 100 at the middle of the second of three spans (2, 4, 2) — check against
        // Clapeyron by hand: 2·M1·6 + 4·M2 = −100·2·(16 − 4)/4 = −600, symmetric → M1 = M2 = −37.5.
        // R0 = 0 + (−37.5)/2 = −18.75 (uplift); R1 = 18.75 + 50 = 68.75.
        let u = BeamStatics.solve(supports: [0, 2, 6, 8], points: [PL(position: 4, force: 100)], distributed: [])
        #expect(near(u.supportMoments, [0, -37.5, -37.5, 0]))
        #expect(near(u.reactions, [-18.75, 68.75, 68.75, -18.75]))
    }

    @Test func manySupportsStayInEquilibrium() {
        let supports = [0.0, 2.5, 4, 7.25, 9]
        let points = [PL(position: 1, force: 40), PL(position: 3, force: 22), PL(position: 8.5, force: 61), PL(position: 9.6, force: 15)]
        let uniform = [UDL(start: -0.5, end: 10, intensity: 7.5), UDL(start: 3, end: 5, intensity: 12)]
        let r = BeamStatics.solve(supports: supports, points: points, distributed: uniform)
        let total = 40.0 + 22 + 61 + 15 + 10.5 * 7.5 + 24
        #expect(near(r.totalLoad, total))
        #expect(near(r.reactions.reduce(0, +), total))
        #expect(near(r.segmentReactions.reduce(0, +), total))
        // Moment equilibrium about x = 0.
        let applied = points.reduce(0) { $0 + $1.force * $1.position } + uniform.reduce(0) { $0 + $1.total * ($1.start + $1.end) / 2 }
        #expect(near(zip(supports, r.reactions).reduce(0) { $0 + $1.0 * $1.1 }, applied))
    }

    @Test func coincidentSupportsShareAndDegenerateCases() {
        // Two hoists at x = 0 share the left reaction of the lever rule.
        let r = BeamStatics.solve(supports: [0, 0.005, 4], points: [PL(position: 2, force: 100)], distributed: [])
        #expect(near(r.reactions, [25, 25, 50]))
        let none = BeamStatics.solve(supports: [], points: [PL(position: 1, force: 10)], distributed: [])
        #expect(none.kind == .unsupported && none.reactions.isEmpty)
        let one = BeamStatics.solve(supports: [1], points: [PL(position: 3, force: 10)], distributed: [])
        #expect(one.kind == .unstable && near(one.reactions, [10]))
        // A load exactly on a support goes straight to it.
        let on = BeamStatics.solve(supports: [0, 2, 4], points: [PL(position: 2, force: 50)], distributed: [])
        #expect(near(on.reactions, [0, 50, 0]))
    }
}

// MARK: - Documents

private let catalog = ProductCatalog.bundled
private let span3 = "prolyte-h30v-3-m"        // 16.5 kg, 3 m → 5.5 kg/m
private let hoist500 = "chainmaster-d8-500-kg" // WLL 500 kg (catalog text), 40 kg
private let spot = "robe-megapointe"           // 22 kg

private func place(_ id: String, _ name: String, at p: SIMD3<Double>, in doc: inout StageDocument, layer: LayerID,
                   under parent: NodeID? = nil, quantity: Int = 1) throws -> NodeID {
    let product = catalog.product(id: id)!
    var kind = product.makeNodeKind()
    if quantity > 1, case .parametric(var o) = kind { o.parameters["quantity"] = .int(quantity); kind = .parametric(o) }
    return try doc.add(StageNode(name: name, kind: kind, transform: StageTransform(translation: p), layerID: layer), under: parent)
}

/// Two 3 m spans end to end along X at 8 m (−3…3), with hoists as children at the run's ends.
private func twoSpanRun() throws -> (StageDocument, LayerID, [NodeID], [NodeID]) {
    var (doc, layer) = makeEmptyDoc()
    let a = try place(span3, "Front 1", at: SIMD3(-1.5, 0, 8), in: &doc, layer: layer)
    let b = try place(span3, "Front 2", at: SIMD3(1.5, 0, 8), in: &doc, layer: layer)
    // Children: local positions in the span's frame.
    let h1 = try place(hoist500, "Hoist SR", at: SIMD3(-1.5, 0, 0.3), in: &doc, layer: layer, under: a)
    let h2 = try place(hoist500, "Hoist SL", at: SIMD3(1.5, 0, 0.3), in: &doc, layer: layer, under: b)
    return (doc, layer, [a, b], [h1, h2])
}

@Suite("Rigging analysis")
struct RiggingAnalysisTests {
    @Test func joinedSpansFormOneRunAndShareLoad() throws {
        var (doc, layer, spans, hoists) = try twoSpanRun()
        // A 22 kg spot 1 m from the left end (x = −2): 22·5/6 left, 22·1/6 right; truss 33 kg split 16.5 each.
        _ = try place(spot, "Spot", at: SIMD3(-0.5, 0, -0.3), in: &doc, layer: layer, under: spans[0])
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.runs.count == 1)
        let run = r.runs[0]
        #expect(Set(run.spanIDs) == Set(spans))
        #expect(near(run.length, 6))
        #expect(near(run.trussWeight, 33))
        #expect(near(run.totalLoad, 55))
        #expect(run.kind == .simplySupported)
        let left = r.point(hoists[0])!, right = r.point(hoists[1])!
        #expect(near(left.continuousLoad, 16.5 + 22.0 * 5 / 6))
        #expect(near(right.continuousLoad, 16.5 + 22.0 / 6))
        #expect(near(left.workingLoadLimit ?? 0, 500))
        #expect(near(left.selfWeight, 40))
        #expect(near(left.anchorLoad, left.designLoad + 40))
        #expect(left.status == .ok && left.status.severity == .green)
        #expect(near(r.totalHungWeight, 55))
    }

    @Test func pointsAttachByPositionInPlan() throws {
        var (doc, layer) = makeEmptyDoc()
        _ = try place(span3, "Mid 1", at: SIMD3(-1.5, 2, 6), in: &doc, layer: layer)
        _ = try place(span3, "Mid 2", at: SIMD3(1.5, 2, 6), in: &doc, layer: layer)
        // Hoists in a separate group, above the run, 10 cm off its axis; a third in the middle.
        let g = try doc.add(group("Motors", layer: layer))
        let hs = try [-3.0, 0, 3].map { try place(hoist500, "H\($0)", at: SIMD3($0, 2.1, 7), in: &doc, layer: layer, under: g) }
        // One far away holds nothing.
        let idle = try place(hoist500, "Spare", at: SIMD3(0, 9, 7), in: &doc, layer: layer)
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.runs.count == 1 && r.runs[0].kind == .continuous)
        // 33 kg over two equal 3 m bays: 3/8, 10/8, 3/8 of 16.5.
        let third: Double = 16.5 * 3 / 8, middle: Double = 16.5 * 10 / 8
        let loads: [Double] = hs.map { r.point($0)!.continuousLoad }
        let design: [Double] = hs.map { r.point($0)!.designLoad }
        #expect(near(loads, [third, middle, third]))
        #expect(near(design, [8.25, middle, 8.25]))
        #expect(r.point(idle)?.runIndex == nil)
        #expect(r.issues.contains(.idlePoint(idle)))
        #expect(r.runs[0].bays.count == 2 && near(r.runs[0].longestBay, 3))
    }

    @Test func flagsUnsupportedUnstableAndOverloaded() throws {
        var (doc, layer) = makeEmptyDoc()
        _ = try place(span3, "Loose", at: SIMD3(0, 10, 5), in: &doc, layer: layer)
        let single = try place(span3, "Single", at: SIMD3(0, 20, 5), in: &doc, layer: layer)
        _ = try place(hoist500, "Only", at: SIMD3(0, 0, 0.3), in: &doc, layer: layer, under: single)
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.issues.contains(.unsupportedRun(0)))
        #expect(r.issues.contains(.unstableRun(1)))
        #expect(r.runs.allSatisfy { $0.status.severity == .red })

        var (heavy, heavyLayer, spans, hoists) = try twoSpanRun()
        // 12 K2 cabinets (56 kg each = 672 kg) at the middle of the run → 336 + 16.5 per hoist: near limit (≥ 80 %).
        _ = try place("l-acoustics-k2", "K2", at: SIMD3(1.5, 0, -0.3), in: &heavy, layer: heavyLayer, under: spans[0], quantity: 12)
        var r2 = RiggingAnalysis(document: heavy, catalog: catalog)
        #expect(near(r2.point(hoists[0])!.designLoad, 352.5))
        #expect(r2.point(hoists[0])!.status == .ok)   // 70 %
        _ = try place("l-acoustics-k2", "K2 b", at: SIMD3(1.5, 0, -0.6), in: &heavy, layer: heavyLayer, under: spans[0], quantity: 4)
        r2 = RiggingAnalysis(document: heavy, catalog: catalog)
        #expect(r2.point(hoists[0])!.status == .caution)   // (672 + 224)/2 + 16.5 = 464.5 → 93 %
        _ = try place("l-acoustics-k2", "K2 c", at: SIMD3(1.5, 0, -0.9), in: &heavy, layer: heavyLayer, under: spans[0], quantity: 4)
        r2 = RiggingAnalysis(document: heavy, catalog: catalog)
        #expect(r2.point(hoists[0])!.status == .overloaded)
        #expect(r2.issues.contains(.overloaded(hoists[0])))
        #expect(r2.worstSeverity == .red)
    }

    @Test func overridesRatingsAndMissingData() throws {
        var (doc, layer) = makeEmptyDoc()
        // A truss without a product (no weight) on two generic rigging points (no rating).
        let t = try doc.add(StageNode(name: "Generic truss", kind: .parametric(ParametricObject(typeID: .truss, parameters: ["length": .length(4)])),
                                      transform: StageTransform(translation: SIMD3(0, 0, 6)), layerID: layer))
        let p1 = try doc.add(StageNode(name: "Point A", kind: .parametric(ParametricObject(typeID: .support)),
                                       transform: StageTransform(translation: SIMD3(-2, 0, 0.3)), layerID: layer), under: t)
        let p2 = try doc.add(StageNode(name: "Point B", kind: .parametric(ParametricObject(typeID: .support)),
                                       transform: StageTransform(translation: SIMD3(2, 0, 0.3)), layerID: layer), under: t)
        var r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.runs[0].itemsWithoutWeight == [t])
        #expect(r.point(p1)!.workingLoadLimit == nil)
        #expect(r.point(p1)!.status == .incomplete)          // incomplete outranks no rating; amber either way
        #expect(r.point(p1)!.status.severity == .amber)
        #expect(r.issues.contains(.noRating(p1)))

        // Overrides: WLL 250 kg on A, cable allowance 2.5 kg/m and a 20 kg/m rating on the truss.
        try doc.updateNode(p1) { $0.foreignData[ProductionEstimate.Key.workingLoadLimit] = "250" }
        try doc.updateNode(t) {
            $0.foreignData[ProductionEstimate.Key.cableAllowance] = "2.5"
            $0.foreignData[ProductionEstimate.Key.allowableUniformLoad] = "20"
        }
        r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(near(r.point(p1)!.workingLoadLimit ?? 0, 250) && r.point(p1)!.workingLoadLimitIsOverride)
        #expect(near(r.point(p1)!.continuousLoad, 5))       // 2.5 kg/m × 4 m / 2
        #expect(r.runs[0].ratingCheck == .withinRating)
        _ = p2
    }

    @Test func directLoadsUnderAPoint() throws {
        var (doc, layer) = makeEmptyDoc()
        let h = try place(hoist500, "PA hoist", at: SIMD3(-8, 0, 12), in: &doc, layer: layer)
        let bump = try place("l-acoustics-k2-bump", "Bumper", at: SIMD3(0, 0, -0.5), in: &doc, layer: layer, under: h)
        _ = try place("l-acoustics-k2", "K2", at: SIMD3(0, 0, -1), in: &doc, layer: layer, under: bump, quantity: 6)
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        let p = r.point(h)!
        #expect(p.runIndex == nil)
        #expect(near(p.directLoad, 45 + 6 * 56))
        #expect(near(p.designLoad, 381))
        #expect(p.status == .ok)
    }

    @Test func runAnalysisMatchesBeamStaticsWithUplift() throws {
        var (doc, layer, spans, hoists) = try twoSpanRun()
        // Move the right hoist to the run's middle (a cantilever of 3 m) and hang 100 kg at the tip.
        try doc.updateNode(hoists[1]) { $0.transform = StageTransform(translation: SIMD3(-1.5, 0, 0.3)) }
        _ = try place(span3, "Weight carrier", at: .zero, in: &doc, layer: layer) // a separate, unsupported run
        let ballast = try doc.add(StageNode(name: "Ballast", kind: .parametric(ParametricObject(typeID: .product, catalogProductID: "l-acoustics-k2-bump")),
                                            transform: StageTransform(translation: SIMD3(1.5, 0, -0.3)), layerID: layer), under: spans[1])
        _ = ballast
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        let run = r.runs.first { $0.spanIDs.contains(spans[0]) }!
        // Supports at 0 and 3 along a 6 m run; 33 kg uniform (centroid 3) + 45 kg at 6:
        // R_left = 45·(3 − 6)/3 + 0 = −45 (the uniform load's centroid is on the right support) → uplift.
        #expect(near(r.point(hoists[0])!.continuousLoad, -45))
        #expect(near(r.point(hoists[1])!.continuousLoad, 33 + 90))
        #expect(run.hasUplift && run.status == .uplift)
        #expect(r.point(hoists[0])!.status == .uplift)
        #expect(run.longestCantilever == 3)
    }

    @Test func verticalSpansAreSkipped() throws {
        var (doc, layer) = makeEmptyDoc()
        let leg = StageTransform(translation: SIMD3(0, 0, 1.5), rotation: simd_quatd(angle: -.pi / 2, axis: SIMD3(0, 1, 0)))
        _ = try doc.add(StageNode(name: "Leg", kind: catalog.product(id: span3)!.makeNodeKind(), transform: leg, layerID: layer))
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.runs.isEmpty)
        #expect(r.issues == [.verticalSpansSkipped(count: 1)])
    }

    @Test func addEndPointsSupportsAnUnsupportedRun() throws {
        var (doc, layer) = makeEmptyDoc()
        _ = try place(span3, "A", at: SIMD3(-1.5, 0, 6), in: &doc, layer: layer)
        _ = try place(span3, "B", at: SIMD3(1.5, 0, 6), in: &doc, layer: layer)
        let before = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(before.runs[0].kind == .unsupported)
        let command = try #require(ProductionEdits.addEndPoints(to: before.runs[0], in: doc))
        _ = try command.apply(to: &doc)
        let after = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(after.runs[0].kind == .simplySupported)
        #expect(after.points.map(\.continuousLoad).allSatisfy { near($0, 16.5) })
        #expect(after.points.allSatisfy { $0.status == .noRating })
    }

    @Test func slingsAreLoadsNotPoints() throws {
        var (doc, layer, spans, hoists) = try twoSpanRun()
        let before = RiggingAnalysis(document: doc, catalog: catalog).point(hoists[0])!.designLoad
        // A 0.5 kg round sling at the hoist's position, as a child of the span.
        _ = try place("generique-elingue-ronde-2-m", "Sling", at: SIMD3(-1.5, 0, 0.1), in: &doc, layer: layer, under: spans[0])
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.points.count == 2)
        #expect(near(r.point(hoists[0])!.designLoad, before + 0.5))
    }

    @Test func flownItemsOutsideTheHierarchyAreCountedOrFlagged() throws {
        var (doc, layer, _, hoists) = try twoSpanRun()
        // A spot hung 30 cm under the run at x = 1.5, top level (an MVR import): on the run by position.
        _ = try place(spot, "Loose spot", at: SIMD3(1.5, 0, 7.7), in: &doc, layer: layer)
        var r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(near(r.runs[0].attachedWeight, 22))
        // 22 kg at 4.5 m of 6 m: 5.5 left, 16.5 right, on top of 16.5 each.
        #expect(near(r.point(hoists[0])!.continuousLoad, 22))
        #expect(near(r.point(hoists[1])!.continuousLoad, 33))
        #expect(r.issues.contains(.itemsAttachedByPosition(count: 1)))
        // A spot flown far from any truss: flagged, never silently dropped.
        let far = try place(spot, "Far spot", at: SIMD3(10, 10, 7), in: &doc, layer: layer)
        r = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(r.unriggedFlownItems == [far])
        #expect(r.issues.contains(.flownItemsNotRigged(count: 1)))
        #expect(r.worstSeverity == .amber)
    }

    @Test func largeTrussRigFormsRunsQuickly() throws {
        // 10,000-object truss stress rig: rows of eight 3 m spans end to end, a hoist on every
        // other span (children of the spans).
        let doc = try StressDocuments.make(.trussHeavy, objects: 10_000)
        let start = Date()
        let r = RiggingAnalysis(document: doc, catalog: catalog)
        let seconds = Date().timeIntervalSince(start)
        let spans = r.runs.reduce(0) { $0 + $1.spanIDs.count }
        #expect(spans > 1000)
        #expect(r.runs.count < spans / 4)        // spans join into rows
        #expect(r.points.count > 500)
        #expect(seconds < 20, "analysis took \(seconds) s")
        // Every supported run is in equilibrium.
        for run in r.runs where run.kind == .simplySupported || run.kind == .continuous {
            let held = run.pointIDs.reduce(0.0) { $0 + r.point($1)!.continuousLoad }
            #expect(abs(held - run.totalLoad) < 1e-6 * max(1, run.totalLoad))
        }
    }

    @Test func disclaimerTextSaysItIsAnEstimate() {
        #expect(ProductionEstimate.rigging.contains("Estimate — not a structural calculation"))
        #expect(ProductionEstimate.rigging.contains("qualified rigger/engineer"))
        #expect(ProductionEstimate.power.hasPrefix("Estimate"))
    }
}
