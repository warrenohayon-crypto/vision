import Foundation
import simd
import Testing
@testable import VisionStageCore

// FIX-A regressions for review-01: values from a damaged file (huge or non-finite numbers, very
// deep nesting, Int.max footprints) used to trap the plan, the patch report or validation.

@Suite("Poisoned values (review-01)")
struct PoisonedValueTests {
    static let extremes: [Double] = [.nan, .infinity, -.infinity, 1.7e308, -1.7e308, 1e200, 1e17, -1e19, 0, 4.9e-324]

    // MARK: Curve math never traps

    @Test func sweepOfHugeOrNonFiniteAnglesStaysInRange() {
        for s in Self.extremes {
            for e in Self.extremes {
                let sweep = Curve2D.sweepDegrees(start: s, end: e)
                #expect(sweep > 0 && sweep <= 360, "sweep(\(s), \(e)) = \(sweep)")
            }
        }
        // Ordinary angles keep their exact sweep.
        #expect(Curve2D.sweepDegrees(start: 350, end: 10) == 20)
        #expect(Curve2D.sweepDegrees(start: 0, end: 360) == 360)
        #expect(Curve2D.sweepDegrees(start: 90, end: 45) == 315)
    }

    @Test func flatteningExtremeCurvesNeverTraps() {
        let p = SIMD2<Double>(1, 2)
        for x in Self.extremes {
            let curves: [Curve2D] = [
                .arc(center: .zero, radius: 1, startAngle: -x, endAngle: x),
                .arc(center: .zero, radius: x, startAngle: 0, endAngle: 90),
                .arc(center: SIMD2(x, x), radius: 1, startAngle: 0, endAngle: 90),
                .circle(center: .zero, radius: x),
                .line(start: SIMD2(x, 0), end: p),
                .polyline(points: [SIMD2(x, -x), p, .zero], isClosed: true),
                .cubicBezier(points: [.zero, SIMD2(x, x), SIMD2(-x, x), p], isClosed: false),
            ]
            for curve in curves {
                for tolerance in [0.002, .nan, 0, -1, .infinity] {
                    let points = curve.flattened(tolerance: tolerance)
                    #expect(points.count <= 70_000)
                }
                _ = curve.bounds
                _ = curve.isClosed
                for h in curve.handles { _ = curve.point(at: h) }
            }
        }
    }

    // MARK: The plan of a poisoned in-memory document

