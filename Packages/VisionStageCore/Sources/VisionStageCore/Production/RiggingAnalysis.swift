import Foundation
import simd

// Rigging loads per point (card P1-02): an ESTIMATE from catalog weights, never a structural
// calculation (``ProductionEstimate/rigging``). The statics and their limits are documented in
// `BeamStatics.swift`.
//
// ## What is analysed
// - **Rigging points** are `support` parametric nodes: catalog chain hoists (and slings), or a
//   support without a product (a generic rigging point).
// - **Runs**: straight truss spans (``TrussSection``) that are parallel and meet end to end
//   (within ``RiggingAnalysis/Options/jointTolerance``) form one run, analysed as one beam.
//   Spans closer than 30° to vertical (legs, towers) are not analysed.
// - **A point holds a run** when it is a child (or descendant) of one of its spans, when one of
//   the run's spans is its descendant, or, failing both, when it is within
//   ``Options/attachTolerance`` of the run's axis in plan view, between its ends and not below it.
// - **Loads on a run**: each span's catalog weight spread over its length (weight ÷ length,
//   kg/m), plus the span's cable allowance (kg/m, user-entered, default 0), plus every item
//   attached under one of its spans (fixtures, speakers, anything with a catalog weight) as a
//   point load where it hangs along the run. Items attached under a point load that point
//   directly (a bumper and its speakers under a hoist). A flown item attached to neither is
//   counted on the nearest run it hangs under (within the attach tolerance in plan, at most
//   ``Options/hangDepth`` below); otherwise it is flagged as flown but not rigged (amber), never
//   silently dropped. Slings and bridles are loads, not rigging points.
// - **Hoist self-weight** is assumed motor-up: the hoist body hangs from the structure above,
//   so it adds to the anchor load, not to the hook load. A motor-down (climbing) hoist puts its
//   own weight on the truss instead; enter it as a cable allowance if needed.
// - Hidden items are included by default (a hidden layer still hangs in the venue).
//
// ## Flags
// Overloaded point (design load > working load limit), near limit (≥ 80 %), no rating data
// (no WLL), uplift (a point would have to push), unsupported run (no points), unstable run (one
// point), incomplete (an item or span has no weight: loads are lower bounds), joints with other
// runs ignored (corners and grids are analysed as independent straight beams).

/// Rigging loads of a document.
public struct RiggingAnalysis: Sendable, Equatable {
    public struct Options: Sendable, Hashable {
        /// Include items hidden in the 3D view (default true: hidden still hangs).
        public var includeHidden: Bool
        /// How close two span ends must be to join, and how far off a run's axis they may be, metres.
        public var jointTolerance: Double
        /// How far (plan view) a point that is not attached in the hierarchy may be from a run's
        /// axis, beyond half the truss profile, metres.
        public var attachTolerance: Double
        /// Utilisation at or above which a point is flagged as near its limit.
        public var cautionFraction: Double
        /// How far below a run's axis a flown item that is not attached in the hierarchy may hang
        /// and still count as a load on that run, metres.
        public var hangDepth: Double

        public init(includeHidden: Bool = true, jointTolerance: Double = 0.05, attachTolerance: Double = 0.3,
                    cautionFraction: Double = 0.8, hangDepth: Double = 1.5) {
            self.includeHidden = includeHidden; self.jointTolerance = jointTolerance
            self.attachTolerance = attachTolerance; self.cautionFraction = cautionFraction
            self.hangDepth = hangDepth
        }
    }

    public enum Status: String, Sendable, Equatable, Comparable, CaseIterable {
        case ok, noRating, caution, incomplete, overloaded, uplift, unstable
        /// Worst last.
        var rank: Int { Self.allCases.firstIndex(of: self)! }
        public static func < (a: Status, b: Status) -> Bool { a.rank < b.rank }
        /// The overlay colour: green only when every figure is known and within limits.
        public var severity: Severity {
            switch self {
            case .ok: .green
            case .noRating, .caution, .incomplete: .amber
            case .overloaded, .uplift, .unstable: .red
            }
        }
    }

