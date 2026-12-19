import Foundation
import simd

/// A linear dimension (D2-01), carried by an ``Annotation`` node and drawn in its local XY plane.
///
/// **Associative by reference.** Each end may be attached to a handle (end, centre, vertex) of a
/// curve on another node. The stored points are the positions when the dimension was last
/// written; ``StageDocument/resolvedDimension(_:)`` reads the attached handles live, so the
/// dimension follows the geometry when it moves, with no extra command (undo stays exact). If the
/// target is deleted or loses that handle, the stored point is used: the dimension turns static
/// and still shows a value.
public struct LinearDimension: Sendable, Equatable, Codable {
    public enum Orientation: String, Sendable, Equatable, Codable, CaseIterable {
        /// Measures along the dimension's local X.
        case horizontal
        /// Measures along the dimension's local Y.
        case vertical
        /// Measures the straight distance between the two points.
        case aligned
    }

    /// Where an end is attached.
    public struct Anchor: Sendable, Equatable, Codable {
        public var nodeID: NodeID
        /// Index into the target's `CurveSet.curves`.
        public var curveIndex: Int
        public var handle: CurveHandle

        public init(nodeID: NodeID, curveIndex: Int, handle: CurveHandle) {
            self.nodeID = nodeID; self.curveIndex = curveIndex; self.handle = handle
        }
    }

    public var orientation: Orientation
    /// The measured points, in the node's local XY plane (metres).
    public var start: SIMD2<Double>
    public var end: SIMD2<Double>
    /// Signed distance from ``start`` to the dimension line, along the line's normal
    /// (left of the measuring direction).
    public var offset: Double
    public var startAnchor: Anchor?
    public var endAnchor: Anchor?
    /// Replaces the measured value when set (`<>` inside it is replaced by the value, as in CAD).
    public var textOverride: String?

    public init(orientation: Orientation, start: SIMD2<Double>, end: SIMD2<Double>, offset: Double,
                startAnchor: Anchor? = nil, endAnchor: Anchor? = nil, textOverride: String? = nil) {
        self.orientation = orientation; self.start = start; self.end = end; self.offset = offset
        self.startAnchor = startAnchor; self.endAnchor = endAnchor; self.textOverride = textOverride
    }

    /// Unit measuring direction for these points.
    public static func direction(_ orientation: Orientation, start: SIMD2<Double>, end: SIMD2<Double>) -> SIMD2<Double> {
        switch orientation {
        case .horizontal: return SIMD2(1, 0)
        case .vertical: return SIMD2(0, 1)
        case .aligned:
            let d = end - start
            let len = simd_length(d)
            return len > 1e-12 ? d / len : SIMD2(1, 0)
        }
    }

    /// The offset that puts the dimension line through `point`.
    public static func offset(_ orientation: Orientation, start: SIMD2<Double>, end: SIMD2<Double>, through point: SIMD2<Double>) -> Double {
        let d = direction(orientation, start: start, end: end)
        return simd_dot(point - start, SIMD2(-d.y, d.x))
    }

    /// The drawn geometry for these points: everything in the node's local plane.
    public func geometry(start s: SIMD2<Double>? = nil, end e: SIMD2<Double>? = nil, textHeight: Double) -> DimensionGeometry {
        let p1 = s ?? start, p2 = e ?? end
        let d = Self.direction(orientation, start: p1, end: p2)
        let n = SIMD2(-d.y, d.x)
        let base = p1 + offset * n
        let d1 = base + simd_dot(p1 - base, d) * d
        let d2 = base + simd_dot(p2 - base, d) * d
        let value = abs(simd_dot(p2 - p1, d))
        // Extension lines from a small gap off the measured point to a little past the dimension line.
        let gap = textHeight * 0.4, overshoot = textHeight * 0.6
        func ext(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>)? {
            let v = q - p
            let len = simd_length(v)
            guard len > gap + 1e-9 else { return nil }
            let u = v / len
            return (p + gap * u, q + overshoot * u)
        }
        let size = textHeight * 0.9
        // Architectural ticks: short 45° strokes through each end of the dimension line.
        let tickDir = simd_normalize(d + n) * (size / 2)
        var angle = atan2(d.y, d.x)
        // Keep the text readable: never upside down.
        if angle > .pi / 2 + 1e-9 || angle <= -.pi / 2 + 1e-9 { angle += angle > 0 ? -.pi : .pi }
        let up = SIMD2(-sin(angle), cos(angle))
        return DimensionGeometry(
            measured: (p1, p2), dimensionLine: (d1, d2),
            extensionLines: [ext(p1, d1), ext(p2, d2)].compactMap { $0 },
            ticks: [(d1 - tickDir, d1 + tickDir), (d2 - tickDir, d2 + tickDir)],
            value: value, textPosition: (d1 + d2) / 2 + up * (textHeight * 0.3), textAngle: angle)
    }

