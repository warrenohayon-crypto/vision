import Foundation
import simd

/// Where the boxes of a ``LineArrayParameters`` array hang, its derived figures and its geometry
/// (``model``), in the array's local frame (model space, metres, Z up, front towards −Y).
///
/// **Splay accumulation:** the frame is tilted by the site angle about its front bottom edge.
/// Box `i` hangs from the front bottom edge of the piece above it (the frame for box 0) and is
/// tilted by ``LineArrayParameters/tilt(ofBox:)`` (site angle plus the splays down to it), the way
/// line-array boxes pivot on their front rigging. A tilt of `θ` aims the box's axis at
/// (0, −cos θ, −sin θ).
///
/// **Coverage (visual approximation, not an acoustic prediction):** each box's axis starts at the
/// middle of its front; its fan spans the nominal vertical dispersion around the axis and is cut
/// by the listening plane (or at ``LineArrayParameters/coverageDistance`` for rays that never come
/// down to it).
public struct LineArrayLayout: Sendable, Equatable {
    public struct BoxPlacement: Sendable, Equatable {
        /// Front top edge middle (the hinge), local frame.
        public var hinge: SIMD3<Double>
        /// Degrees, positive front down.
        public var tilt: Double
        /// Middle of the front face: where the box's axis and fan start.
        public var acousticCentre: SIMD3<Double>
        /// Unit axis (0, −cos θ, −sin θ).
        public var axis: SIMD3<Double>
        /// The box's corners in its side view (front top, front bottom, back bottom, back top), y and z.
        public var sideCorners: [SIMD2<Double>]
        /// Where the fan's upper and lower edges meet the listening plane (or stop), local frame.
        public var coverageNear: SIMD3<Double>
        public var coverageFar: SIMD3<Double>
        /// True when the fan's upper edge reaches the listening plane within the distance limit.
        public var farEdgeLands: Bool
    }

    public var parameters: LineArrayParameters
    public var boxes: [BoxPlacement] = []
    /// The frame's front bottom edge middle (where box 0 hangs), local frame.
    public var frameHinge: SIMD3<Double>
    /// Where the top box's axis meets the listening plane (or stops): the front-of-house aiming line
    /// runs from the top box's acoustic centre to here.
    public var aimPoint: SIMD3<Double>
    public var aimStart: SIMD3<Double>

    public init(_ parameters: LineArrayParameters) {
        let p = parameters.clamped
        self.parameters = p
        let b = p.box
        let frameHeight = p.frame?.height ?? 0
        frameHinge = SIMD3(0, -b.depth / 2, p.trimHeight - frameHeight)
        var hinge = frameHinge
        for i in 0..<p.count {
            let tilt = p.tilt(ofBox: i)
            let r = Self.rotation(tilt)
            let down = r.act(SIMD3<Double>(0, 0, -b.height))
            let back = r.act(SIMD3<Double>(0, b.depth, 0))
            let centre = hinge + down / 2
            let axis = r.act(SIMD3<Double>(0, -1, 0))
            let corners = [hinge, hinge + down, hinge + down + back, hinge + back].map { SIMD2($0.y, $0.z) }
            let near = Self.landing(from: centre, tilt: tilt + b.verticalDispersion / 2, plane: p.listenerHeight, limit: p.coverageDistance)
            let far = Self.landing(from: centre, tilt: tilt - b.verticalDispersion / 2, plane: p.listenerHeight, limit: p.coverageDistance)
            boxes.append(BoxPlacement(hinge: hinge, tilt: tilt, acousticCentre: centre, axis: axis, sideCorners: corners,
                                      coverageNear: near.point, coverageFar: far.point, farEdgeLands: far.lands))
            hinge += down
        }
        let top = boxes.first
        aimStart = top?.acousticCentre ?? frameHinge
        aimPoint = top.map { Self.landing(from: $0.acousticCentre, tilt: $0.tilt, plane: p.listenerHeight, limit: p.coverageDistance).point }
            ?? frameHinge
    }

    /// Rotation about X that tilts the front (−Y) down by `degrees`.
    static func rotation(_ degrees: Double) -> simd_quatd {
        simd_quatd(angle: degrees * .pi / 180, axis: [1, 0, 0])
    }

