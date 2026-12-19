import Foundation
import simd

/// The pieces a ``DeckParameters`` deck is built from, and its geometry as simple primitives
/// (boxes, tubes and quads) in the deck's local frame (model space, metres, Z up). Shared by the
/// renderer, the exporters (DXF, MVR, glTF/USDZ fallbacks) and the reports, so they all show the
/// same deck.
///
/// **Tiling:** the width and the depth are each split into runs of the chosen platform's side,
/// left to right and front to back; what is left is filled with the next smaller sides of the
/// same family (metric 2 / 1 / 0.5 m, imperial 8′ / 4′ / 2′), and a remainder no standard side
/// fits becomes one cut-to-size run at the right or back. Every cell is one platform, so the
/// platforms' areas add up to the deck's.
///
/// **Legs:** every platform stands on its own four legs, one near each corner (the way
/// Litedeck-, StageDex- and Steeldeck-type systems are set up; adjoining platforms are clamped,
/// not sharing legs). A leg runs from the floor to the underside of the platform above it, so
/// legs of a raked deck have different lengths. Corners lower than the platform thickness get no
/// leg (the platform lies on the floor).
public struct DeckLayout: Sendable, Equatable {
    public struct Platform: Sendable, Equatable {
        /// Centre in the deck's plan.
        public var center: SIMD2<Double>
        /// Along X and Y.
        public var size: SIMD2<Double>
        /// The standard size, nil for a cut-to-size platform.
        public var standardSize: DeckParameters.PlatformSize?
        /// Top-surface heights at the platform's corners: front left, front right, back left, back right.
        public var cornerTops: [Double]
        public var legs: [Leg]

        public var area: Double { size.x * size.y }
        /// Long side then short side, rounded to the millimetre (the size key for counting).
        public var sideMillimetres: (long: Int, short: Int) {
            let a = Int((size.x * 1000).rounded()), b = Int((size.y * 1000).rounded())
            return (max(a, b), min(a, b))
        }
        public var meanTop: Double { cornerTops.reduce(0, +) / Double(max(cornerTops.count, 1)) }
    }

    public struct Leg: Sendable, Equatable {
        /// Position in the deck's plan.
        public var position: SIMD2<Double>
        /// Floor to the platform's underside, metres.
        public var length: Double
    }

    /// Where a stair meets the deck (from ``DeckParameters/stairs``), for snapping and reports.
    public struct StairPoint: Sendable, Equatable {
        public var edge: DeckParameters.Edge
        /// Middle of the stair's top step line, on the deck's edge, at the top's height (local frame).
        public var position: SIMD3<Double>
        /// Unit vector pointing away from the deck, in plan.
        public var outward: SIMD2<Double>
        public var width: Double
        /// Height the stair must climb (the top's height there), metres.
        public var height: Double { position.z }
    }

    /// What a primitive is, which decides its material.
    public enum Surface: String, Sendable, Hashable, CaseIterable {
        /// The top sheet (``DeckParameters/topMaterial``).
        case top
        /// The platform frame under the top sheet (shows as the seams between platforms).
        case frame
        case leg
        case skirt
        case rail
        /// The yellow edge strip where a stair attaches.
        case stairMark
    }

    public enum Shape: Sendable, Equatable {
        /// A box of `size` (along its own axes) centred on `center`, turned by `rotation`.
        case box(center: SIMD3<Double>, size: SIMD3<Double>, rotation: simd_quatd)
        /// A round tube between two points.
        case tube(from: SIMD3<Double>, to: SIMD3<Double>, radius: Double)
        /// A flat four-sided panel (counter-clockwise seen from its front), visible from both sides.
        case quad([SIMD3<Double>])
    }

    public struct Primitive: Sendable, Equatable {
        public var surface: Surface
        public var shape: Shape
    }

    public var parameters: DeckParameters
    public var platforms: [Platform] = []
    public var primitives: [Primitive] = []
    public var stairPoints: [StairPoint] = []
    /// X boundaries of the platform columns (left to right) and Y boundaries of the rows (front
    /// to back), each with ``count`` + 1 values.
    public var columnEdges: [Double] = []
    public var rowEdges: [Double] = []

    /// Cap on the platforms drawn, so a mistyped size cannot freeze the app (60 × 60 m of 1 × 0.5 m
    /// platforms is 7,200). Counting is never capped.
    public static let maxPlatforms = 10_000

