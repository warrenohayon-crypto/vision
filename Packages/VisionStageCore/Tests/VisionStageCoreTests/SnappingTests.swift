import Foundation
import simd
import Testing
@testable import VisionStageCore

private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tol: Double = 1e-9) -> Bool { simd_distance(a, b) <= tol }
private func P(_ x: Double, _ y: Double, _ z: Double = 0) -> SIMD3<Double> { SIMD3(x, y, z) }
private func noNaN(_ cs: [SnapCandidate]) -> Bool {
    cs.allSatisfy { $0.point.x.isFinite && $0.point.y.isFinite && $0.point.z.isFinite && $0.distance.isFinite }
}
private func only(_ kind: SnapKind, tolerance: Double = 0.1) -> SnapSettings {
    SnapSettings(enabledKinds: [kind], tolerance: tolerance)
}

@Suite("Snapping")
struct SnappingTests {
    // MARK: Grid

    @Test func gridSnapsToNearestNode() {
        let s = SnapSettings(enabledKinds: [.grid], tolerance: 0.5, grid: SnapGrid(spacing: 0.5))
        let c = SnapEngine.candidates(for: .point(P(1.2, -0.7, 0)), in: [], settings: s)
        #expect(c.count == 1)
        #expect(c[0].kind == .grid)
        #expect(near(c[0].point, P(1.0, -0.5, 0)))
        #expect(Swift.abs(c[0].distance - simd_distance(P(1.2, -0.7, 0), P(1, -0.5, 0))) < 1e-12)
    }

    @Test func gridHandlesOffsetsAndTolerance() {
        let grid = SnapGrid(origin: P(0.1, 0.1, 1), uAxis: P(1, 0, 0), vAxis: P(0, 1, 0), spacing: SIMD2(1, 2))
        let s = SnapSettings(enabledKinds: [.grid], tolerance: 0.3, grid: grid)
        let hit = SnapEngine.candidates(for: .point(P(-0.95, 2.0, 1)), in: [], settings: s)
        #expect(hit.first.map { near($0.point, P(-0.9, 2.1, 1)) } == true)
        // A point above the plane measures the full 3D distance, so it falls outside tolerance.
        #expect(SnapEngine.candidates(for: .point(P(-0.9, 2.1, 2)), in: [], settings: s).isEmpty)
    }

    @Test func gridWithInvalidSpacingGivesNothing() {
        for spacing in [0.0, -1.0, .nan, .infinity] {
            let s = SnapSettings(enabledKinds: [.grid], tolerance: 10, grid: SnapGrid(spacing: spacing))
            #expect(SnapEngine.candidates(for: .point(P(1, 1, 0)), in: [], settings: s).isEmpty)
        }
    }

    @Test func gridWithRayProbeUsesThePlaneHit() {
        let s = SnapSettings(enabledKinds: [.grid], tolerance: 0.2, grid: SnapGrid(spacing: 1))
        // Looking down from 2 m above (2.9, 4.1).
        let c = SnapEngine.candidates(for: .ray(origin: P(2.9, 4.1, 2), direction: P(0, 0, -1)), in: [], settings: s)
        #expect(c.first.map { near($0.point, P(3, 4, 0)) } == true)
        // Ray parallel to the plane, or pointing away from it: no grid point.
        #expect(SnapEngine.candidates(for: .ray(origin: P(0, 0, 2), direction: P(1, 0, 0)), in: [], settings: s).isEmpty)
        #expect(SnapEngine.candidates(for: .ray(origin: P(0, 0, 2), direction: P(0, 0, 1)), in: [], settings: s).isEmpty)
    }

    // MARK: Endpoint, midpoint, centre