    /// The label for `value` metres in `units`.
    public func label(for value: Double, units: DocumentUnits) -> String {
        let formatted = units.format(value)
        guard let textOverride, !textOverride.isEmpty else { return formatted }
        return textOverride.replacingOccurrences(of: "<>", with: formatted)
    }
}

/// What a dimension draws, in its node's local plane.
public struct DimensionGeometry: Sendable {
    public var measured: (SIMD2<Double>, SIMD2<Double>)
    public var dimensionLine: (SIMD2<Double>, SIMD2<Double>)
    public var extensionLines: [(SIMD2<Double>, SIMD2<Double>)]
    public var ticks: [(SIMD2<Double>, SIMD2<Double>)]
    /// The measured distance, metres.
    public var value: Double
    /// Centre-bottom of the text.
    public var textPosition: SIMD2<Double>
    /// Text direction, radians from local X, in (−π/2, π/2].
    public var textAngle: Double

    /// Every stroke: dimension line, extension lines and ticks.
    public var segments: [(SIMD2<Double>, SIMD2<Double>)] { [dimensionLine] + extensionLines + ticks }
}

extension StageDocument {
    /// The world position of a curve handle on a node, or nil when the node, curve or handle is gone.
    public func worldPoint(of anchor: LinearDimension.Anchor, worldTransforms: [NodeID: StageTransform]? = nil) -> SIMD3<Double>? {
        guard let node = node(anchor.nodeID), let curves = node.kind.geometry?.curves?.curves,
              curves.indices.contains(anchor.curveIndex),
              let local = curves[anchor.curveIndex].point(at: anchor.handle),
              let world = worldTransforms?[anchor.nodeID] ?? worldTransform(of: anchor.nodeID) else { return nil }
        return world.apply(toPoint: SIMD3(local.x, local.y, 0))
    }

    /// The dimension node's measured points with its anchors read live (see ``LinearDimension``),
    /// in the node's local plane, plus whether each end is still attached.
    public func resolvedDimensionPoints(_ id: NodeID, worldTransforms: [NodeID: StageTransform]? = nil)
        -> (start: SIMD2<Double>, end: SIMD2<Double>, startAttached: Bool, endAttached: Bool)? {
        guard let node = node(id), case .annotation(let a) = node.kind, let dim = a.dimension else { return nil }
        var start = dim.start, end = dim.end
        var sa = false, ea = false
        if dim.startAnchor != nil || dim.endAnchor != nil, let world = worldTransforms?[id] ?? worldTransform(of: id) {
            let inverse = world.inverse
            if let anchor = dim.startAnchor, let p = worldPoint(of: anchor, worldTransforms: worldTransforms) {
                let q = inverse.apply(toPoint: p); start = SIMD2(q.x, q.y); sa = true
            }
            if let anchor = dim.endAnchor, let p = worldPoint(of: anchor, worldTransforms: worldTransforms) {
                let q = inverse.apply(toPoint: p); end = SIMD2(q.x, q.y); ea = true
            }
        }
        return (start, end, sa, ea)
    }

    /// The dimension's drawn geometry with its anchors read live, and its label.
    public func resolvedDimension(_ id: NodeID, worldTransforms: [NodeID: StageTransform]? = nil) -> (geometry: DimensionGeometry, label: String)? {
        guard let node = node(id), case .annotation(let a) = node.kind, let dim = a.dimension,
              let pts = resolvedDimensionPoints(id, worldTransforms: worldTransforms) else { return nil }
        let g = dim.geometry(start: pts.start, end: pts.end, textHeight: a.textHeight)
        return (g, dim.label(for: g.value, units: units))
    }
}
