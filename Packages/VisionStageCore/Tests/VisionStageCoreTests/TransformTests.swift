import Foundation
import simd
import Testing
@testable import VisionStageCore

@Suite("StageTransform")
struct TransformTests {
    @Test func identityAndTranslation() {
        let t = StageTransform(translation: SIMD3(1, 2, 3))
        #expect(t.translation == SIMD3(1, 2, 3))
        #expect(t.apply(toPoint: .zero) == SIMD3(1, 2, 3))
        #expect(t.apply(toVector: SIMD3(1, 0, 0)) == SIMD3(1, 0, 0))
        #expect(StageTransform.identity.apply(toPoint: SIMD3(4, 5, 6)) == SIMD3(4, 5, 6))
    }

    @Test func compositionAppliesRightFirst() {
        let parent = StageTransform(translation: SIMD3(10, 0, 0), rotationAboutZDegrees: 90)
        let child = StageTransform(translation: SIMD3(1, 0, 0))
        // Child origin (1,0,0) rotated 90° about Z → (0,1,0), then translated → (10,1,0).
        #expect(approx((parent * child).translation, SIMD3(10, 1, 0)))
    }

    /// The case R-01 verified with its prototype: child at local (2000,0,0) in a group at
    /// (1000,0,0) with u=(0,1,0), v=(−1,0,0) lands at world (1000,2000,0).
    @Test func mvrMatrixMatchesR01() {
        let group = StageTransform(mvrU: SIMD3(0, 1, 0), v: SIMD3(-1, 0, 0), w: SIMD3(0, 0, 1), o: SIMD3(1000, 0, 0))
        let child = StageTransform(mvrU: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0), w: SIMD3(0, 0, 1), o: SIMD3(2000, 0, 0))
        #expect(approx((group * child).translation, SIMD3(1000, 2000, 0)))

        // Same in metres via lengthScale.
        let gm = StageTransform(mvrU: SIMD3(0, 1, 0), v: SIMD3(-1, 0, 0), w: SIMD3(0, 0, 1), o: SIMD3(1000, 0, 0), lengthScale: 0.001)
        let cm = StageTransform(translation: SIMD3(2, 0, 0))
        #expect(approx((gm * cm).translation, SIMD3(1, 2, 0)))
        #expect(approx(gm.mvrComponents(lengthScale: 1000).o, SIMD3(1000, 0, 0)))
    }

    @Test func nonUniformScaleAndInverse() {
        let t = StageTransform(translation: SIMD3(1, 2, 3), rotation: simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(1, 1, 0))), scale: SIMD3(2, 3, 0.5))
        #expect(approx(t.scale, SIMD3(2, 3, 0.5)))
        let p = SIMD3<Double>(0.3, -4, 7)
        #expect(approx(t.inverse.apply(toPoint: t.apply(toPoint: p)), p, 1e-12))
        #expect((t * t.inverse).isApproximatelyEqual(to: .identity, tolerance: 1e-12))
    }

    @Test func doublePrecisionAtVenueScale() {
        // 0.1 mm offset 2 km from the origin survives, which Float would not.
        let t = StageTransform(translation: SIMD3(2000.0001, 0, 0))
        #expect(t.translation.x - 2000 > 0.00009)
    }

    @Test func codableAsSixteenColumnMajorNumbers() throws {
        let t = StageTransform(translation: SIMD3(1, 2, 3), rotationAboutZDegrees: 30)
        let json = try jsonString(t)
        let numbers = try JSONDecoder().decode([Double].self, from: Data(json.utf8))
        #expect(numbers.count == 16)
        #expect(Array(numbers[12..<15]) == [1, 2, 3])
        #expect(try jsonRoundTrip(t) == t)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(StageTransform.self, from: Data("[1,2,3]".utf8)) }
    }

    @Test func hashableConsistentWithEquality() {
        let a = StageTransform(translation: SIMD3(1, 2, 3))
        let b = StageTransform(translation: SIMD3(1, 2, 3))
        #expect(Set([a, b]).count == 1)
    }
}