    public enum Severity: String, Sendable, Equatable, Comparable {
        case green, amber, red
        public static func < (a: Severity, b: Severity) -> Bool {
            [Severity.green, .amber, .red].firstIndex(of: a)! < [Severity.green, .amber, .red].firstIndex(of: b)!
        }
    }

    /// One rigging point.
    public struct Point: Sendable, Equatable, Identifiable {
        public var id: NodeID
        public var name: String
        public var productID: String?
        /// World position (model metres, Z up).
        public var position: SIMD3<Double>
        /// The run it holds, if any.
        public var runIndex: Int?
        /// Metres from the run's start, when it holds a run.
        public var offsetAlongRun: Double?
        /// Hook load, continuous-beam model (lever rule for two points), kg. Negative = uplift.
        public var continuousLoad: Double
        /// Hook load with the run cut at every point, kg.
        public var segmentLoad: Double
        /// Items hung from the point itself (not through a truss), kg.
        public var directLoad: Double
        /// The value checked against the WLL: max of the two models plus the direct load, kg.
        public var designLoad: Double
        /// The hoist's own weight (anchor side, motor-up), kg; 0 when unknown or a plain point.
        public var selfWeight: Double
        /// Working load limit, kg; nil = no rating data.
        public var workingLoadLimit: Double?
        public var workingLoadLimitIsOverride: Bool
        public var status: Status

        /// Hook load plus the hoist's own weight: what the anchor above carries, kg.
        public var anchorLoad: Double { designLoad + selfWeight }
        /// Design load ÷ WLL.
        public var utilisation: Double? { workingLoadLimit.flatMap { $0 > 0 ? designLoad / $0 : nil } }
    }

