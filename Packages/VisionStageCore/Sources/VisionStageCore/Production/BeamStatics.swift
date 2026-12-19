import Foundation

// Simple beam statics for rigging-load ESTIMATES (card P1-02). Not a structural calculation:
// see ``ProductionEstimate/rigging`` and the method notes below.
//
// ## Method
//
// A straight truss run is a beam on point supports (hoists or rigging points) at positions
// x₀ < x₁ < … along the run. Loads are point loads (fixtures, cables, anything attached) and
// uniform loads over a stretch (the truss's own weight per metre, a cable allowance).
//
// - **0 supports:** nothing holds the run (``Result/kind`` `.unsupported`); no reactions.
// - **1 support:** the run cannot be in equilibrium unless it is balanced exactly on the point
//   (`.unstable`); the point is reported as carrying the whole load.
// - **2 or more supports:** a continuous beam, solved with Clapeyron's **three-moment
//   equation** (uniform stiffness EI along the run, rigid supports at the same height, no
//   settlement). Loads beyond the end supports are cantilevers whose moments at the end
//   supports are known. With exactly two supports this reduces to the lever rule.
//
// Every support is also given its share under a second model, **simply supported segments**:
// each stretch between two neighbouring supports carries its own loads by the lever rule (as if
// the truss were cut at every support); a cantilever stays with its end bay. The two models
// bracket real behaviour: a continuous beam puts more load on interior supports (two equal
// spans under a uniform load: 3/8, 10/8, 3/8 wL against 1/2, 1, 1/2 wL), and hoists are not
// rigid, so chain stretch and trim differences move load between points. The **design value**
// of a point is the larger of the two (``Result/designReactions``).
//
// ## Limits (why this is an estimate)
// - Real hoists are elastic and are rarely at exactly the same trim; a hoist set a few
//   centimetres high can take much more than its computed share. Two hoists at one position
//   (within ``coincidenceTolerance``) are assumed to share that position's load equally.
// - Uniform EI: real runs mix profiles, joints and corner blocks.
// - Vertical loads only. No dynamic factors (hoist start/stop, wind on outdoor rigs), no
//   bridles, no horizontal forces, no truss buckling or deflection, no connector checks.
// - A negative reaction (uplift) means the point would have to push down; a hoist cannot, so
//   the load redistributes and the results for that run are not valid.

/// Beam statics for a straight run on point supports. Units are whatever the caller uses
/// consistently (VisionStage uses metres and kilograms-force).
public enum BeamStatics {
    /// A point load `force` at `position`.
    public struct PointLoad: Sendable, Equatable {
        public var position: Double
        public var force: Double
        public init(position: Double, force: Double) { self.position = position; self.force = force }
    }