    /// Where a ray from `start`, tilted `tilt` degrees below horizontal towards −Y, meets the plane
    /// z = `plane`, or the point `limit` metres away horizontally when it would land further or
    /// never comes down.
    static func landing(from start: SIMD3<Double>, tilt: Double, plane: Double, limit: Double) -> (point: SIMD3<Double>, lands: Bool) {
        let t = tilt * .pi / 180
        let direction = SIMD3<Double>(0, -cos(t), -sin(t))
        let drop = start.z - plane
        if direction.z < -1e-9, drop > 0 {
            let s = drop / -direction.z
            let horizontal = s * cos(t)
            if horizontal <= limit { return (start + direction * s, true) }
        }
        // Stop at the distance limit (a ray above the horizon, or one that lands further away).
        let s = limit / max(cos(t), 1e-6)
        return (start + direction * s, false)
    }

    // MARK: Derived figures

    /// Length along the boxes' fronts (count × box height), metres.
    public var totalLength: Double { Double(parameters.count) * parameters.box.height }

    /// The lowest point of the bottom box above the node's origin, metres.
    public var bottomHeight: Double {
        boxes.last?.sideCorners.map(\.y).min() ?? parameters.trimHeight
    }

    /// Height from the bottom of the array to the frame's pick points, metres.
    public var verticalSpan: Double { parameters.trimHeight - bottomHeight }

    /// The tilt of the bottom box, degrees.
    public var bottomTilt: Double { boxes.last?.tilt ?? parameters.siteAngle }

    /// Horizontal distance from the array's front (y = −depth / 2) to where the coverage starts and
    /// ends on the listening plane, metres (visual approximation).
    public var coverageStart: Double {
        (boxes.map { -$0.coverageNear.y }.min() ?? 0) - parameters.box.depth / 2
    }

    public var coverageEnd: Double {
        (boxes.map { -$0.coverageFar.y }.max() ?? 0) - parameters.box.depth / 2
    }

    /// Horizontal distance from the array to where the top box's axis lands (the front-of-house
    /// aiming line), metres.
    public var aimDistance: Double { -aimPoint.y - parameters.box.depth / 2 }

    /// X extent (the widest of the boxes and the frame), metres.
    public var overallWidth: Double { max(parameters.box.width, parameters.frame?.width ?? 0) }

    /// Y extent of the boxes and the frame, metres.
    public var overallDepth: Double {
        var ys = boxes.flatMap { $0.sideCorners.map(\.x) }
        ys.append(frameHinge.y)
        if let f = parameters.frame { ys.append(frameHinge.y + f.depth) }
        return (ys.max() ?? 0) - (ys.min() ?? 0)
    }

    // MARK: Geometry

    static let boxColor = StageColor(red: 0.015, green: 0.015, blue: 0.016)
    static let grilleColor = StageColor(red: 0.03, green: 0.03, blue: 0.032)
    static let frameColor = StageColor(red: 0.08, green: 0.08, blue: 0.085)
    static let fanColors = [StageColor(red: 0.1, green: 0.45, blue: 1), StageColor(red: 0.05, green: 0.85, blue: 0.6)]
    static let aimColor = StageColor(red: 1, green: 0.55, blue: 0.05)

    static let boxGroup = 0, frameGroup = 1, coverageGroup = 2