    /// The stretch of a run between two neighbouring points (or a cantilever past an end point).
    public struct Bay: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var isCantilever: Bool
        /// Uniform load (truss weight + cable allowance) on the bay, kg.
        public var uniformLoad: Double
        /// Point loads on the bay, kg.
        public var pointLoad: Double
        /// The largest single point load, kg.
        public var largestPoint: Double
        public var length: Double { end - start }
        /// Uniform load per metre, kg/m.
        public var uniformPerMetre: Double { length > 0 ? uniformLoad / length : 0 }
        /// Whole load spread over the bay, kg/m (a rough equivalent, for comparing with tables).
        public var equivalentPerMetre: Double { length > 0 ? (uniformLoad + pointLoad) / length : 0 }
    }

    public enum RatingCheck: String, Sendable, Equatable {
        /// No allowable load entered for the run's spans.
        case noRatingData
        case withinRating
        case overRating
    }

    /// One straight truss run.
    public struct Run: Sendable, Equatable {
        public var spanIDs: [NodeID]
        public var name: String
        /// World start and end of the run's axis (bottom-chord centre line).
        public var start: SIMD3<Double>
        public var end: SIMD3<Double>
        public var pointIDs: [NodeID]
        /// Truss weight (with cable allowance) + attached items, kg.
        public var totalLoad: Double
        public var trussWeight: Double
        public var attachedWeight: Double
        public var kind: BeamStatics.Kind
        public var bays: [Bay]
        /// Items (or spans) on the run without weight data: loads are lower bounds.
        public var itemsWithoutWeight: [NodeID]
        /// Smallest allowable loads entered on the run's spans.
        public var allowableUniform: Double?
        public var allowablePoint: Double?
        public var ratingCheck: RatingCheck
        public var hasUplift: Bool
        /// An end meets another run (corner or grid): load transfer there is ignored.
        public var touchesOtherRun: Bool
        public var status: Status

        public var length: Double { simd_distance(start, end) }
        public var longestBay: Double { bays.filter { !$0.isCantilever }.map(\.length).max() ?? 0 }
        public var longestCantilever: Double { bays.filter(\.isCantilever).map(\.length).max() ?? 0 }
    }

    public enum Issue: Sendable, Equatable {
        case overloaded(NodeID)
        case nearLimit(NodeID)
        case noRating(NodeID)
        case uplift(NodeID)
        case unsupportedRun(Int)
        case unstableRun(Int)
        case runOverRating(Int)
        case runIncomplete(Int, count: Int)
        case jointIgnored(Int)
        /// A point holds nothing (no run, nothing hung from it).
        case idlePoint(NodeID)
        /// Truss spans closer than 30° to vertical that are not analysed.
        case verticalSpansSkipped(count: Int)
        /// Flown items with no rigging above them (no span, no point, nothing nearby): their
        /// weight is in no point load.
        case flownItemsNotRigged(count: Int)
        /// Flown items counted on a run by position (not attached to it in the hierarchy).
        case itemsAttachedByPosition(count: Int)

        public var severity: Severity {
            switch self {
            case .overloaded, .uplift, .unsupportedRun, .unstableRun, .runOverRating: .red
            case .nearLimit, .noRating, .runIncomplete, .jointIgnored, .flownItemsNotRigged: .amber
            case .idlePoint, .verticalSpansSkipped, .itemsAttachedByPosition: .green
            }
        }
    }

    public var points: [Point]
    public var runs: [Run]
    public var issues: [Issue]
    /// Flown items that no rigging carries (see ``Issue/flownItemsNotRigged(count:)``).
    public var unriggedFlownItems: [NodeID]

    /// Sum of hook design loads, kg.
    public var totalDesignLoad: Double { points.reduce(0) { $0 + $1.designLoad } }
    /// Sum of anchor loads (hook + hoist weight), kg.
    public var totalAnchorLoad: Double { points.reduce(0) { $0 + $1.anchorLoad } }
    /// Weight carried by the points' hooks under the continuous model (equals the hung weight of
    /// supported runs plus direct loads), kg.
    public var totalHungWeight: Double { points.reduce(0) { $0 + $1.continuousLoad + $1.directLoad } }
    public var worstSeverity: Severity {
        (points.map(\.status.severity) + runs.map(\.status.severity) + issues.map(\.severity)).max() ?? .green
    }

    public func point(_ id: NodeID) -> Point? { points.first { $0.id == id } }

    // MARK: - Building

    public init(document: StageDocument, options: Options = Options(), catalog: ProductCatalog = .bundled) {
        let items = StageItems.items(in: document, catalog: catalog)
        let itemByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let world = document.worldTransforms()
        func included(_ id: NodeID) -> Bool { options.includeHidden || itemByID[id]?.isVisible == true }

        // Spans and points.
        struct SpanInfo { var id: NodeID; var start: SIMD3<Double>; var end: SIMD3<Double>; var section: TrussSection; var node: StageNode }
        var spans: [SpanInfo] = []
        var verticalSkipped = 0
        var supportIDs: [NodeID] = []
        for item in items where included(item.id) {
            let node = item.node
            // Slings and bridles (catalog `spanset`) are support objects too, but they hang from a
            // point: they are loads, not rigging points.
            if node.kind.parametric?.typeID == .support, item.product?.shape != .spanset { supportIDs.append(node.id); continue }
            guard let section = TrussSection.resolve(node, catalog: catalog) else { continue }
            let w = world[node.id] ?? node.transform
            let a = w.apply(toPoint: SIMD3(-section.length / 2, 0, 0)), b = w.apply(toPoint: SIMD3(section.length / 2, 0, 0))
            let dir = b - a
            guard simd_length(dir) > 1e-6 else { continue }
            if abs(simd_normalize(dir).z) > 0.5 { verticalSkipped += 1; continue }
            spans.append(SpanInfo(id: node.id, start: a, end: b, section: section, node: node))
        }
        let spanIndex = Dictionary(spans.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Union spans into runs: parallel, collinear, touching end to end.
        var parent = Array(spans.indices)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        let tol = options.jointTolerance
        func distanceToLine(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let d = simd_normalize(b - a)
            let v = p - a
            return simd_length(v - simd_dot(v, d) * d)
        }
        // Candidate pairs: spans with an end in the same or a neighbouring grid cell (cells of
        // the joint tolerance), so large rigs are not compared all against all.
        let cell = max(tol, 1e-3)
        func key(_ p: SIMD3<Double>) -> SIMD3<Int> { SIMD3(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down))) }
        var buckets: [SIMD3<Int>: [Int]] = [:]
        for (i, s) in spans.enumerated() { for p in [s.start, s.end] { buckets[key(p), default: []].append(i) } }
        var candidates = Set<SIMD2<Int>>()
        for (i, s) in spans.enumerated() {
            for p in [s.start, s.end] {
                let k = key(p)
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                    for j in buckets[k &+ SIMD3(dx, dy, dz)] ?? [] where j > i { candidates.insert(SIMD2(i, j)) }
                } } }
            }
        }
        for pair in candidates.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
            do {
                let i = pair.x, j = pair.y
                let s = spans[i], t = spans[j]
                let di = simd_normalize(s.end - s.start), dj = simd_normalize(t.end - t.start)
                guard simd_length(simd_cross(di, dj)) < 0.035 else { continue }   // ~2°
                let ends = [(s.start, t.start), (s.start, t.end), (s.end, t.start), (s.end, t.end)]
                guard ends.contains(where: { simd_distance($0.0, $0.1) <= tol }) else { continue }
                guard distanceToLine(t.start, s.start, s.end) <= tol, distanceToLine(t.end, s.start, s.end) <= tol else { continue }
                parent[find(j)] = find(i)
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in spans.indices { groups[find(i), default: []].append(i) }
        // Runs in scene order of their first span.
        let orderedGroups = groups.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }

        struct RunGeometry { var origin: SIMD3<Double>; var dir: SIMD3<Double>; var minS: Double; var maxS: Double; var spans: [Int]; var profile: Double }
        var geometries: [RunGeometry] = []
        var runOfSpan: [Int: Int] = [:]
        for g in orderedGroups {
            let first = spans[g[0]]
            var dir = simd_normalize(first.end - first.start)
            // A stable direction: towards +X, else +Y.
            if dir.x < -1e-9 || (abs(dir.x) <= 1e-9 && dir.y < 0) { dir = -dir }
            let origin = first.start
            var lo = Double.infinity, hi = -Double.infinity, profile = 0.0
            for i in g {
                for p in [spans[i].start, spans[i].end] { let s = simd_dot(p - origin, dir); lo = min(lo, s); hi = max(hi, s) }
                profile = max(profile, spans[i].section.size)
            }
            for i in g { runOfSpan[i] = geometries.count }
            geometries.append(RunGeometry(origin: origin, dir: dir, minS: lo, maxS: hi, spans: g, profile: profile))
        }
        func along(_ p: SIMD3<Double>, _ r: RunGeometry) -> Double { simd_dot(p - r.origin, r.dir) - r.minS }

        // The run a node hangs under through its ancestors (nearest span ancestor).
        func runAbove(_ id: NodeID) -> Int? {
            for a in document.ancestorIDs(of: id) { if let s = spanIndex[a] { return runOfSpan[s] } }
            return nil
        }

        // Attach points to runs.
        var pointRun: [NodeID: Int] = [:]
        for id in supportIDs {
            if let r = runAbove(id) { pointRun[id] = r; continue }
            // A span under the point (MVR-style hierarchy: hoist → truss).
            if let r = document.descendantIDs(of: id).lazy.compactMap({ spanIndex[$0].flatMap { runOfSpan[$0] } }).first {
                pointRun[id] = r; continue
            }
            let p = (world[id] ?? document.node(id)!.transform).translation
            var best: (run: Int, distance: Double)?
            for (ri, r) in geometries.enumerated() {
                let s = simd_dot(p - r.origin, r.dir)
                guard s >= r.minS - tol, s <= r.maxS + tol else { continue }
                let onAxis = r.origin + s * r.dir
                let plan = simd_length(SIMD2(p.x - onAxis.x, p.y - onAxis.y))
                guard plan <= options.attachTolerance + r.profile / 2, p.z >= onAxis.z - 0.05 else { continue }
                if best == nil || plan < best!.distance { best = (ri, plan) }
            }
            if let best { pointRun[id] = best.run }
        }

        // Loads: items attached under spans or points.
        func weight(_ id: NodeID) -> Double? { itemByID[id]?.totalWeight }
        var runPoints = [[BeamStatics.PointLoad]](repeating: [], count: geometries.count)
        var runAttached = [Double](repeating: 0, count: geometries.count)
        var runMissing = [[NodeID]](repeating: [], count: geometries.count)
        var direct: [NodeID: Double] = [:]
        var directMissing: [NodeID: [NodeID]] = [:]
        var positionAttached = 0
        var unrigged: [NodeID] = []
        let supportSet = Set(supportIDs)
        for item in items where included(item.id) {
            let id = item.id
            if supportSet.contains(id) || spanIndex[id] != nil { continue }
            if item.node.kind.parametric.map({ TrussSection.resolve($0, catalog: catalog) != nil }) == true { continue }
            // Nearest carrier above: a span (load on the run) or a point (direct load).
            var carrier: (span: Int?, point: NodeID?) = (nil, nil)
            for a in document.ancestorIDs(of: id) {
                if let s = spanIndex[a] { carrier.span = s; break }
                if supportSet.contains(a) { carrier.point = a; break }
            }
            if let s = carrier.span, let r = runOfSpan[s] {
                let p = (world[id] ?? item.node.transform).translation
                let x = min(max(along(p, geometries[r]), 0), geometries[r].maxS - geometries[r].minS)
                if let w = weight(id) {
                    runPoints[r].append(BeamStatics.PointLoad(position: x, force: w)); runAttached[r] += w
                } else {
                    runMissing[r].append(id)
                }
            } else if let pt = carrier.point {
                if let w = weight(id) { direct[pt, default: 0] += w } else { directMissing[pt, default: []].append(id) }
            } else if item.isFlown {
                // Flown but not attached in the hierarchy (MVR imports, placed by position): on the
                // nearest run whose axis it hangs under or sits on, else reported as not rigged.
                let p = (world[id] ?? item.node.transform).translation
                var best: (run: Int, distance: Double, x: Double)?
                for (ri, r) in geometries.enumerated() {
                    let sAxis = simd_dot(p - r.origin, r.dir)
                    guard sAxis >= r.minS - tol, sAxis <= r.maxS + tol else { continue }
                    let onAxis = r.origin + sAxis * r.dir
                    let plan = simd_length(SIMD2(p.x - onAxis.x, p.y - onAxis.y))
                    guard plan <= options.attachTolerance + r.profile / 2,
                          p.z <= onAxis.z + r.profile + 0.1, p.z >= onAxis.z - options.hangDepth else { continue }
                    if best == nil || plan < best!.distance { best = (ri, plan, min(max(sAxis - r.minS, 0), r.maxS - r.minS)) }
                }
                if let best {
                    positionAttached += 1
                    if let w = weight(id) {
                        runPoints[best.run].append(BeamStatics.PointLoad(position: best.x, force: w)); runAttached[best.run] += w
                    } else {
                        runMissing[best.run].append(id)
                    }
                } else {
                    unrigged.append(id)
                }
            }
        }

        // Solve each run.
        var points: [NodeID: Point] = [:]
        for id in supportIDs {
            let node = document.node(id)!
            let rating = HoistRatings.workingLoadLimit(of: node)
            let product = StageItems.productID(of: node).flatMap { catalog.product(id: $0) }
            points[id] = Point(id: id, name: node.name, productID: StageItems.productID(of: node),
                               position: (world[id] ?? node.transform).translation, runIndex: pointRun[id], offsetAlongRun: nil,
                               continuousLoad: 0, segmentLoad: 0, directLoad: direct[id] ?? 0, designLoad: 0,
                               selfWeight: (product?.weight ?? 0) * Double(StageItems.units(of: node)),
                               workingLoadLimit: rating?.value, workingLoadLimitIsOverride: rating?.isOverride ?? false, status: .ok)
        }

        var runs: [Run] = []
        var issues: [Issue] = []
        var pointsOfRun = [[NodeID]](repeating: [], count: geometries.count)
        for id in supportIDs { if let r = pointRun[id] { pointsOfRun[r].append(id) } }
        for (ri, r) in geometries.enumerated() {
            var uniform: [BeamStatics.DistributedLoad] = []
            var trussWeight = 0.0
            var missing = runMissing[ri]
            var allowU: Double?, allowP: Double?
            for i in r.spans {
                let s = spans[i]
                let a = along(s.start, r), b = along(s.end, r)
                let len = abs(b - a)
                let fd = s.node.foreignData
                let cable = ProductionEstimate.number(ProductionEstimate.Key.cableAllowance, in: fd) ?? 0
                var perMetre = cable
                if let w = weight(s.id), len > 0 { perMetre += w / len; trussWeight += w } else { missing.append(s.id) }
                trussWeight += cable * len
                if perMetre > 0 { uniform.append(BeamStatics.DistributedLoad(start: a, end: b, intensity: perMetre)) }
                if let u = ProductionEstimate.number(ProductionEstimate.Key.allowableUniformLoad, in: fd), u > 0 { allowU = min(allowU ?? u, u) }
                if let p = ProductionEstimate.number(ProductionEstimate.Key.allowablePointLoad, in: fd), p > 0 { allowP = min(allowP ?? p, p) }
            }
            let ids = pointsOfRun[ri]
            let start = r.origin + r.minS * r.dir, end = r.origin + r.maxS * r.dir
            let offsets = ids.map { along(points[$0]!.position, r) }
            let result = BeamStatics.solve(supports: offsets, points: runPoints[ri], distributed: uniform)
            for (k, id) in ids.enumerated() {
                points[id]!.offsetAlongRun = offsets[k]
                points[id]!.continuousLoad = result.reactions[k]
                points[id]!.segmentLoad = result.segmentReactions[k]
            }
            // Bays between distinct point positions, and cantilevers.
            let length = r.maxS - r.minS
            var cuts = Array(Set(offsets.map { ($0 / BeamStatics.coincidenceTolerance).rounded() * BeamStatics.coincidenceTolerance })).sorted()
            cuts = cuts.map { min(max($0, 0), length) }
            var bays: [Bay] = []
            if !cuts.isEmpty {
                var edges = cuts
                if cuts.first! > 1e-6 { edges.insert(0, at: 0) }
                if cuts.last! < length - 1e-6 { edges.append(length) }
                for k in 0..<(edges.count - 1) where edges[k + 1] - edges[k] > 1e-9 {
                    let s = edges[k], e = edges[k + 1]
                    let cant = s < cuts.first! - 1e-9 || e > cuts.last! + 1e-9
                    let u = uniform.reduce(0.0) { $0 + max(0, min(e, $1.end) - max(s, $1.start)) * $1.intensity }
                    let inBay = runPoints[ri].filter { $0.position > s - 1e-9 && $0.position < e + 1e-9 }
                    bays.append(Bay(start: s, end: e, isCantilever: cant, uniformLoad: u,
                                    pointLoad: inBay.reduce(0) { $0 + $1.force }, largestPoint: inBay.map(\.force).max() ?? 0))
                }
            }
            var check: RatingCheck = .noRatingData
            if allowU != nil || allowP != nil {
                check = .withinRating
                for bay in bays where !bay.isCantilever {
                    if let u = allowU, bay.equivalentPerMetre > u + 1e-9 { check = .overRating }
                    if let p = allowP, bay.largestPoint > p + 1e-9 { check = .overRating }
                }
            }
            let touches = geometries.indices.contains { other in
                guard other != ri else { return false }
                let o = geometries[other]
                let oa = o.origin + o.minS * o.dir, ob = o.origin + o.maxS * o.dir
                for p in [start, end] {
                    let s = simd_dot(p - o.origin, o.dir)
                    if s >= o.minS - tol, s <= o.maxS + tol, simd_distance(p, o.origin + s * o.dir) <= tol + o.profile { return true }
                }
                for p in [oa, ob] {
                    let s = simd_dot(p - r.origin, r.dir)
                    if s >= r.minS - tol, s <= r.maxS + tol, simd_distance(p, r.origin + s * r.dir) <= tol + r.profile { return true }
                }
                return false
            }
            var status: Status = .ok
            switch result.kind {
            case .unsupported: status = .unstable; issues.append(.unsupportedRun(ri))
            case .unstable: status = .unstable; issues.append(.unstableRun(ri))
            default: break
            }
            if result.hasUplift { status = max(status, .uplift) }
            if check == .overRating { status = max(status, .overloaded); issues.append(.runOverRating(ri)) }
            if !missing.isEmpty { status = max(status, .incomplete); issues.append(.runIncomplete(ri, count: missing.count)) }
            if touches { issues.append(.jointIgnored(ri)) }
            let name = spans[r.spans[0]].node.name
            runs.append(Run(spanIDs: r.spans.map { spans[$0].id }, name: name, start: start, end: end, pointIDs: ids,
                            totalLoad: result.totalLoad, trussWeight: trussWeight, attachedWeight: runAttached[ri],
                            kind: result.kind, bays: bays, itemsWithoutWeight: missing, allowableUniform: allowU,
                            allowablePoint: allowP, ratingCheck: check, hasUplift: result.hasUplift, touchesOtherRun: touches,
                            status: status))
        }

        // Point status.
        for id in supportIDs {
            var p = points[id]!
            p.designLoad = max(p.continuousLoad, p.segmentLoad) + p.directLoad
            var status: Status = .ok
            let run = p.runIndex.map { runs[$0] }
            if let run, run.kind == .unstable { status = .unstable }
            if let run, run.hasUplift, p.continuousLoad < -BeamStatics.forceTolerance(run.totalLoad) {
                status = max(status, .uplift); issues.append(.uplift(id))
            }
            if let wll = p.workingLoadLimit {
                if p.designLoad > wll + 1e-9 { status = max(status, .overloaded); issues.append(.overloaded(id)) }
                else if p.designLoad >= options.cautionFraction * wll { status = max(status, .caution); issues.append(.nearLimit(id)) }
            } else {
                status = max(status, .noRating); issues.append(.noRating(id))
            }
            if run?.itemsWithoutWeight.isEmpty == false || directMissing[id] != nil { status = max(status, .incomplete) }
            if run == nil && p.directLoad == 0 && directMissing[id] == nil { issues.append(.idlePoint(id)) }
            p.status = status
            points[id] = p
        }
        if verticalSkipped > 0 { issues.append(.verticalSpansSkipped(count: verticalSkipped)) }
        if positionAttached > 0 { issues.append(.itemsAttachedByPosition(count: positionAttached)) }
        if !unrigged.isEmpty { issues.append(.flownItemsNotRigged(count: unrigged.count)) }
        self.unriggedFlownItems = unrigged

        self.points = supportIDs.map { points[$0]! }
        self.runs = runs
        self.issues = issues
    }
}