    /// A uniform load of `intensity` per unit length from `start` to `end`.
    public struct DistributedLoad: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var intensity: Double
        public init(start: Double, end: Double, intensity: Double) {
            self.start = min(start, end); self.end = max(start, end); self.intensity = intensity
        }
        public var total: Double { (end - start) * intensity }
    }

    public enum Kind: String, Sendable, Equatable {
        /// No supports.
        case unsupported
        /// One support (or several at one position): not stable unless perfectly balanced.
        case unstable
        /// Two supports: lever rule.
        case simplySupported
        /// Three or more supports: continuous beam (three-moment equation).
        case continuous
    }

    public struct Result: Sendable, Equatable {
        public var kind: Kind
        /// Supports in the caller's order.
        public var supports: [Double]
        /// Continuous-beam reactions (lever rule for two supports), one per support. Negative
        /// means uplift.
        public var reactions: [Double]
        /// Reactions with the run cut at every support (simply supported segments).
        public var segmentReactions: [Double]
        /// Bending moment at each support (sagging positive), from the continuous model.
        public var supportMoments: [Double]
        /// Total applied load.
        public var totalLoad: Double

        /// Per support, the larger of ``reactions`` and ``segmentReactions``: the value to
        /// compare with a hoist's working load limit.
        public var designReactions: [Double] { zip(reactions, segmentReactions).map { max($0, $1) } }
        /// True when a continuous-beam reaction is negative beyond a small tolerance.
        public var hasUplift: Bool { reactions.contains { $0 < -BeamStatics.forceTolerance(totalLoad) } }
    }

    /// Supports closer than this (metres) count as one position and share its load equally.
    public static let coincidenceTolerance = 0.01

    static func forceTolerance(_ total: Double) -> Double { max(1e-6, abs(total) * 1e-9) }

    /// Solves the run. Supports may be in any order and may repeat (coincident supports share).
    public static func solve(supports: [Double], points: [PointLoad], distributed: [DistributedLoad]) -> Result {
        let total = points.reduce(0) { $0 + $1.force } + distributed.reduce(0) { $0 + $1.total }
        guard !supports.isEmpty else {
            return Result(kind: .unsupported, supports: [], reactions: [], segmentReactions: [], supportMoments: [], totalLoad: total)
        }
        // Distinct positions, sorted; each caller support maps to one position.
        let sorted = supports.enumerated().sorted { $0.element < $1.element }
        var positions: [Double] = []
        var groupOf = [Int](repeating: 0, count: supports.count)
        for (index, x) in sorted {
            if let last = positions.last, x - last <= coincidenceTolerance {
                groupOf[index] = positions.count - 1
            } else {
                positions.append(x)
                groupOf[index] = positions.count - 1
            }
        }
        let members = (0..<positions.count).map { g in groupOf.filter { $0 == g }.count }

        let grouped: (continuous: [Double], segments: [Double], moments: [Double], kind: Kind)
        if positions.count == 1 {
            grouped = ([total], [total], [0], .unstable)
        } else {
            let c = continuous(positions, points: points, distributed: distributed)
            let s = segments(positions, points: points, distributed: distributed)
            grouped = (c.reactions, s, c.moments, positions.count == 2 ? .simplySupported : .continuous)
        }
        func spread(_ values: [Double]) -> [Double] {
            (0..<supports.count).map { values[groupOf[$0]] / Double(members[groupOf[$0]]) }
        }
        return Result(kind: grouped.kind, supports: supports, reactions: spread(grouped.continuous),
                      segmentReactions: spread(grouped.segments), supportMoments: (0..<supports.count).map { grouped.moments[groupOf[$0]] },
                      totalLoad: total)
    }

    // MARK: - Load terms

    /// Loads acting on one stretch: point loads strictly inside (a, b) as local offsets from a,
    /// and uniform loads clipped to it.
    private struct Stretch {
        var length: Double
        var points: [(offset: Double, force: Double)] = []
        var uniform: [(from: Double, to: Double, w: Double)] = []

        /// Simple-span reactions at the left and right end.
        var simpleReactions: (left: Double, right: Double) {
            var l = 0.0, r = 0.0
            for p in points { l += p.force * (length - p.offset) / length; r += p.force * p.offset / length }
            for u in uniform {
                let total = u.w * (u.to - u.from), c = (u.from + u.to) / 2
                l += total * (length - c) / length; r += total * c / length
            }
            return (l, r)
        }

        /// Three-moment load term for the support at the stretch's right end: Σ P·a(L² − a²)/L,
        /// a measured from the left end (integrated for uniform loads).
        var termAtRight: Double {
            let L = length
            var t = 0.0
            for p in points { t += p.force * p.offset * (L * L - p.offset * p.offset) / L }
            for u in uniform { t += u.w / L * (F(u.to, L) - F(u.from, L)) }
            return t
        }

        /// The same for the support at the left end, b measured from the right end.
        var termAtLeft: Double {
            let L = length
            var t = 0.0
            for p in points { let b = L - p.offset; t += p.force * b * (L * L - b * b) / L }
            for u in uniform { t += u.w / L * (F(L - u.from, L) - F(L - u.to, L)) }
            return t
        }

        /// ∫ a(L² − a²) da.
        private func F(_ a: Double, _ L: Double) -> Double { L * L * a * a / 2 - a * a * a * a / 4 }
    }

    private struct Partition {
        var stretches: [Stretch]
        /// Point loads exactly on a support, per support.
        var direct: [Double]
        /// Total load beyond the first and last support, and its moment about that support
        /// (hogging, so the support moment is minus this).
        var leftOverhang: (force: Double, moment: Double) = (0, 0)
        var rightOverhang: (force: Double, moment: Double) = (0, 0)
    }

    private static func partition(_ x: [Double], points: [PointLoad], distributed: [DistributedLoad]) -> Partition {
        let n = x.count
        var p = Partition(stretches: (0..<(n - 1)).map { Stretch(length: x[$0 + 1] - x[$0]) }, direct: Array(repeating: 0, count: n))
        let eps = 1e-9
        for load in points {
            let a = load.position
            if let i = x.firstIndex(where: { abs($0 - a) <= eps }) { p.direct[i] += load.force; continue }
            if a < x[0] {
                p.leftOverhang.force += load.force; p.leftOverhang.moment += load.force * (x[0] - a)
            } else if a > x[n - 1] {
                p.rightOverhang.force += load.force; p.rightOverhang.moment += load.force * (a - x[n - 1])
            } else if let i = (0..<(n - 1)).first(where: { x[$0] < a && a < x[$0 + 1] }) {
                p.stretches[i].points.append((a - x[i], load.force))
            }
        }
        for load in distributed where load.end > load.start {
            // Left cantilever part.
            if load.start < x[0] {
                let e = min(load.end, x[0])
                let f = load.intensity * (e - load.start)
                p.leftOverhang.force += f; p.leftOverhang.moment += f * (x[0] - (load.start + e) / 2)
            }
            if load.end > x[n - 1] {
                let s = max(load.start, x[n - 1])
                let f = load.intensity * (load.end - s)
                p.rightOverhang.force += f; p.rightOverhang.moment += f * ((s + load.end) / 2 - x[n - 1])
            }
            for i in 0..<(n - 1) {
                let s = max(load.start, x[i]), e = min(load.end, x[i + 1])
                if e > s { p.stretches[i].uniform.append((s - x[i], e - x[i], load.intensity)) }
            }
        }
        return p
    }

    // MARK: - Models

    private static func segments(_ x: [Double], points: [PointLoad], distributed: [DistributedLoad]) -> [Double] {
        let p = partition(x, points: points, distributed: distributed)
        let n = x.count
        var r = p.direct
        // A cantilever belongs to its end bay: lever rule over that bay's two supports (it lifts
        // the inner one).
        let first = p.stretches[0].length, last = p.stretches[n - 2].length
        r[0] += p.leftOverhang.force + p.leftOverhang.moment / first
        r[1] -= p.leftOverhang.moment / first
        r[n - 1] += p.rightOverhang.force + p.rightOverhang.moment / last
        r[n - 2] -= p.rightOverhang.moment / last
        for (i, s) in p.stretches.enumerated() {
            let (l, rr) = s.simpleReactions
            r[i] += l; r[i + 1] += rr
        }
        return r
    }

    private static func continuous(_ x: [Double], points: [PointLoad], distributed: [DistributedLoad]) -> (reactions: [Double], moments: [Double]) {
        let n = x.count
        let p = partition(x, points: points, distributed: distributed)
        var M = [Double](repeating: 0, count: n)
        M[0] = -p.leftOverhang.moment
        M[n - 1] = -p.rightOverhang.moment
        if n > 2 {
            // Unknowns M₁ … M_{n−2}: a symmetric, diagonally dominant tridiagonal system.
            let m = n - 2
            var lower = [Double](repeating: 0, count: m), diag = lower, upper = lower, rhs = lower
            for k in 0..<m {
                let i = k + 1
                let L1 = p.stretches[i - 1].length, L2 = p.stretches[i].length
                lower[k] = L1; diag[k] = 2 * (L1 + L2); upper[k] = L2
                rhs[k] = -(p.stretches[i - 1].termAtRight + p.stretches[i].termAtLeft)
            }
            rhs[0] -= lower[0] * M[0]
            rhs[m - 1] -= upper[m - 1] * M[n - 1]
            // Thomas algorithm.
            var c = [Double](repeating: 0, count: m), d = c
            for k in 0..<m {
                let denom = diag[k] - (k > 0 ? lower[k] * c[k - 1] : 0)
                c[k] = upper[k] / denom
                d[k] = (rhs[k] - (k > 0 ? lower[k] * d[k - 1] : 0)) / denom
            }
            for k in stride(from: m - 1, through: 0, by: -1) {
                M[k + 1] = d[k] - (k < m - 1 ? c[k] * M[k + 2] : 0)
            }
        }
        var r = p.direct
        r[0] += p.leftOverhang.force
        r[n - 1] += p.rightOverhang.force
        for (i, s) in p.stretches.enumerated() {
            let (l, rr) = s.simpleReactions
            let shift = (M[i + 1] - M[i]) / s.length
            r[i] += l + shift
            r[i + 1] += rr - shift
        }
        return (r, M)
    }
}
