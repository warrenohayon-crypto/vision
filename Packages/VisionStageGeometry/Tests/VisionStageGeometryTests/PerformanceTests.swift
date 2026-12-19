import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageGeometry

/// Sizes from the D4-01 card. Correctness is checked on every run; the time limits only apply with
/// `GEOMETRY_PERF=1 swift test -c release --filter Performance` (debug Manifold is ~10× slower), which
/// also prints the timings.
@Suite("Modeling performance (D4-01)")
struct PerformanceTests {
    static let measuring = ProcessInfo.processInfo.environment["GEOMETRY_PERF"] != nil

    /// A closed polyline with `n` vertices on a wobbly circle (so no two edges are collinear).
    static func wobbly(_ n: Int, radius: Double, center: SIMD2<Double> = .zero) -> Curve2D {
        .polyline(points: (0..<n).map { i in
            let a = 2 * Double.pi * Double(i) / Double(n)
            let r = radius * (1 + 0.05 * sin(7 * a))
            return center + r * SIMD2(cos(a), sin(a))
        }, isClosed: true)
    }

    static func time<T>(_ label: String, repeats: Int = 5, _ body: () throws -> T) rethrows -> (T, Duration) {
        var best = Duration.seconds(1000)
        var result: T?
        for _ in 0..<repeats {
            let start = ContinuousClock.now
            result = try body()
            best = min(best, ContinuousClock.now - start)
        }
        if measuring { print("D4-01 perf: \(label): best of \(repeats) = \(best)") }
        return (result!, best)
    }

    @Test func thousandVertexProfile() throws {
        let profile = [Self.wobbly(1000, radius: 2), Self.wobbly(200, radius: 0.5)]   // with a hole
        let (mesh, t) = try Self.time("extrude 1,000 + 200 vertex profile") {
            try ExtrusionMesher.mesh(Extrusion(profile: profile, height: 1, topScale: 0.9))
        }
        #expect(mesh.topology.isClosedManifold)
        #expect(mesh.topology.eulerCharacteristic == 0)
        if Self.measuring { #expect(t < .milliseconds(50)) }
        // The whole command (evaluate + store) on a document.
        let id = NodeID()
        let doc = try document([curveNode(profile, id: id)])
        let (_, tc) = try Self.time("Extrude command, 1,000 + 200 vertices") { try SolidModeling.extrude([id], height: 1, in: doc) }
        if Self.measuring { #expect(tc < .milliseconds(80)) }
    }

    @Test func booleanOfTwoTenThousandTriangleMeshes() throws {
        // 4n − 4 triangles: n = 2,501 gives 10,000.
        let a = Extrusion(profile: [Self.wobbly(2501, radius: 1)], height: 1)
        let b = Extrusion(profile: [Self.wobbly(2501, radius: 1, center: [0.8, 0.3])], height: 1)
        let ma = try ExtrusionMesher.mesh(a), mb = try ExtrusionMesher.mesh(b)
        #expect(ma.triangleCount == 10_000 && mb.triangleCount == 10_000)
        let tb = StageTransform(translation: [0, 0, 0.4])
        let def = SolidDefinition.boolean(SolidBoolean(operation: .subtract, operands: [
            SolidOperand(source: .solid(.extrusion(a)), name: "a"),
            SolidOperand(source: .solid(.extrusion(b)), transform: tb, name: "b"),
        ]))
        let evaluator = SolidEvaluator(meshes: { _ in nil })
        let (result, t) = try Self.time("subtract 10k − 10k triangles (incl. tessellation and mesh out)", repeats: Self.measuring ? 5 : 1) {
            try evaluator.mesh(def)
        }
        #expect(result.topology.isClosedManifold)
        // A − B = A − (A ∩ B); check against the kernel's own intersection volume.
        let inter = try evaluator.mesh(.boolean(SolidBoolean(operation: .intersect, operands: [
            SolidOperand(source: .solid(.extrusion(a)), name: "a"),
            SolidOperand(source: .solid(.extrusion(b)), transform: tb, name: "b"),
        ])))
        #expect(abs(result.volume + inter.volume - ma.volume) < 1e-6)
        print("D4-01: boolean result \(result.triangleCount) triangles")
        if Self.measuring { #expect(t < .milliseconds(250)) }
    }
}