    /// A document whose nodes hold every kind of poisoned value, built in memory (not through the
    /// reader), so the plan's own arithmetic is what is tested.
    static func poisonedDocument() throws -> StageDocument {
        var (doc, layer) = makeEmptyDoc()
        doc.layers[0].elevation = 1.7e308
        var curves: [Curve2D] = [.arc(center: .zero, radius: 1, startAngle: -1.7e308, endAngle: 1.7e308)]
        for x in [1e308, -1e308, 1e200, Double.nan, .infinity] {
            curves += [.arc(center: SIMD2(x, -x), radius: x, startAngle: 0, endAngle: x),
                       .circle(center: SIMD2(-x, x), radius: x),
                       .polyline(points: [SIMD2(x, x), SIMD2(-x, -x)], isClosed: false),
                       .cubicBezier(points: [SIMD2(x, 0), SIMD2(-x, x), SIMD2(x, -x), SIMD2(0, x)], isClosed: false),
                       .line(start: SIMD2(-x, -x), end: SIMD2(x, x))]
        }
        var big = matrix_identity_double4x4
        big.columns.0.x = 1e308; big.columns.1.y = 1e308; big.columns.2.z = 1e308
        big.columns.3 = SIMD4(1e308, -1e308, 1e308, 1)
        try doc.insert(StageNode(name: "Arc", kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves))), layerID: layer))
        try doc.insert(StageNode(name: "Huge", kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves, fillColor: .gray))),
                                 transform: StageTransform(big), layerID: layer))
        var nan = matrix_identity_double4x4
        nan.columns.3 = SIMD4(.nan, 0, .infinity, 1)
        try doc.insert(StageNode(name: "Text", kind: .annotation(Annotation(text: "x", textHeight: .nan, leader: [SIMD3(1e308, 0, 0)])),
                                 transform: StageTransform(nan), layerID: layer))
        return doc
    }

    @Test(.timeLimit(.minutes(1))) func planOfAPoisonedDocumentDoesNotTrap() throws {
        let doc = try Self.poisonedDocument()
        for projection in [PlanProjection.top, .front, .side] {
            let list = PlanDisplayList.build(doc, projection: projection)
            _ = list.bounds
        }
        _ = doc.validate()
        _ = doc.worldTransforms()
    }

    // MARK: The sanitiser

    @Test func sanitizerLeavesSoundDocumentsUntouched() throws {
        for original in [try SampleDocuments.demoRig(), try SampleDocuments.festivalDemo(), try SampleDocuments.showcaseDemo()] {
            var doc = original
            #expect(doc.sanitizeNumbers().isEmpty)
            #expect(doc == original)
        }
    }

    @Test func sanitizerRepairsEveryPoisonedValue() throws {
        var doc = try Self.poisonedDocument()
        var parametric = ParametricObject(typeID: .deck)
        parametric.parameters = ["width": .length(1e308), "depth": .length(.nan), "height": .length(1), "legs": .int(.max)]
        try doc.insert(StageNode(name: "Deck", kind: .parametric(parametric), layerID: doc.layers[0].id))
        let repairs = doc.sanitizeNumbers()
        #expect(repairs.contains(.layerElevation(doc.layers[0].id)))
        #expect(repairs.contains { if case .nodeTransform = $0 { true } else { false } })
        #expect(repairs.contains { if case .curves(_, let n) = $0 { n > 0 } else { false } })
        #expect(repairs.contains { if case .annotation = $0 { true } else { false } })
        #expect(repairs.contains { if case .parameters(_, let names) = $0 { names == ["depth", "legs", "width"] } else { false } })
        // Everything left is within the limits, so a second pass finds nothing.
        #expect(doc.sanitizeNumbers().isEmpty)
        for node in doc.nodes { #expect(StageDocument.numberRepairs(for: node).isEmpty) }
        // The huge arc's angles were finite, so it stays (reduced); only out-of-range curves go.
        let arc = doc.nodes.first { $0.name == "Arc" }?.kind.geometry?.curves?.curves.first
        if case let .arc(_, r, s, e)? = arc { #expect(r == 1 && abs(s) < 360 && abs(e) < 360) } else { Issue.record("arc removed") }
        #expect(doc.nodes.first { $0.name == "Deck" }?.kind.parametric?.parameters["height"] == .length(1))
    }

    /// A poisoned document saved by an older build (the writer stores NaN as "nan") opens with
    /// problems instead of trapping, and its plan builds.
    @Test func readerRepairsAPoisonedFileAndReportsIt() throws {
        let doc = try Self.poisonedDocument()
        let contents = try VStageWriter().fileContents(of: VStagePackage(document: doc))
        let read = try VStageReader().read(contents)
        let repaired = read.problems.filter { if case .repaired = $0 { true } else { false } }
        #expect(repaired.count >= 4)
        for node in read.document.nodes { #expect(StageDocument.numberRepairs(for: node).isEmpty) }
        _ = PlanDisplayList.build(read.document, projection: .top)
        // A clean file reports nothing new.
        let clean = try VStageReader().read(VStageWriter().fileContents(of: VStagePackage(document: try SampleDocuments.showcaseDemo())))
        #expect(!clean.problems.contains { if case .repaired = $0 { true } else { false } })
    }

    // MARK: Deep nesting

    /// A chain of `depth` nested groups, each 1 mm along X from its parent. Built as JSON and
    /// decoded: inserting under a deep parent walks up the chain, so building it with `add`
    /// would be quadratic.
    static func chain(depth: Int) throws -> (StageDocument, [NodeID]) {
        var (doc, layer) = makeEmptyDoc()
        let template = StageNode(name: "N", kind: .group, transform: StageTransform(translation: SIMD3(0.001, 0, 0)), layerID: layer)
        try doc.insert(template)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any])
        let nodeObject = try #require((object["nodes"] as? [[String: Any]])?.first)
        let ids = (0..<depth).map { _ in NodeID() }
        object["nodes"] = ids.indices.map { i -> [String: Any] in
            var n = nodeObject
            n["id"] = ids[i].uuidString
            n["name"] = "N\(i)"
            n["parent"] = i == 0 ? ["type": "scene"] : ["type": "node", "id": ids[i - 1].uuidString]
            n["childIDs"] = i + 1 < depth ? [ids[i + 1].uuidString] : []
            return n
        }
        object["sceneRootIDs"] = [ids[0].uuidString]
        let data = try JSONSerialization.data(withJSONObject: object)
        return (try JSONDecoder().decode(StageDocument.self, from: data), ids)
    }

    /// Runs `body` on a thread with a small stack (like a background task's), so recursion that
    /// survives the main thread's 8 MB still fails here.
    static func onSmallStack(_ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { body(); done.signal() }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
    }

    @Test(.timeLimit(.minutes(2))) func validateWalksVeryDeepNestingIteratively() throws {
        let (doc, _) = try Self.chain(depth: 100_000)
        nonisolated(unsafe) var issues: [ValidationIssue] = [.missingNoneClass]
        Self.onSmallStack { issues = doc.validate() }
        #expect(issues.isEmpty)
    }

    @Test(.timeLimit(.minutes(2))) func readerFlattensNestingDeeperThanTheLimit() throws {
        let (doc, ids) = try Self.chain(depth: 3_000)
        let before = try #require(doc.worldTransform(of: ids.last!))
        let read = try VStageReader().read(VStageWriter().fileContents(of: VStagePackage(document: doc)))
        let flattened = read.document
        #expect(read.problems.contains { if case .repaired(.nestingTooDeep(_, let moved)) = $0 { moved == 3_000 - ModelLimits.maxNestingDepth - 1 } else { false } })
        #expect(flattened.validate().isEmpty)
        // No node deeper than the limit + 1, and every node keeps its world placement.
        var depth = 0
        var current: NodeParent = flattened.node(ids.last!)!.parent
        while case .node(let p) = current { depth += 1; current = flattened.node(p)!.parent }
        #expect(depth <= ModelLimits.maxNestingDepth)
        let after = try #require(flattened.worldTransform(of: ids.last!))
        #expect(simd_distance(after.translation, before.translation) < 1e-9)
        #expect(flattened.nodeCount == doc.nodeCount)
        nonisolated(unsafe) var built = false
        Self.onSmallStack { _ = PlanDisplayList.build(flattened, projection: .top); built = true }
        #expect(built)
    }

    // MARK: Patch report

    @Test func patchReportSurvivesAnIntMaxFootprint() throws {
        var (doc, layer) = makeEmptyDoc()
        let type = GDTFFixtureType(name: "Spot", manufacturer: "Generic", fileName: "spot.gdtf",
                                   modes: [GDTFFixtureType.Mode(name: "Standard", footprint: .max)])
        doc.fixtureTypes.upsert(type)
        for i in 0..<3 {
            let f = FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Standard",
                                patch: DMXPatch(addresses: [DMXAddress(universe: 1, address: 512 - i)]))
            try doc.insert(StageNode(name: "Spot \(i)", kind: .fixture(f), layerID: layer))
        }
        let report = doc.patchReport()
        #expect(report.issues.contains { if case .exceedsUniverse(_, _, 512, .max) = $0 { true } else { false } })
        #expect(report.issues.contains { if case .overlap = $0 { true } else { false } })
    }
}