    public init(_ parameters: DeckParameters) {
        let p = parameters.clamped
        self.parameters = p
        let (sideX, sideY) = p.orientation == .alongWidth ? (p.platform.long, p.platform.short) : (p.platform.short, p.platform.long)
        let family = Self.sides(of: p.platform)
        let columns = Self.split(p.width, first: sideX, family: family)
        let rows = Self.split(p.depth, first: sideY, family: family)
        columnEdges = Self.edges(columns, start: -p.width / 2)
        rowEdges = Self.edges(rows, start: -p.depth / 2)

        let t = DeckParameters.platformThickness
        let inset = 0.06
        for (j, d) in rows.enumerated() {
            for (i, w) in columns.enumerated() {
                let x0 = columnEdges[i], y0 = rowEdges[j]
                let center = SIMD2(x0 + w / 2, y0 + d / 2)
                let corners = [SIMD2(x0, y0), SIMD2(x0 + w, y0), SIMD2(x0, y0 + d), SIMD2(x0 + w, y0 + d)]
                let tops = corners.map { p.topHeight(x: $0.x, y: $0.y) }
                var legs: [Leg] = []
                for c in corners {
                    let pos = c + SIMD2(c.x < center.x ? inset : -inset, c.y < center.y ? inset : -inset)
                    let length = p.topHeight(x: pos.x, y: pos.y) - t
                    if length >= 0.02 { legs.append(Leg(position: pos, length: length)) }
                }
                platforms.append(Platform(center: center, size: SIMD2(w, d),
                                          standardSize: .matching(w, d, imperial: p.platform.isImperial),
                                          cornerTops: tops, legs: legs))
            }
        }
        stairPoints = p.stairs.compactMap { Self.stairPoint($0, deck: p) }
        buildPrimitives()
    }

    // MARK: Tiling

    /// The sides a platform family offers, longest first (2 / 1 / 0.5 m or 8′ / 4′ / 2′).
    static func sides(of size: DeckParameters.PlatformSize) -> [Double] {
        Array(Set(size.family.flatMap { [$0.long, $0.short] })).sorted(by: >)
    }

    /// Splits `total` into runs: as many `first` as fit, then the smaller family sides, then a
    /// cut remainder (only when more than 5 mm is left).
    static func split(_ total: Double, first: Double, family: [Double]) -> [Double] {
        let eps = 0.0005
        var runs: [Double] = []
        let n = Int(((total + eps) / first).rounded(.down))
        runs.append(contentsOf: Array(repeating: first, count: n))
        var rest = total - Double(n) * first
        for side in family where side < first - eps {
            while rest + eps >= side { runs.append(side); rest -= side }
        }
        if rest > 0.005 { runs.append(rest) } else if let last = runs.indices.last { runs[last] += rest }
        if runs.isEmpty { runs = [total] }
        return runs
    }

    static func edges(_ runs: [Double], start: Double) -> [Double] {
        var out = [start]
        for r in runs { out.append(out.last! + r) }
        return out
    }

    // MARK: Edges

    /// The two ends of an edge in plan (left to right, or front to back), and its outward normal.
    static func edgeLine(_ edge: DeckParameters.Edge, _ p: DeckParameters) -> (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>) {
        let w = p.width / 2, d = p.depth / 2
        switch edge {
        case .front: return (SIMD2(-w, -d), SIMD2(w, -d), SIMD2(0, -1))
        case .back: return (SIMD2(-w, d), SIMD2(w, d), SIMD2(0, 1))
        case .left: return (SIMD2(-w, -d), SIMD2(-w, d), SIMD2(-1, 0))
        case .right: return (SIMD2(w, -d), SIMD2(w, d), SIMD2(1, 0))
        }
    }

    static func stairPoint(_ s: DeckParameters.StairAttachment, deck p: DeckParameters) -> StairPoint? {
        let (a, b, n) = edgeLine(s.edge, p)
        let length = simd_distance(a, b)
        let half = min(s.width, length) / 2
        let along = min(max(s.offset, -length / 2 + half), length / 2 - half)
        let mid = (a + b) / 2 + simd_normalize(b - a) * along
        return StairPoint(edge: s.edge, position: SIMD3(mid.x, mid.y, p.topHeight(x: mid.x, y: mid.y)), outward: n,
                          width: min(s.width, length))
    }

