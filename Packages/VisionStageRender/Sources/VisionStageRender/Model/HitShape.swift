import Foundation
import RealityKit
import simd

/// The boxes a node's collision is made from, and how they are padded so they stay tappable at every
/// display scale. Boxes are in the node's frame (model metres, Z up).
///
/// Lessons from Phase 0 (P0-06 and the review fix d42b3c3), kept here:
/// - Structures you can stand under or inside (roofs, tents, mobile stages, anything over 4 m in two
///   axes) get one box per part (leg, tower, top beam, deck top), with the inside left empty.
/// - Canopies and covers get no box at all, so a tap under the roof reaches the fixture.
/// - Structural part boxes are never grown to the real-world minimum hit size: at 1:50 that minimum
///   is 1.5 model metres, which made roof beams and deck tops swallow the fixtures on them.
public struct HitShape: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// One or more boxes (``boxes``).
        case boxes
        /// The exact triangles of the node's document meshes (large imported geometry such as a venue
        /// shell, where any box would enclose the stage). Generated asynchronously.
        case staticMesh
    }

    public var kind: Kind
    /// Hit boxes in the node's frame, before padding.
    public var boxes: [BoundingBox]
    /// Smallest box side, in model metres, at any display scale.
    public var minSize: Float
    /// Whether boxes also grow to a real-world minimum when the model is shown scaled down
    /// (see ``minSize(atDisplayScale:minRealHitSize:)``). False for structural parts.
    public var keepsRealMinimum: Bool

    public init(kind: Kind = .boxes, boxes: [BoundingBox], minSize: Float, keepsRealMinimum: Bool) {
        self.kind = kind; self.boxes = boxes; self.minSize = minSize; self.keepsRealMinimum = keepsRealMinimum
    }

    /// Smallest box side in model metres when one model metre is shown as `displayScale` real metres.
    public func minSize(atDisplayScale displayScale: Float, minRealHitSize: Float) -> Float {
        guard keepsRealMinimum, displayScale > 0 else { return minSize }
        return max(minSize, minRealHitSize / displayScale)
    }

    /// The boxes after padding: each grown to at least `minSize` per side around its own centre.
    public func paddedBoxes(minSize: Float) -> [BoundingBox] {
        let floor = SIMD3<Float>(repeating: minSize)
        return boxes.map { box in
            let size = simd_max(box.extents, floor)
            return BoundingBox(min: box.center - size / 2, max: box.center + size / 2)
        }
    }

    @MainActor func collision(minSize: Float) -> CollisionComponent? {
        guard kind == .boxes, !boxes.isEmpty else { return nil }
        return CollisionComponent(shapes: paddedBoxes(minSize: minSize).map { box in
            ShapeResource.generateBox(size: box.extents).offsetBy(translation: box.center)
        })
    }

    func transformed(by m: simd_float4x4) -> HitShape {
        var h = self
        h.boxes = boxes.map { $0.transformed(by: m) }
        return h
    }
}

enum HitRules {
    /// Shapes larger than this in two axes are treated as structures.
    static let structuralSpan: Float = 4
    /// A part (leg, tower, beam) is at most this thick in two of its axes.
    static let maxPartThickness: Float = 1.0
    /// Thin parts (tent poles) are padded to at least this size so they stay tappable.
    static let minPartThickness: Float = 0.15
    /// Smallest side of a whole-object hit box at 1:1, in metres.
    static let minHitSize: Float = 0.15
    /// Gap allowed between part bounds that still count as touching.
    static let touchTolerance: Float = 0.05

    /// One bounding box per structural part, from the primitives' groups: touching groups (a tower's
    /// chords and lacing, a leg and its base plate) merge as long as the result stays a leg- or
    /// beam-like part, so the space between legs and under the top grid stays empty. Covers and
    /// effects are left out.
    static func partBounds(_ primitives: [Primitive]) -> [BoundingBox] {
        var order: [Int] = []
        var byGroup: [Int: BoundingBox] = [:]
        for p in primitives where p.role == .solid && !p.bounds.isEmpty {
            if let b = byGroup[p.group] { byGroup[p.group] = b.union(p.bounds) } else { byGroup[p.group] = p.bounds; order.append(p.group) }
        }
        var parts: [BoundingBox] = []
        for g in order {
            var current = byGroup[g]!
            var i = 0
            while i < parts.count {
                if canMerge(parts[i], current) {
                    current = current.union(parts[i])
                    parts.remove(at: i)
                    i = 0   // the grown part may now touch earlier ones
                } else {
                    i += 1
                }
            }
            parts.append(current)
        }
        return parts
    }

    private static func canMerge(_ a: BoundingBox, _ b: BoundingBox) -> Bool {
        let t = SIMD3<Float>(repeating: touchTolerance)
        // Details lying on a part (deck seams, LED nosing) are absorbed.
        if contains(a, b, tolerance: t) || contains(b, a, tolerance: t) { return true }
        let touching = all(a.min - t .<= b.max) && all(b.min - t .<= a.max)
        guard touching else { return false }
        let e = a.union(b).extents
        return [e.x, e.y, e.z].filter { $0 > maxPartThickness }.count <= 1
    }

    private static func contains(_ outer: BoundingBox, _ inner: BoundingBox, tolerance t: SIMD3<Float>) -> Bool {
        all(outer.min - t .<= inner.min) && all(inner.max .<= outer.max + t)
    }

    /// True if a box is larger than ``structuralSpan`` in at least two axes.
    static func isLarge(_ extents: SIMD3<Float>) -> Bool {
        [extents.x, extents.y, extents.z].filter { $0 > structuralSpan }.count >= 2
    }
}