    public var model: ParametricModel {
        let p = parameters
        let b = p.box
        var m = ParametricModel()
        let cabinet = m.material(.init(name: "Line array box", color: Self.boxColor, metallic: 0.1, roughness: 0.7))
        let grille = m.material(.init(name: "Line array grille", color: Self.grilleColor, metallic: 0.5, roughness: 0.6))
        let steel = m.material(.init(name: "Line array frame", color: Self.frameColor, metallic: 1, roughness: 0.4))
        for box in boxes {
            let r = Self.rotation(box.tilt)
            let centre = box.hinge + r.act(SIMD3<Double>(0, b.depth / 2, -b.height / 2))
            m.add(.box(center: centre, size: SIMD3(b.width, b.depth, b.height - 0.004), rotation: r), material: cabinet, group: Self.boxGroup)
            // The grille: a thin panel on the front.
            let gc = box.hinge + r.act(SIMD3<Double>(0, 0.006, -b.height / 2))
            m.add(.box(center: gc, size: SIMD3(b.width - 0.02, 0.012, b.height - 0.02), rotation: r), material: grille, group: Self.boxGroup)
        }
        if let f = p.frame {
            let r = Self.rotation(p.siteAngle)
            let centre = frameHinge + r.act(SIMD3<Double>(0, f.depth / 2, f.height / 2))
            m.add(.box(center: centre, size: SIMD3(f.width, f.depth, f.height), rotation: r), material: steel, group: Self.frameGroup)
            // Two pick points on top.
            for x in [-f.width / 3, f.width / 3] {
                let base = frameHinge + r.act(SIMD3<Double>(x, f.depth / 2, f.height))
                m.add(.tube(from: base, to: base + SIMD3(0, 0, 0.08), radius: 0.015), material: steel, group: Self.frameGroup)
            }
        }

        // Coverage preview: translucent wedges in the array's vertical plane and their footprint on
        // the listening plane, plus the aiming line. Overlays: drawn, never hit or exported.
        if p.showsCoverage {
            let fans = Self.fanColors.map { m.material(.init(name: "Coverage", color: $0, roughness: 1, opacity: 0.18)) }
            let aim = m.material(.init(name: "Aiming line", color: Self.aimColor, roughness: 1, opacity: 0.9))
            let halfWidth = b.width / 2
            for (i, box) in boxes.enumerated() {
                let fan = fans[i % fans.count]
                let a = box.acousticCentre, n = box.coverageNear, f = box.coverageFar
                // A triangle as a quad whose fourth corner lies on the edge back to the apex.
                m.add(.quad([a, n, f, (a + f) / 2]), material: fan, group: Self.coverageGroup, role: .overlay)
                let z = p.listenerHeight + 0.005
                let y0 = max(n.y, f.y), y1 = min(n.y, f.y)
                if abs(n.z - p.listenerHeight) < 1e-6 || abs(f.z - p.listenerHeight) < 1e-6 {
                    m.add(.quad([SIMD3(-halfWidth, y0, z), SIMD3(halfWidth, y0, z), SIMD3(halfWidth, y1, z), SIMD3(-halfWidth, y1, z)]),
                          material: fan, group: Self.coverageGroup, role: .overlay)
                }
            }
            m.add(.tube(from: aimStart, to: aimPoint, radius: 0.02), material: aim, group: Self.coverageGroup, role: .overlay)
        }

        // Plan detail: each box's outline seen from above, and the aiming line.
        for box in boxes {
            let ys = box.sideCorners.map(\.x)
            let z = box.sideCorners.map(\.y).min() ?? 0
            let lo = ys.min() ?? 0, hi = ys.max() ?? 0
            let c = [SIMD3(-b.width / 2, lo, z), SIMD3(b.width / 2, lo, z), SIMD3(b.width / 2, hi, z), SIMD3(-b.width / 2, hi, z)]
            for k in 0..<4 { m.planSegments.append(.init(c[k], c[(k + 1) % 4])) }
        }
        m.planSegments.append(.init(aimStart, aimPoint))
        return m
    }
}

/// What a line array is and weighs (card D1-02).
public struct LineArraySummary: Sendable, Equatable {
    public var box: LineArrayParameters.Box
    public var frame: LineArrayParameters.Frame?
    public var count: Int
    /// Metres.
    public var totalLength: Double
    public var bottomHeight: Double
    public var trimHeight: Double
    public var verticalSpan: Double
    /// Degrees.
    public var siteAngle: Double
    public var totalSplay: Double
    public var bottomTilt: Double
    /// Kilograms: boxes, then frame.
    public var boxWeight: Double
    public var frameWeight: Double
    /// Watts (0 for passive boxes).
    public var power: Double
    /// Visual approximation of the coverage on the listening plane, metres from the array.
    public var coverageStart: Double
    public var coverageEnd: Double
    /// Where the top box's axis lands, metres from the array (front-of-house aiming line).
    public var aimDistance: Double

    public init(_ layout: LineArrayLayout) {
        let p = layout.parameters
        box = p.box; frame = p.frame; count = p.count
        totalLength = layout.totalLength
        bottomHeight = layout.bottomHeight
        trimHeight = p.trimHeight
        verticalSpan = layout.verticalSpan
        siteAngle = p.siteAngle
        totalSplay = p.totalSplay
        bottomTilt = layout.bottomTilt
        boxWeight = p.box.weight * Double(p.count)
        frameWeight = p.frame?.weight ?? 0
        power = p.box.power * Double(p.count)
        coverageStart = layout.coverageStart
        coverageEnd = layout.coverageEnd
        aimDistance = layout.aimDistance
    }

    /// Boxes and frame, kilograms; nil when the box's weight is unknown (0).
    public var totalWeight: Double? { box.weight > 0 ? boxWeight + frameWeight : nil }
}

extension LineArrayParameters {
    public var layout: LineArrayLayout { LineArrayLayout(self) }
    public var summary: LineArraySummary { LineArraySummary(LineArrayLayout(self)) }
}
