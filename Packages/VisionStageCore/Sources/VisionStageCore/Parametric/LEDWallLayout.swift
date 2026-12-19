import Foundation
import simd

/// Where every cabinet of an ``LEDWallParameters`` wall sits, its rigging, and its geometry
/// (``model``), in the wall's local frame (model space, metres, Z up, front towards −Y).
///
/// **Curve:** the columns are flat; neighbouring columns meet at their front vertical edges and
/// turn by ``LEDWallParameters/curveAngle``. Column `j`'s heading is `(j − (n − 1) / 2) × angle`,
/// so the wall is symmetric about x = 0. A positive angle brings both ends towards the audience
/// (concave, wrapping the audience), a negative one pushes them back (convex). The front joints
/// lie on a circle of radius ``radius``.
///
/// **Rigging:** a flown wall hangs from one header bar (flybar) per column on top of the top row;
/// a ground-stacked wall stands on one base bar per column with a rear brace for every other
/// column. Their weights are planning estimates (``LEDWallLayout/headerKilogramsPerMetre``).
public struct LEDWallLayout: Sendable, Equatable {
    /// One column of cabinets.
    public struct Column: Sendable, Equatable {
        /// Front-face bottom corners in plan (left and right as seen from the audience).
        public var left: SIMD2<Double>
        public var right: SIMD2<Double>
        /// Unit vector from left to right.
        public var along: SIMD2<Double>
        /// Unit vector pointing backwards (away from the audience), perpendicular to ``along``.
        public var back: SIMD2<Double>
        /// Degrees the column is turned about Z (0 faces −Y).
        public var heading: Double
        public var center: SIMD2<Double> { (left + right) / 2 }
    }

    public var parameters: LEDWallParameters
    public var columns: [Column] = []

    /// Header-bar weight per metre of wall width (aluminium flybar), kilograms. Estimate.
    public static let headerKilogramsPerMetre = 8.0
    /// Ground-stack base bar per metre, plus a rear brace per two columns, kilograms. Estimates.
    public static let groundBaseKilogramsPerMetre = 12.0
    public static let groundBraceKilograms = 9.0

    public init(_ parameters: LEDWallParameters) {
        let p = parameters.clamped
        self.parameters = p
        let n = p.columns
        let w = p.cabinet.width
        let step = p.curveAngle * .pi / 180
        // Walk the joints from the left, then centre the wall on x = 0, y = 0.
        var joints: [SIMD2<Double>] = [.zero]
        var headings: [Double] = []
        for j in 0..<n {
            let heading = (Double(j) - Double(n - 1) / 2) * step
            headings.append(heading)
            joints.append(joints[j] + w * SIMD2(cos(heading), -sin(heading)))
        }
        let centre: SIMD2<Double> = n % 2 == 1 ? (joints[n / 2] + joints[n / 2 + 1]) / 2 : joints[n / 2]
        joints = joints.map { $0 - centre }
        columns = (0..<n).map { j in
            let along = simd_normalize(joints[j + 1] - joints[j])
            return Column(left: joints[j], right: joints[j + 1], along: along, back: SIMD2(-along.y, along.x),
                          heading: headings[j] * 180 / .pi)
        }
    }

    // MARK: Derived sizes

    /// Radius of the circle through the front joints, metres; nil for a flat wall.
    public var radius: Double? {
        let a = abs(parameters.curveAngle) * .pi / 180
        guard a > 1e-9 else { return nil }
        return parameters.cabinet.width / (2 * sin(a / 2))
    }

    /// Width of the face along the cabinets (columns × cabinet width), metres.
    public var faceWidth: Double { Double(parameters.columns) * parameters.cabinet.width }
    /// Height of the cabinets, metres.
    public var faceHeight: Double { Double(parameters.rows) * parameters.cabinet.height }
    /// Bottom of the cabinets above the node's origin: ``LEDWallParameters/bottomHeight``, plus the
    /// base of a ground-stacked wall, metres.
    public var cabinetBottom: Double {
        parameters.bottomHeight + (parameters.mounting == .groundStacked ? LEDWallParameters.baseHeight : 0)
    }
    /// Top of the cabinets above the node's origin, metres.
    public var cabinetTop: Double { cabinetBottom + faceHeight }
    /// Top of the wall with its rigging (header bar), metres.
    public var topHeight: Double { cabinetTop + (parameters.mounting == .flown ? LEDWallParameters.headerHeight : 0) }

    /// Every corner of the cabinets' footprint in plan (front and back of every joint).
    var footprint: [SIMD2<Double>] {
        columns.flatMap { c in [c.left, c.right, c.left + c.back * parameters.cabinet.depth, c.right + c.back * parameters.cabinet.depth] }
    }

    /// Overall width in plan (X extent, the chord of a curved wall), metres.
    public var overallWidth: Double {
        let xs = footprint.map(\.x)
        return (xs.max() ?? 0) - (xs.min() ?? 0)
    }

    /// Overall depth in plan (Y extent: the cabinets plus the bow of a curve), metres.
    public var overallDepth: Double {
        let ys = footprint.map(\.y)
        return (ys.max() ?? 0) - (ys.min() ?? 0)
    }

    /// Resolution in pixels (columns × cabinet pixels, rows × cabinet pixels).
    public var resolution: (width: Int, height: Int) {
        (parameters.columns * parameters.cabinet.pixelsWide, parameters.rows * parameters.cabinet.pixelsHigh)
    }

