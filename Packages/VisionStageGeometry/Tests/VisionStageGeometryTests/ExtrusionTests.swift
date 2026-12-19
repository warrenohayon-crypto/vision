import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageGeometry

@Suite("Extrusion tessellation (D4-01)")
struct ExtrusionTests {
    @Test func rectangleIsAClosedBoxWithExactVolume() throws {
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 2, 3)], height: 1.5))
        #expect(abs(m.volume - 9) < 1e-12)
        #expect(abs(m.surfaceArea - 2 * (6 + 3 + 4.5)) < 1e-12)
        let topo = m.topology
        #expect(topo.isClosedManifold)
        #expect(topo.eulerCharacteristic == 2)
        #expect(topo.vertices == 8)
        // Sharp corners: 4 walls × 4 vertices + 2 caps × 4.
        #expect(m.positions.count == 24)
        #expect(normalsFaceOutward(m, minDot: 0.999))
        #expect(m.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-12 })
    }

    @Test func clockwiseProfileGivesTheSameSolid() throws {
        let a = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 2, 3)], height: 1))
        let b = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 2, 3, clockwise: true)], height: 1))
        #expect(abs(a.volume - b.volume) < 1e-12)
        #expect(normalsFaceOutward(b, minDot: 0.999))
    }

    @Test func profileWithHoleIsATorusTopologically() throws {
        let hole = Curve2D.circle(center: [2, 2], radius: 1)
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 4, 4), hole], height: 0.5))
        #expect(abs(m.volume - (16 - flattenedCircleArea(1)) * 0.5) < 1e-9)
        let topo = m.topology
        #expect(topo.isClosedManifold)
        #expect(topo.eulerCharacteristic == 0)          // genus 1
        #expect(normalsFaceOutward(m))
        #expect(try KernelSolid(m).genus == 1)
    }

    @Test func holesAreFoundByNestingNotByWinding() throws {
        // Outer drawn clockwise, holes counter-clockwise, hole listed first, an island in a hole.
        let profile: [Curve2D] = [rect(1, 1, 3, 3), rect(5, 1, 7, 3), rect(0, 0, 10, 4, clockwise: true), rect(1.5, 1.5, 2.5, 2.5)]
        let m = try ExtrusionMesher.mesh(Extrusion(profile: profile, height: 1))
        #expect(abs(m.volume - (40 - 4 - 4 + 1)) < 1e-12)
        let topo = m.topology
        #expect(topo.isClosedManifold)
        // Plate with two holes (χ = −2) plus a separate island (χ = 2).
        #expect(topo.eulerCharacteristic == 0)
        #expect(try ProfileRegions.regions(of: profile).count == 2)
    }

    @Test func taperMatchesTheFrustumFormula() throws {
        for s in [0.5, 1.0, 1.4, 0.1] {
            let h = 2.0, side = 3.0
            let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, side, side)], height: h, topScale: s))
            let analytic = h * side * side * (1 + s + s * s) / 3
            #expect(abs(m.volume - analytic) < 1e-9, "s = \(s)")
            #expect(m.topology.isClosedManifold)
            #expect(normalsFaceOutward(m, minDot: 0.99))
            // The top is centred on the bottom.
            let top = m.positions.filter { $0.z == h }
            #expect(abs(top.map(\.x).max()! - (1.5 + s * 1.5)) < 1e-12)
        }
    }

    @Test func taperedProfileWithHoleKeepsTheHoleInside() throws {
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 4, 4), rect(1, 1, 3, 3)], height: 1, topScale: 0.5))
        // Both loops scale about the same centroid: (16 − 4) · (1 + s + s²)/3.
        #expect(abs(m.volume - 12 * (1 + 0.5 + 0.25) / 3) < 1e-9)
        #expect(m.topology.eulerCharacteristic == 0)
        #expect(m.topology.isClosedManifold)
    }

    @Test func negativeHeightExtrudesDownward() throws {
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 1, 1)], height: -2))
        #expect(abs(m.volume - 2) < 1e-12)
        #expect(m.bounds!.min.z == -2 && m.bounds!.max.z == 0)
        #expect(normalsFaceOutward(m, minDot: 0.999))
        #expect(m.topology.isClosedManifold)
    }

    @Test func openEndsAreNotClosed() throws {
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 1, 1)], height: 1, capEnd: false))
        #expect(!m.topology.isClosedManifold)
        #expect(throws: SolidError.self) { try SolidEvaluator(meshes: { _ in nil }).kernelSolid(.extrusion(Extrusion(profile: [rect(0, 0, 1, 1)], height: 1, capStart: false))) }
    }

    @Test func circleWallsAreSmoothAndRadial() throws {
        let m = try ExtrusionMesher.mesh(Extrusion(profile: [.circle(center: .zero, radius: 1)], height: 1))
        #expect(m.topology.isClosedManifold)
        #expect(m.topology.eulerCharacteristic == 2)
        #expect(abs(m.volume - flattenedCircleArea(1)) < 1e-9)
        // Wall normals point away from the axis.
        for (p, n) in zip(m.positions, m.normals) where abs(n.z) < 1e-9 {
            #expect(simd_dot(simd_normalize(SIMD3(p.x, p.y, 0)), n) > 0.99)
        }
        // UVs along the wall run to the perimeter (seam vertex), in metres.
        let perimeter = 2 * Double.pi * 1
        #expect(abs(m.uvs.map(\.x).max()! - perimeter) < 0.01)
    }

    @Test func openCurvesJoinedEndToEndMakeAProfile() throws {
        let tri: [Curve2D] = [.line(start: [0, 0], end: [2, 0]), .line(start: [2, 0], end: [0, 2]), .line(start: [0, 2], end: [0, 0])]
        let m = try ExtrusionMesher.mesh(Extrusion(profile: tri, height: 1))
        #expect(abs(m.volume - 2) < 1e-12)
        #expect(m.topology.isClosedManifold)
    }

    @Test func arcsAndBeziersExtrude() throws {
        // A "D": half circle closed by its diameter, and a closed Bézier blob.
        let d: [Curve2D] = [.arc(center: .zero, radius: 1, startAngle: -90, endAngle: 90), .line(start: [0, 1], end: [0, -1])]
        let m = try ExtrusionMesher.mesh(Extrusion(profile: d, height: 1))
        #expect(abs(m.volume - Double.pi / 2) < 0.01)
        #expect(m.topology.isClosedManifold)
        let blob = Curve2D.cubicBezier(points: [[0, 0], [1, -1], [2, -1], [3, 0], [4, 1], [2, 3], [1, 2], [0, 1.5], [-1, 1]], isClosed: true)
        let b = try ExtrusionMesher.mesh(Extrusion(profile: [blob], height: 0.3))
        #expect(b.volume > 0)
        #expect(b.topology.isClosedManifold)
    }

    @Test func badProfilesThrow() {
        let bowTie = Curve2D.polyline(points: [[0, 0], [3, 2], [3, 0], [0, 1]], isClosed: true)
        #expect(throws: SolidError.selfIntersectingProfile) { try ExtrusionMesher.mesh(Extrusion(profile: [bowTie], height: 1)) }
        let crossing = [rect(0, 0, 2, 2), rect(1, 1, 3, 3)]
        #expect(throws: SolidError.selfIntersectingProfile) { try ExtrusionMesher.mesh(Extrusion(profile: crossing, height: 1)) }
        #expect(throws: SolidError.noClosedProfile) { try ExtrusionMesher.mesh(Extrusion(profile: [.line(start: .zero, end: [1, 0])], height: 1)) }
        #expect(throws: SolidError.zeroHeight) { try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 1, 1)], height: 0)) }
        #expect(throws: SolidError.invalidTaper) { try ExtrusionMesher.mesh(Extrusion(profile: [rect(0, 0, 1, 1)], height: 1, topScale: 0)) }
    }

    @Test func manifoldAcceptsExtrusionsWithTheSameVolume() throws {
        let e = Extrusion(profile: [rect(0, 0, 4, 4), .circle(center: [2, 2], radius: 1)], height: 2, topScale: 0.8)
        let m = try ExtrusionMesher.mesh(e)
        let k = try KernelSolid(m)
        #expect(abs(k.volume - m.volume) < 1e-9)
        #expect(k.genus == 1)
    }
}