    @Test func endpoints() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0)), .segment(P(2, 0), P(2, 3))]
        let c = SnapEngine.candidates(for: .point(P(2.03, 0.02)), in: prims, settings: only(.endpoint))
        #expect(c.count == 1) // shared corner merged
        #expect(c[0].kind == .endpoint && near(c[0].point, P(2, 0)))
        #expect(c[0].sources == [0, 1])
    }

    @Test func endpointsOfArcsCurvesTrianglesAndMarkers() {
        let arc = SnapArc(center: .zero, normal: P(0, 0, 1), radius: 1, startDirection: P(1, 0, 0), sweep: .pi / 2)
        let prims: [SnapPrimitive] = [.arc(arc), SnapPrimitive(.curve([P(5, 0), P(6, 1), P(7, 0)])),
                                      .triangle(P(10, 0), P(11, 0), P(10, 1)), .marker(P(20, 0)),
                                      .arc(.circle(center: P(30, 0), radius: 1))]
        func hit(_ p: SIMD3<Double>) -> SIMD3<Double>? {
            SnapEngine.bestCandidate(for: .point(p), in: prims, settings: only(.endpoint))?.point
        }
        #expect(hit(P(0, 1.01)).map { near($0, P(0, 1)) } == true) // arc end at 90°
        #expect(hit(P(7, 0.05)).map { near($0, P(7, 0)) } == true)
        #expect(hit(P(6, 1)) == nil) // inner curve vertex is not a snap point
        #expect(hit(P(11, 0.01)).map { near($0, P(11, 0)) } == true)
        #expect(hit(P(20, 0.05)).map { near($0, P(20, 0)) } == true)
        #expect(hit(P(31, 0)) == nil) // full circles have no ends
    }

    @Test func midpoints() {
        let arc = SnapArc(center: .zero, normal: P(0, 0, 1), radius: 2, startDirection: P(1, 0, 0), sweep: .pi)
        let prims: [SnapPrimitive] = [.segment(P(0, 0, 1), P(4, 2, 1)), .arc(arc), .segment(P(9, 9), P(9, 9))]
        #expect(SnapEngine.bestCandidate(for: .point(P(2, 1.05, 1)), in: prims, settings: only(.midpoint)).map { near($0.point, P(2, 1, 1)) } == true)
        #expect(SnapEngine.bestCandidate(for: .point(P(0, 2.02)), in: prims, settings: only(.midpoint)).map { near($0.point, P(0, 2)) } == true)
        // A zero-length segment has no midpoint.
        #expect(SnapEngine.bestCandidate(for: .point(P(9, 9)), in: prims, settings: only(.midpoint)) == nil)
    }

    @Test func centres() {
        let prims: [SnapPrimitive] = [.arc(.circle(center: P(1, 1, 0.5), radius: 0.3)), .marker(P(5, 5), kind: .center)]
        let c = SnapEngine.candidates(for: .point(P(1.02, 1, 0.5)), in: prims, settings: only(.center))
        #expect(c.count == 1 && c[0].kind == .center && near(c[0].point, P(1, 1, 0.5)))
        #expect(SnapEngine.bestCandidate(for: .point(P(5, 5.05)), in: prims, settings: only(.center))?.kind == .center)
        // A centre marker is not an endpoint.
        #expect(SnapEngine.bestCandidate(for: .point(P(5, 5.05)), in: prims, settings: only(.endpoint)) == nil)
    }

    // MARK: Intersections

    @Test func segmentSegmentIntersection() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2, 2)), .segment(P(0, 2), P(2, 0))]
        let c = SnapEngine.candidates(for: .point(P(1.03, 0.98)), in: prims, settings: only(.intersection))
        #expect(c.count == 1)
        #expect(near(c[0].point, P(1, 1)) && c[0].sources == [0, 1])
    }

    @Test func skewParallelAndCollinearSegmentsDoNotIntersect() {
        let skew: [SnapPrimitive] = [.segment(P(0, 0, 0), P(2, 2, 0)), .segment(P(0, 2, 0.5), P(2, 0, 0.5))]
        #expect(SnapEngine.candidates(for: .point(P(1, 1, 0.25)), in: skew, settings: only(.intersection, tolerance: 1)).isEmpty)
        let parallel: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0)), .segment(P(0, 0.5), P(2, 0.5))]
        #expect(SnapEngine.candidates(for: .point(P(1, 0.25)), in: parallel, settings: only(.intersection, tolerance: 1)).isEmpty)
        let collinear: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0)), .segment(P(1, 0), P(3, 0))]
        let c = SnapEngine.candidates(for: .point(P(1.5, 0)), in: collinear, settings: only(.intersection, tolerance: 1))
        #expect(c.isEmpty && noNaN(c))
        let degenerate: [SnapPrimitive] = [.segment(P(1, 1), P(1, 1)), .segment(P(0, 0), P(2, 2))]
        #expect(noNaN(SnapEngine.candidates(for: .point(P(1, 1)), in: degenerate, settings: only(.intersection, tolerance: 1))))
    }

    @Test func cornersAreEndpointsNotIntersections() {
        // A polyline corner and a shared mesh vertex: endpoint only.
        let polyline = SnapPrimitive.primitives(for: .polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1)], isClosed: false))
        let c = SnapEngine.candidates(for: .point(P(1.01, 0.01)), in: polyline, settings: SnapSettings(tolerance: 0.1))
        #expect(c.map(\.kind) == [.endpoint])
        // A T-junction (end of one, middle of the other) is still an intersection.
        let tee: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0)), .segment(P(1, 0), P(1, 1))]
        let t = SnapEngine.candidates(for: .point(P(1.01, 0.01)), in: tee, settings: only(.intersection))
        #expect(t.count == 1 && near(t[0].point, P(1, 0)))
        // Arcs meeting end to end.
        let a1 = SnapArc(center: .zero, normal: P(0, 0, 1), radius: 1, startDirection: P(1, 0, 0), sweep: .pi / 2)
        let a2 = SnapArc(center: P(0, 2), normal: P(0, 0, 1), radius: 1, startDirection: P(0, -1, 0), sweep: .pi / 2)
        #expect(SnapEngine.candidates(for: .point(P(0, 1)), in: [.arc(a1), .arc(a2)], settings: only(.intersection)).isEmpty)
    }

    @Test func segmentsThatDoNotReachEachOtherDoNotIntersect() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(1, 0)), .segment(P(2, -1), P(2, 1))]
        #expect(SnapEngine.candidates(for: .point(P(2, 0)), in: prims, settings: only(.intersection, tolerance: 1)).isEmpty)
    }

    @Test func segmentArcIntersection() {
        let circle = SnapArc.circle(center: .zero, radius: 1)
        let prims: [SnapPrimitive] = [.arc(circle), .segment(P(-2, 0), P(2, 0))]
        let c = SnapEngine.candidates(for: .point(P(0.98, 0.02)), in: prims, settings: only(.intersection))
        #expect(c.count == 1 && near(c[0].point, P(1, 0)))
        // Only the part of an arc that exists counts: a quarter arc from 90° to 180° misses +X.
        let quarter = SnapArc(center: .zero, normal: P(0, 0, 1), radius: 1, startDirection: P(0, 1, 0), sweep: .pi / 2)
        #expect(SnapEngine.candidates(for: .point(P(1, 0)), in: [.arc(quarter), .segment(P(-2, 0), P(2, 0))],
                                      settings: only(.intersection, tolerance: 0.5)).isEmpty)
        let left = SnapEngine.candidates(for: .point(P(-1, 0)), in: [.arc(quarter), .segment(P(-2, 0), P(2, 0))],
                                         settings: only(.intersection, tolerance: 0.5))
        #expect(left.count == 1 && near(left[0].point, P(-1, 0)))
        // A tangent line touches once.
        let tangent = SnapEngine.candidates(for: .point(P(0, 1)), in: [.arc(circle), .segment(P(-2, 1), P(2, 1))],
                                            settings: only(.intersection))
        #expect(tangent.count == 1 && near(tangent[0].point, P(0, 1), 1e-6))
        // A vertical segment piercing the circle's plane on the circle.
        let pierce = SnapEngine.candidates(for: .point(P(0, -1, 0)), in: [.arc(circle), .segment(P(0, -1, -1), P(0, -1, 1))],
                                           settings: only(.intersection))
        #expect(pierce.count == 1 && near(pierce[0].point, P(0, -1, 0)))
    }

    @Test func arcArcIntersectionIncludingWrapThroughZero() {
        let a = SnapArc.circle(center: P(0, 0), radius: 1)
        let b = SnapArc.circle(center: P(1, 0), radius: 1)
        let c = SnapEngine.candidates(for: .point(P(0.5, 0.85)), in: [.arc(a), .arc(b)], settings: only(.intersection))
        #expect(c.count == 1 && near(c[0].point, P(0.5, 3.0.squareRoot() / 2)))
        // An arc from 300° through 0° to 60° contains both crossings with a circle at (2,0) r=√3.
        let wrap = SnapArc(center: .zero, normal: P(0, 0, 1), radius: 1,
                           startDirection: P(cos(-.pi / 3), sin(-.pi / 3), 0), sweep: 2 * .pi / 3)
        let other = SnapArc.circle(center: P(2, 0), radius: 3.0.squareRoot())
        let both = SnapEngine.candidates(for: .point(P(0.5, 0)), in: [.arc(wrap), .arc(other)], settings: only(.intersection, tolerance: 1))
        #expect(both.count == 2)
        // Concentric and non-coplanar arcs: none.
        #expect(SnapEngine.candidates(for: .point(.zero), in: [.arc(a), .arc(.circle(center: .zero, radius: 2))],
                                      settings: only(.intersection, tolerance: 5)).isEmpty)
        #expect(SnapEngine.candidates(for: .point(P(0.5, 0.85)), in: [.arc(a), .arc(.circle(center: P(1, 0, 0.5), radius: 1))],
                                      settings: only(.intersection, tolerance: 5)).isEmpty)
    }

    @Test func curveIntersectsSegment() {
        let curve = SnapPrimitive(.curve([P(0, 0), P(1, 1), P(2, 0)]))
        let c = SnapEngine.candidates(for: .point(P(1.5, 0.5)), in: [curve, .segment(P(0, 0.5), P(3, 0.5))], settings: only(.intersection))
        #expect(c.count == 1 && near(c[0].point, P(1.5, 0.5)))
    }

    // MARK: Face

    @Test func faceClosestPointForPointProbe() {
        let prims: [SnapPrimitive] = [.triangle(P(0, 0), P(2, 0), P(0, 2)), .triangle(P(0, 0, 1), P(2, 0, 1), P(0, 2, 1))]
        let c = SnapEngine.candidates(for: .point(P(0.5, 0.5, 0.03)), in: prims, settings: only(.face))
        #expect(c.count == 1)
        #expect(c[0].kind == .face && near(c[0].point, P(0.5, 0.5, 0)) && c[0].sources == [0])
        #expect(c[0].normal.map { near($0, P(0, 0, 1)) } == true) // facing the probe
        // Outside the triangle the closest point is on its edge.
        let edge = SnapEngine.bestCandidate(for: .point(P(1.5, 1.5, 0)), in: prims, settings: only(.face, tolerance: 1))
        #expect(edge.map { near($0.point, P(1, 1, 0)) } == true)
    }

    @Test func faceFirstHitForRayProbe() {
        let lower = SnapPrimitive.triangle(P(-1, -1, 0), P(1, -1, 0), P(0, 1, 0))
        let upper = SnapPrimitive.triangle(P(-1, -1, 1), P(1, -1, 1), P(0, 1, 1))
        let s = SnapSettings(enabledKinds: [.face], tolerance: 0.01)
        let c = SnapEngine.candidates(for: .ray(origin: P(0, 0, 5), direction: P(0, 0, -2)), in: [lower, upper], settings: s)
        #expect(c.count == 1 && c[0].sources == [1] && near(c[0].point, P(0, 0, 1)))
        #expect(c[0].distance < 1e-12)
        #expect(c[0].normal.map { near($0, P(0, 0, 1)) } == true) // facing back to the viewer
        // A ray that misses, and a degenerate triangle.
        #expect(SnapEngine.candidates(for: .ray(origin: P(5, 5, 5), direction: P(0, 0, -1)), in: [lower], settings: s).isEmpty)
        #expect(SnapEngine.candidates(for: .point(.zero), in: [.triangle(.zero, P(1, 0), P(2, 0))], settings: s).isEmpty)
    }

    // MARK: Distance along a line

    @Test func alongLineFromBothEnds() {
        var s = only(.alongLine, tolerance: 0.2)
        s.alongLineStep = 0.5
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2.2, 0))]
        // Near 1.0 from the start.
        let a = SnapEngine.candidates(for: .point(P(0.95, 0.05)), in: prims, settings: s)
        #expect(a.contains { near($0.point, P(1.0, 0)) && $0.distanceAlong == 1.0 })
        // Near the end, multiples are measured back from the end: 2.2 − 0.5 = 1.7.
        let b = SnapEngine.candidates(for: .point(P(1.72, 0)), in: prims, settings: s)
        #expect(b.first.map { near($0.point, P(1.7, 0)) } == true)
        // The ends themselves belong to the endpoint snap.
        #expect(SnapEngine.candidates(for: .point(P(0.01, 0)), in: prims, settings: s).allSatisfy { !near($0.point, P(0, 0)) })
    }

    @Test func alongLineDisabledOrDegenerate() {
        var s = only(.alongLine, tolerance: 1)
        #expect(SnapEngine.candidates(for: .point(P(1, 0)), in: [.segment(P(0, 0), P(2, 0))], settings: s).isEmpty) // no step
        s.alongLineStep = 0
        #expect(SnapEngine.candidates(for: .point(P(1, 0)), in: [.segment(P(0, 0), P(2, 0))], settings: s).isEmpty)
        s.alongLineStep = 0.5
        #expect(SnapEngine.candidates(for: .point(P(1, 0)), in: [.segment(P(1, 0), P(1, 0))], settings: s).isEmpty)
    }

    @Test func alongLineWithRayProbe() {
        var s = SnapSettings(enabledKinds: [.alongLine], tolerance: 0.1)
        s.alongLineStep = 1
        let c = SnapEngine.candidates(for: .ray(origin: P(2.04, 5, 3), direction: P(0, -5, -3)), in: [.segment(P(0, 0), P(10, 0))], settings: s)
        #expect(c.first.map { near($0.point, P(2, 0)) } == true)
    }

    // MARK: Ranking and devices

    @Test func rankingByDistanceAndByPriority() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(1, 0))]
        let grid = SnapGrid(spacing: 0.25)
        var s = SnapSettings(tolerance: 0.05, grid: grid, ranking: .distance)
        s.enabledKinds = [.endpoint, .grid]
        // Grid node (1.0, 0) coincides with the endpoint; put the probe nearer another grid node.
        let probe = SnapProbe.point(P(1.04, 0, 0))
        let byDistance = SnapEngine.candidates(for: probe, in: prims, settings: s)
        // Same distance: endpoint wins the tie by priority.
        #expect(byDistance.map(\.kind) == [.endpoint, .grid])
        // A nearer grid node beats a farther endpoint by distance, but not by priority.
        let prims2: [SnapPrimitive] = [.segment(P(0, 0), P(1.03, 0))]
        let probe2 = SnapProbe.point(P(1.0, 0.01, 0))
        #expect(SnapEngine.candidates(for: probe2, in: prims2, settings: s).first?.kind == .grid)
        s.ranking = .priorityThenDistance
        #expect(SnapEngine.candidates(for: probe2, in: prims2, settings: s).first?.kind == .endpoint)
        // Custom priority.
        s.priority = [.grid, .endpoint]
        #expect(SnapEngine.candidates(for: probe2, in: prims2, settings: s).first?.kind == .grid)
    }

    @Test func toleranceDiffersPerDevice() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0))]
        let probe = SnapProbe.point(P(2.03, 0, 0))
        #expect(SnapEngine.bestCandidate(for: probe, in: prims, settings: .coarse)?.kind == .endpoint)
        #expect(SnapEngine.bestCandidate(for: probe, in: prims, settings: .precise(tolerance: 0.005)) == nil)
    }

    @Test func angularToleranceForGazeRays() {
        let prims: [SnapPrimitive] = [.marker(P(0, 10, 0)), .marker(P(0, 1, 0))]
        let s = SnapSettings.coarse // 2°
        // 0.2 m off at 10 m is ~1.15°: accepted by angle even though it is beyond 5 cm.
        let far = SnapEngine.candidates(for: .ray(origin: .zero, direction: P(0.02, 1, 0)), in: prims, settings: s)
        #expect(far.contains { near($0.point, P(0, 10, 0)) })
        let hit = far.first { near($0.point, P(0, 10, 0)) }!
        #expect(hit.angularDistance! < 2 * .pi / 180 && hit.distance > 0.05)
        // Without an angular tolerance the same ray is judged by metres.
        var metric = s
        metric.angularTolerance = nil
        let farMetric = SnapEngine.candidates(for: .ray(origin: .zero, direction: P(0.02, 1, 0)), in: prims, settings: metric)
        #expect(!farMetric.contains { near($0.point, P(0, 10, 0)) })
        // Points behind the viewer are never within a small angle.
        #expect(SnapEngine.candidates(for: .ray(origin: .zero, direction: P(0, -1, 0)), in: prims, settings: s).isEmpty)
    }

    @Test func combinedCandidatesAreRankedAndCapped() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0)), .segment(P(1, -1), P(1, 1)), .arc(.circle(center: P(1, 0), radius: 0.05))]
        var s = SnapSettings(tolerance: 0.2, grid: SnapGrid(spacing: 1), alongLineStep: 0.5, maxCandidates: 3)
        s.ranking = .distance
        let c = SnapEngine.candidates(for: .point(P(1.01, 0.01)), in: prims, settings: s)
        #expect(c.count == 3)
        #expect(zip(c, c.dropFirst()).allSatisfy { $0.distance <= $1.distance })
        #expect(c.first?.kind == .intersection || c.first?.kind == .midpoint || c.first?.kind == .center)
        s.maxCandidates = 100
        let all = SnapEngine.candidates(for: .point(P(1.01, 0.01)), in: prims, settings: s)
        let kinds = Set(all.map(\.kind))
        #expect(kinds.isSuperset(of: [.intersection, .midpoint, .center, .grid]))
        #expect(noNaN(all))
        // Deterministic.
        #expect(all == SnapEngine.candidates(for: .point(P(1.01, 0.01)), in: prims, settings: s))
    }

    @Test func invalidProbesGiveNothing() {
        let prims: [SnapPrimitive] = [.segment(P(0, 0), P(2, 0))]
        let s = SnapSettings(tolerance: 10)
        #expect(SnapEngine.candidates(for: .point(P(.nan, 0, 0)), in: prims, settings: s).isEmpty)
        #expect(SnapEngine.candidates(for: .ray(origin: .zero, direction: .zero), in: prims, settings: s).isEmpty)
    }

    // MARK: Builders from document geometry

    @Test func primitivesFromCurves() {
        let t = StageTransform(translation: P(10, 0, 2), rotationAboutZDegrees: 90)
        let line = SnapPrimitive.primitives(for: .line(start: SIMD2(0, 0), end: SIMD2(1, 0)), transform: t)
        if case let .segment(a, b)? = line.first?.shape {
            #expect(near(a, P(10, 0, 2)) && near(b, P(10, 1, 2)))
        } else { Issue.record("no segment") }
        // Arc 350° → 10° wraps through 0°: sweep 20°.
        let arcPrims = SnapPrimitive.primitives(for: .arc(center: SIMD2(0, 0), radius: 2, startAngle: 350, endAngle: 10))
        guard case let .arc(arc)? = arcPrims.first?.shape else { Issue.record("no arc"); return }
        #expect(Swift.abs(arc.sweep - 20 * .pi / 180) < 1e-12)
        #expect(near(arc.midPoint, P(2, 0)))
        // start == end is a full circle.
        if case let .arc(full)? = SnapPrimitive.primitives(for: .arc(center: SIMD2(0, 0), radius: 1, startAngle: 30, endAngle: 30)).first?.shape {
            #expect(full.isFullCircle)
        } else { Issue.record("no full arc") }
        // Closed polyline gets a closing segment.
        let square = SnapPrimitive.primitives(for: .polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)], isClosed: true))
        #expect(square.count == 4)
        // Bézier: one flattened curve plus anchor markers.
        let bez = SnapPrimitive.primitives(for: .cubicBezier(points: [SIMD2(0, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0)], isClosed: false), segmentsPerSpan: 8)
        #expect(bez.count == 3)
        if case let .curve(pts) = bez[0].shape { #expect(pts.count == 9 && near(pts.last!, P(1, 0))) } else { Issue.record("no curve") }
        // Zero radius gives nothing rather than NaN.
        #expect(SnapPrimitive.primitives(for: .circle(center: SIMD2(0, 0), radius: 0)).isEmpty)
    }

    @Test func mirroredArcKeepsItsShape() {
        // Mirror in X: an arc from 0° to 90° (through (√½, √½)) should pass through (−√½, √½).
        let mirror = StageTransform(translation: .zero, rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), scale: P(-1, 1, 1))
        guard case let .arc(arc)? = SnapPrimitive.primitives(for: .arc(center: SIMD2(0, 0), radius: 1, startAngle: 0, endAngle: 90),
                                                             transform: mirror).first?.shape else { Issue.record("no arc"); return }
        let h = 0.5.squareRoot()
        #expect(near(arc.midPoint, P(-h, h)))
        #expect(near(arc.startPoint, P(-1, 0)) && near(arc.endPoint, P(0, 1)))
    }

    @Test func primitivesFromMesh() {
        let mesh = StageMesh(name: "Quad", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)],
                             parts: [.init(indices: [0, 1, 2, 0, 2, 3])])
        let owner = NodeID()
        let far = StageTransform(translation: P(100_000.25, 0, 0)) // far from the origin: precision stays double
        let prims = SnapPrimitive.primitives(for: mesh, transform: far, owner: owner)
        let triangles = prims.filter { if case .triangle = $0.shape { true } else { false } }
        let segments = prims.filter { if case .segment = $0.shape { true } else { false } }
        #expect(triangles.count == 2 && segments.count == 5) // 4 sides + 1 shared diagonal
        #expect(prims.allSatisfy { $0.owner == owner })
        let corner = SnapEngine.bestCandidate(for: .point(P(100_001.26, 1.01, 0)), in: prims, settings: only(.endpoint))
        #expect(corner.map { near($0.point, P(100_001.25, 1, 0)) } == true)
        let face = SnapEngine.bestCandidate(for: .ray(origin: P(100_000.5, 0.25, 2), direction: P(0, 0, -1)), in: prims,
                                            settings: SnapSettings(enabledKinds: [.face], tolerance: 0.01))
        #expect(face.map { near($0.point, P(100_000.5, 0.25, 0)) } == true)
    }

    // MARK: Math helpers

    @Test func closestPointsHandlesDegenerateInput() {
        let r = SnapMath.closestPoints(.zero, .zero, 0...1, P(1, 1, 1), .zero, 0...1)
        #expect(r.parallel && near(r.point1, .zero) && near(r.point2, P(1, 1, 1)))
        let ray = SnapMath.closestPoints(P(0, 0, 1), P(0, 0, -1), 0...Double.infinity, P(-1, 0, 0), P(2, 0, 0), 0...1)
        #expect(near(ray.point1, .zero) && near(ray.point2, .zero))
        #expect(SnapMath.normalized(.zero) == nil)
        #expect(SnapMath.normalized(P(.infinity, 0, 0)) == nil)
    }
}