    /// Stair openings along an edge, as distances from its start.
    func stairIntervals(on edge: DeckParameters.Edge) -> [ClosedRange<Double>] {
        let (a, _, _) = Self.edgeLine(edge, parameters)
        return stairPoints.filter { $0.edge == edge }.map { s in
            let t = simd_distance(a, SIMD2(s.position.x, s.position.y))
            return (t - s.width / 2)...(t + s.width / 2)
        }.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The platform boundaries along an edge, as distances from its start.
    func breaks(on edge: DeckParameters.Edge) -> [Double] {
        switch edge {
        case .front, .back: columnEdges.map { $0 - columnEdges[0] }
        case .left, .right: rowEdges.map { $0 - rowEdges[0] }
        }
    }

    // MARK: Primitives

    private mutating func buildPrimitives() {
        let p = parameters
        let t = DeckParameters.platformThickness
        let sheet = DeckParameters.topSheetThickness
        let seam = 0.006
        guard platforms.count <= Self.maxPlatforms else {
            // Too many to draw one by one: one slab for the whole top.
            let c = p.effectiveCornerHeights
            primitives.append(Primitive(surface: .top, shape: Self.tiltedBox(center: .zero, size: SIMD2(p.width, p.depth),
                                                                               tops: c.values, thickness: t, inset: 0)))
            return
        }
        for platform in platforms {
            primitives.append(Primitive(surface: .frame, shape: Self.tiltedBox(center: platform.center, size: platform.size,
                                                                                tops: platform.cornerTops.map { $0 - sheet },
                                                                                thickness: t - sheet, inset: 0)))
            primitives.append(Primitive(surface: .top, shape: Self.tiltedBox(center: platform.center, size: platform.size,
                                                                              tops: platform.cornerTops, thickness: sheet,
                                                                              inset: seam / 2)))
            for leg in platform.legs { addLeg(leg) }
        }
        for edge in DeckParameters.Edge.allCases.sorted() where p.skirtEdges.contains(edge) { addSkirt(edge) }
        for edge in DeckParameters.Edge.allCases.sorted() where p.railEdges.contains(edge) { addRail(edge) }
        for s in stairPoints {
            let along = SIMD2(-s.outward.y, s.outward.x)
            let a = SIMD2(s.position.x, s.position.y) - along * (s.width / 2) - s.outward * 0.03
            let b = a + along * s.width
            func top(_ q: SIMD2<Double>) -> Double { p.topHeight(x: q.x, y: q.y) + 0.001 }
            let inner = s.outward * -0.05
            primitives.append(Primitive(surface: .stairMark, shape: .quad([
                SIMD3(a.x, a.y, top(a)), SIMD3(b.x, b.y, top(b)),
                SIMD3(b.x + inner.x, b.y + inner.y, top(b + inner)), SIMD3(a.x + inner.x, a.y + inner.y, top(a + inner)),
            ])))
        }
    }

    /// A box under a sloped top: `tops` are the top heights at the corners (FL, FR, BL, BR).
    static func tiltedBox(center: SIMD2<Double>, size: SIMD2<Double>, tops: [Double], thickness: Double, inset: Double) -> Shape {
        let sx = ((tops[1] + tops[3]) - (tops[0] + tops[2])) / (2 * size.x)
        let sy = ((tops[2] + tops[3]) - (tops[0] + tops[1])) / (2 * size.y)
        let zc = tops.reduce(0, +) / 4
        let rotation = simd_quatd(angle: -atan(sx), axis: [0, 1, 0]) * simd_quatd(angle: atan(sy), axis: [1, 0, 0])
        let up = rotation.act(SIMD3<Double>(0, 0, 1))
        let w = size.x * (1 + sx * sx).squareRoot() - 2 * inset
        let d = size.y * (1 + sy * sy).squareRoot() - 2 * inset
        let c = SIMD3(center.x, center.y, zc) - up * (thickness / 2)
        return .box(center: c, size: SIMD3(max(w, 0.001), max(d, 0.001), thickness), rotation: rotation)
    }

    private mutating func addLeg(_ leg: Leg) {
        let x = leg.position.x, y = leg.position.y
        let top = SIMD3(x, y, leg.length)
        switch parameters.legType {
        case .square:
            primitives.append(Primitive(surface: .leg, shape: .box(center: SIMD3(x, y, leg.length / 2),
                                                                   size: SIMD3(0.06, 0.06, leg.length), rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))))
        case .round:
            primitives.append(Primitive(surface: .leg, shape: .tube(from: SIMD3(x, y, 0), to: top, radius: 0.024)))
        case .telescopic:
            let split = leg.length * 0.55
            primitives.append(Primitive(surface: .leg, shape: .tube(from: SIMD3(x, y, 0), to: SIMD3(x, y, split), radius: 0.03)))
            primitives.append(Primitive(surface: .leg, shape: .tube(from: SIMD3(x, y, split), to: top, radius: 0.022)))
        case .scaffold:
            primitives.append(Primitive(surface: .leg, shape: .tube(from: SIMD3(x, y, 0.01), to: top, radius: 0.024)))
            primitives.append(Primitive(surface: .leg, shape: .box(center: SIMD3(x, y, 0.005), size: SIMD3(0.15, 0.15, 0.01),
                                                                   rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))))
        }
    }

    /// Skirt panels hang just outside an edge, from the floor to the top, one per platform along it.
    private mutating func addSkirt(_ edge: DeckParameters.Edge) {
        let p = parameters
        let (a, b, n) = Self.edgeLine(edge, p)
        let dir = simd_normalize(b - a)
        let offset = n * 0.008
        let stops = breaks(on: edge)
        for k in 0..<(stops.count - 1) {
            let q0 = a + dir * stops[k] + offset, q1 = a + dir * stops[k + 1] + offset
            let z0 = p.topHeight(x: q0.x - offset.x, y: q0.y - offset.y) - 0.005
            let z1 = p.topHeight(x: q1.x - offset.x, y: q1.y - offset.y) - 0.005
            guard max(z0, z1) > 0.01 else { continue }
            // Counter-clockwise seen from outside (along the outward normal).
            let lo0 = SIMD3(q0.x, q0.y, 0), lo1 = SIMD3(q1.x, q1.y, 0)
            let hi0 = SIMD3(q0.x, q0.y, max(z0, 0)), hi1 = SIMD3(q1.x, q1.y, max(z1, 0))
            let outwardFacing = simd_cross(SIMD3(q1 - q0, 0), SIMD3<Double>(0, 0, 1))
            let ccw = simd_dot(SIMD2(outwardFacing.x, outwardFacing.y), n) > 0
            primitives.append(Primitive(surface: .skirt, shape: .quad(ccw ? [lo0, lo1, hi1, hi0] : [lo1, lo0, hi0, hi1])))
        }
    }

    /// A handrail along an edge: posts at the ends, at platform joints (at most 2 m apart) and on
    /// both sides of each stair opening, with a top rail and a knee rail between them.
    private mutating func addRail(_ edge: DeckParameters.Edge) {
        let p = parameters
        let (a, b, n) = Self.edgeLine(edge, p)
        let length = simd_distance(a, b)
        let dir = (b - a) / length
        let inward = -n * 0.04
        // Runs of rail between stair openings.
        var runs: [ClosedRange<Double>] = []
        var start = 0.0
        for gap in stairIntervals(on: edge) {
            if gap.lowerBound > start + 0.05 { runs.append(start...min(gap.lowerBound, length)) }
            start = max(start, gap.upperBound)
        }
        if length > start + 0.05 { runs.append(start...length) }
        let joints = breaks(on: edge)
        for run in runs {
            var posts = [run.lowerBound, run.upperBound] + joints.filter { $0 > run.lowerBound + 0.1 && $0 < run.upperBound - 0.1 }
            posts.sort()
            // No more than 2 m between posts.
            var spaced: [Double] = []
            for (i, t) in posts.enumerated() {
                if i > 0 {
                    let previous = posts[i - 1], gap = t - previous
                    let extra = Int((gap / 2).rounded(.up)) - 1
                    if extra > 0 { for k in 1...extra { spaced.append(previous + gap * Double(k) / Double(extra + 1)) } }
                }
                spaced.append(t)
            }
            func point(_ t: Double, _ z: Double) -> SIMD3<Double> {
                let q = a + dir * t + inward
                return SIMD3(q.x, q.y, p.topHeight(x: q.x, y: q.y) + z)
            }
            for t in spaced {
                primitives.append(Primitive(surface: .rail, shape: .tube(from: point(t, 0), to: point(t, p.railHeight), radius: 0.024)))
            }
            for level in [p.railHeight, p.railHeight * 0.5] {
                primitives.append(Primitive(surface: .rail, shape: .tube(from: point(run.lowerBound, level),
                                                                         to: point(run.upperBound, level), radius: 0.024)))
            }
        }
    }

    // MARK: Lengths

    /// Metres of handrail (top rail runs, stair openings left out).
    public var railLength: Double {
        primitives.reduce(0) { total, prim in
            guard prim.surface == .rail, case let .tube(a, b, _) = prim.shape, abs(a.z - b.z) < simd_distance(a, b) * 0.9 else { return total }
            return total + simd_distance(SIMD2(a.x, a.y), SIMD2(b.x, b.y)) / 2   // top and knee rails
        }
    }

    /// Metres of skirt along the chosen edges.
    public var skirtLength: Double {
        parameters.skirtEdges.reduce(0) { total, edge in
            let (a, b, _) = Self.edgeLine(edge, parameters)
            return total + simd_distance(a, b)
        }
    }
}