    // MARK: Rigging

    /// Rigging pieces (header bars or ground bars and braces).
    public struct RiggingPiece: Sendable, Equatable, Hashable {
        public enum Kind: String, Sendable, Hashable, CaseIterable {
            case headerBar, groundBar, groundBrace
        }
        public var kind: Kind
        /// Bar length, millimetres (0 for braces).
        public var lengthMillimetres: Int
        public var count: Int
        /// Kilograms each (estimate).
        public var unitWeight: Double
    }

    public var rigging: [RiggingPiece] {
        let mm = Int((parameters.cabinet.width * 1000).rounded())
        let n = parameters.columns
        switch parameters.mounting {
        case .flown:
            return [RiggingPiece(kind: .headerBar, lengthMillimetres: mm, count: n,
                                 unitWeight: Self.headerKilogramsPerMetre * parameters.cabinet.width)]
        case .groundStacked:
            return [RiggingPiece(kind: .groundBar, lengthMillimetres: mm, count: n,
                                 unitWeight: Self.groundBaseKilogramsPerMetre * parameters.cabinet.width),
                    RiggingPiece(kind: .groundBrace, lengthMillimetres: 0, count: (n + 1) / 2, unitWeight: Self.groundBraceKilograms)]
        }
    }

    // MARK: Geometry

    static let cabinetColor = StageColor(red: 0.02, green: 0.02, blue: 0.022)
    static let faceColor = StageColor(red: 0.006, green: 0.006, blue: 0.007)
    static let steelColor = StageColor(red: 0.35, green: 0.35, blue: 0.37)

    /// Hit-box groups.
    static let cabinetGroup = 0, riggingGroup = 1

    /// The wall's primitives: a body box per column (one per cabinet row so the seams show), the
    /// face as content faces, and the rigging.
    public var model: ParametricModel {
        let p = parameters
        let c0 = p.cabinet
        var m = ParametricModel()
        let body = m.material(.init(name: "LED cabinet", color: Self.cabinetColor, metallic: 0.2, roughness: 0.5))
        let face = m.material(.init(name: "LED face", color: Self.faceColor, metallic: 0, roughness: 0.3))
        let steel = m.material(.init(name: "LED rigging", color: Self.steelColor, metallic: 1, roughness: 0.4))
        let seam = 0.002
        for (j, col) in columns.enumerated() {
            let rotation = simd_quatd(angle: -col.heading * .pi / 180, axis: [0, 0, 1])
            for r in 0..<p.rows {
                let zMid = cabinetBottom + (Double(r) + 0.5) * c0.height
                let planMid = col.center + col.back * (c0.depth / 2)
                m.add(.box(center: SIMD3(planMid, zMid), size: SIMD3(c0.width - seam, c0.depth, c0.height - seam), rotation: rotation),
                      material: body, group: Self.cabinetGroup)
            }
            // The face: a thin panel just in front of the cabinets, the content target.
            let f0 = col.left - col.back * 0.001, f1 = col.right - col.back * 0.001
            let corners = [SIMD3(f0, cabinetBottom), SIMD3(f1, cabinetBottom), SIMD3(f1, cabinetTop), SIMD3(f0, cabinetTop)]
            m.add(.quad(corners), material: face, group: Self.cabinetGroup)
            let n = Double(p.columns)
            m.contentFaces.append(.init(corners: corners, u: Double(j) / n...Double(j + 1) / n))

            // Rigging.
            switch p.mounting {
            case .flown:
                let h = LEDWallParameters.headerHeight
                m.add(.box(center: SIMD3(col.center + col.back * (c0.depth / 2), cabinetTop + h / 2),
                           size: SIMD3(c0.width - seam, min(c0.depth, 0.1), h), rotation: rotation),
                      material: steel, group: Self.riggingGroup)
            case .groundStacked:
                let h = LEDWallParameters.baseHeight
                let baseDepth = max(c0.depth, 0.3)
                m.add(.box(center: SIMD3(col.center + col.back * (baseDepth / 2), p.bottomHeight + h / 2),
                           size: SIMD3(c0.width - seam, baseDepth, h), rotation: rotation),
                      material: steel, group: Self.riggingGroup)
                if j % 2 == 0 {
                    // A rear brace from the base to two thirds up the wall.
                    let foot = col.center + col.back * (c0.depth + min(1.5, faceHeight * 0.5))
                    let top = col.center + col.back * c0.depth
                    m.add(.tube(from: SIMD3(foot, p.bottomHeight + 0.03), to: SIMD3(top, cabinetBottom + faceHeight * 2 / 3),
                                radius: 0.024), material: steel, group: Self.riggingGroup)
                }
            }
        }
        // Plan detail: the front face of every column and the cabinets' back line.
        for col in columns {
            m.planSegments.append(.init(SIMD3(col.left, cabinetBottom), SIMD3(col.right, cabinetBottom)))
            m.planSegments.append(.init(SIMD3(col.left + col.back * c0.depth, cabinetBottom),
                                        SIMD3(col.right + col.back * c0.depth, cabinetBottom)))
        }
        if let first = columns.first, let last = columns.last {
            m.planSegments.append(.init(SIMD3(first.left, cabinetBottom), SIMD3(first.left + first.back * c0.depth, cabinetBottom)))
            m.planSegments.append(.init(SIMD3(last.right, cabinetBottom), SIMD3(last.right + last.back * c0.depth, cabinetBottom)))
        }
        return m
    }
}
