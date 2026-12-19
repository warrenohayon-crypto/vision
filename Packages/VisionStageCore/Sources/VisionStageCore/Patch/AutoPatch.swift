import Foundation

// Auto-patch (card L1-01): give a selection of fixtures the next free addresses, in a chosen
// order. `AutoPatch.plan` is pure, so the UI can preview it; `AutoPatchCommand` applies the same
// plan, computed against the document it is applied to.

/// The order in which fixtures receive addresses (and numbers, for renumbering).
public enum FixtureOrder: Sendable, Hashable {
    /// By fixture number, then fixture ID text in natural order ("A2" before "A12"), then document
    /// order. Fixtures without a number or ID come last.
    case fixtureID
    /// By world position, comparing `axes` in turn (positions within 1 mm count as equal), then
    /// document order.
    case position([PositionKey])
    /// As listed in the selection.
    case selection
    /// Scene pre-order.
    case document

    public enum Axis: Int, Sendable, Hashable { case x, y, z }

    public struct PositionKey: Sendable, Hashable {
        public var axis: Axis
        public var descending: Bool
        public init(_ axis: Axis, descending: Bool = false) { self.axis = axis; self.descending = descending }
    }

    /// Stage left to right (model X), then downstage to upstage (Y), then low to high (Z).
    public static var leftToRight: FixtureOrder { .position([PositionKey(.x), PositionKey(.y), PositionKey(.z)]) }
}

/// How the breaks of a multi-break fixture are placed.
public enum BreakLayout: String, Sendable, Hashable {
    /// One after the other, in break order, each in one piece (a break never straddles a universe).
    case sequential
    /// Break *n* at the same address as break 0, in universe + *n* (the usual layout for pixel-mapped
    /// fixtures with one DMX input per universe).
    case sameAddressNextUniverses
}

public struct AutoPatchOptions: Sendable, Hashable {
    /// The universe and address to start from.
    public var universe: Int
    public var startAddress: Int
    /// Free channels left after each fixture.
    public var gap: Int
    public var order: FixtureOrder
    public var breakLayout: BreakLayout
    /// When the current universe is full, continue in the next one (up to `lastUniverse`). If false,
    /// fixtures that do not fit are skipped with ``AutoPatchSkip/Reason/noSpace``.
    public var continueInNextUniverses: Bool
    /// The highest universe the planner may use (sACN allows 63,999; Art-Net 32,768).
    public var lastUniverse: Int
    /// Channels to assume for a break of unknown footprint. Nil skips such fixtures.
    public var assumedFootprint: Int?

    public init(universe: Int = 1, startAddress: Int = 1, gap: Int = 0, order: FixtureOrder = .fixtureID,
                breakLayout: BreakLayout = .sequential, continueInNextUniverses: Bool = true,
                lastUniverse: Int = 63_999, assumedFootprint: Int? = nil) {
        self.universe = universe; self.startAddress = startAddress; self.gap = gap; self.order = order
        self.breakLayout = breakLayout; self.continueInNextUniverses = continueInNextUniverses
        self.lastUniverse = lastUniverse; self.assumedFootprint = assumedFootprint
    }
}

/// A fixture the planner did not patch, and why. Its current patch is left as it is, and its
/// channels stay reserved, unless the reason is ``Reason/noSpace`` (see ``AutoPatchPlan``).
public struct AutoPatchSkip: Sendable, Hashable {
    public enum Reason: Sendable, Hashable {
        case notAFixture
        /// A break of the fixture has no known footprint (and no `assumedFootprint` was given).
        case unknownFootprint(dmxBreak: Int, UnknownFootprintReason)
        /// A break needs more than 512 channels, or more than fit after `startAddress` without
        /// continuing into the next universes.
        case footprintTooLarge(dmxBreak: Int, channels: Int)
        /// No free range was found up to `lastUniverse`.
        case noSpace
    }
    public var nodeID: NodeID
    public var reason: Reason
    public init(nodeID: NodeID, reason: Reason) { self.nodeID = nodeID; self.reason = reason }
}

/// The result of planning: the new patch of every planned fixture, in the order they were placed.
public struct AutoPatchPlan: Sendable, Equatable {
    /// Placed fixtures, in placement order.
    public var order: [NodeID]
    /// The new patch of each placed fixture, plus `nil` for fixtures skipped with
    /// ``AutoPatchSkip/Reason/noSpace`` (their old channels were already given away, so they are
    /// unpatched rather than left overlapping).
    public var patches: [NodeID: DMXPatch?]
    public var skipped: [AutoPatchSkip]

    public init(order: [NodeID] = [], patches: [NodeID: DMXPatch?] = [:], skipped: [AutoPatchSkip] = []) {
        self.order = order; self.patches = patches; self.skipped = skipped
    }

    public var isComplete: Bool { skipped.isEmpty }
}

public enum PatchError: Error, Equatable, Sendable {
    case notAFixture(NodeID)
    case invalidAddress(DMXAddress)
    case invalidOptions
    /// Auto-patch would change nothing: every fixture was skipped.
    case nothingToPatch([AutoPatchSkip])
}

public enum AutoPatch {
    /// Plans an auto-patch of `nodeIDs`. Throws only for invalid options; problems with individual
    /// fixtures are listed in ``AutoPatchPlan/skipped``.
    ///
    /// Channels used by fixtures outside the selection are never reused. Fixtures in the selection
    /// release their current channels first, except skipped ones, which keep theirs reserved.
    public static func plan(_ nodeIDs: [NodeID], in document: StageDocument, options: AutoPatchOptions,
                            footprints: PatchFootprints = PatchFootprints()) throws -> AutoPatchPlan {
        let size = DMXAddress.channelsPerUniverse
        guard options.universe >= 1, (1...size).contains(options.startAddress), options.gap >= 0,
              options.lastUniverse >= options.universe, (options.assumedFootprint ?? 1) >= 1 else {
            throw PatchError.invalidOptions
        }
        var cache = FootprintCache(footprints, document)
        var skipped: [AutoPatchSkip] = []

        // 1. Resolve the fixtures and their breaks.
        struct Item { var id: NodeID; var fixture: FixtureData; var breaks: [(dmxBreak: Int, channels: Int)] }
        var items: [Item] = []
        var seen: Set<NodeID> = []
        for id in nodeIDs where seen.insert(id).inserted {
            guard let f = document.node(id)?.kind.fixture else {
                skipped.append(AutoPatchSkip(nodeID: id, reason: .notAFixture)); continue
            }
            let resolved = cache.resolve(f)
            var breakNumbers = resolved.breaks
            if breakNumbers.isEmpty {
                let patched = Set((f.patch?.addresses ?? []).map(\.dmxBreak).filter { $0 >= 0 })
                breakNumbers = patched.isEmpty ? [0] : patched.sorted()
            }
            var breaks: [(Int, Int)] = []
            var skip: AutoPatchSkip.Reason?
            for b in breakNumbers {
                let fp = resolved.footprint(b)
                guard let channels = fp.channels ?? options.assumedFootprint else {
                    skip = .unknownFootprint(dmxBreak: b, fp.unknownReason ?? .noFixtureType); break
                }
                let room = options.continueInNextUniverses ? size : size - options.startAddress + 1
                if channels > room { skip = .footprintTooLarge(dmxBreak: b, channels: channels); break }
                breaks.append((b, channels))
            }
            if let skip { skipped.append(AutoPatchSkip(nodeID: id, reason: skip)); continue }
            items.append(Item(id: id, fixture: f, breaks: breaks))
        }

        // 2. Occupied channels: every scene fixture outside the planned set (skipped ones included).
        let planned = Set(items.map(\.id))
        var occupied = Occupancy()
        for (node, f) in document.fixtures() where !planned.contains(node.id) {
            let resolved = cache.resolve(f)
            for a in f.patch?.addresses ?? [] where a.isValid {
                let channels = resolved.footprint(a.dmxBreak).channels ?? 1
                occupied.insert(universe: a.universe, a.address...min(a.address + channels - 1, size))
            }
        }

        // 3. Order.
        let sorted = order(items.map(\.id), fixtures: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.fixture) }),
                           by: options.order, in: document)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        // 4. Place.
        var plan = AutoPatchPlan(order: [], patches: [:], skipped: skipped)
        var cursor = (universe: options.universe, address: options.startAddress)
        var exhausted = false
        for id in sorted {
            let item = byID[id]!
            guard !exhausted, let placed = place(item.breaks, from: &cursor, occupied: &occupied, options: options) else {
                exhausted = true
                plan.skipped.append(AutoPatchSkip(nodeID: id, reason: .noSpace))
                if item.fixture.patch != nil { plan.patches[id] = .some(nil) }
                continue
            }
            plan.order.append(id)
            plan.patches[id] = DMXPatch(addresses: placed)
        }
        return plan
    }

    /// Places one fixture's breaks at or after `cursor`; on success advances the cursor past the
    /// fixture (plus the gap) and marks the channels used.
    private static func place(_ breaks: [(dmxBreak: Int, channels: Int)], from cursor: inout (universe: Int, address: Int),
                              occupied: inout Occupancy, options: AutoPatchOptions) -> [DMXAddress]? {
        let size = DMXAddress.channelsPerUniverse
        var u = cursor.universe, a = cursor.address
        var result: [DMXAddress] = []
        var end = (universe: u, address: a)

        switch options.breakLayout {
        case .sequential:
            for (b, channels) in breaks {
                guard let start = occupied.firstFree(universe: &u, from: a, channels: channels, options: options) else { return nil }
                occupied.insert(universe: u, start...(start + channels - 1))
                result.append(DMXAddress(dmxBreak: b, universe: u, address: start))
                a = start + channels
                end = (u, a)
            }
        case .sameAddressNextUniverses:
            let span = (breaks.map(\.dmxBreak).max() ?? 0) - (breaks.map(\.dmxBreak).min() ?? 0)
            let base = breaks.map(\.dmxBreak).min() ?? 0
            search: while true {
                guard let start = occupied.firstFree(universe: &u, from: a, channels: breaks.first!.channels, options: options),
                      u + span <= options.lastUniverse else { return nil }
                for (b, channels) in breaks.dropFirst() {
                    let range = start...(start + channels - 1)
                    if range.upperBound > size || !occupied.isFree(universe: u + b - base, range) {
                        a = start + 1
                        continue search
                    }
                }
                for (b, channels) in breaks { occupied.insert(universe: u + b - base, start...(start + channels - 1)) }
                result = breaks.map { DMXAddress(dmxBreak: $0.dmxBreak, universe: u + $0.dmxBreak - base, address: start) }
                end = (u, start + breaks[0].channels)
                break
            }
        }
        cursor = end
        cursor.address += options.gap
        if cursor.address > size {
            if options.continueInNextUniverses { cursor = (cursor.universe + 1, 1) }
            // Without continuing, a later fixture simply finds no space.
        }
        return result
    }

    /// Fixtures in the requested order. Ties fall back to scene order, then node ID, so the result
    /// is deterministic.
    static func order(_ ids: [NodeID], fixtures: [NodeID: FixtureData], by order: FixtureOrder,
                      in document: StageDocument) -> [NodeID] {
        var documentIndex: [NodeID: Int] = [:]
        let wanted = Set(ids)
        for (i, id) in document.sceneNodeIDs().enumerated() where wanted.contains(id) { documentIndex[id] = i }
        let selectionIndex = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        func docOrder(_ a: NodeID, _ b: NodeID) -> Bool {
            let x = documentIndex[a] ?? Int.max, y = documentIndex[b] ?? Int.max
            return x != y ? x < y : selectionIndex[a]! < selectionIndex[b]!
        }
        switch order {
        case .selection:
            return ids
        case .document:
            return ids.sorted(by: docOrder)
        case .fixtureID:
            return ids.sorted { a, b in
                let fa = fixtures[a], fb = fixtures[b]
                switch (fa?.fixtureIDNumeric, fb?.fixtureIDNumeric) {
                case let (x?, y?) where x != y: return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                let ta = fa?.fixtureID?.trimmingCharacters(in: .whitespaces) ?? ""
                let tb = fb?.fixtureID?.trimmingCharacters(in: .whitespaces) ?? ""
                if ta.isEmpty != tb.isEmpty { return !ta.isEmpty }
                if ta != tb {
                    let r = ta.localizedStandardCompare(tb)
                    if r != .orderedSame { return r == .orderedAscending }
                    return ta < tb
                }
                return docOrder(a, b)
            }
        case .position(let keys):
            let worlds = document.worldTransforms()
            func q(_ id: NodeID) -> SIMD3<Double> { worlds[id]?.translation ?? .zero }
            func mm(_ v: Double) -> Int { Int((v * 1000).rounded()) }
            let positions = Dictionary(uniqueKeysWithValues: ids.map { ($0, q($0)) })
            return ids.sorted { a, b in
                let pa = positions[a]!, pb = positions[b]!
                for key in keys {
                    let x = mm(pa[key.axis.rawValue]), y = mm(pb[key.axis.rawValue])
                    if x != y { return key.descending ? x > y : x < y }
                }
                return docOrder(a, b)
            }
        }
    }
}

/// Used channel ranges per universe, sorted and disjoint after each insert.
struct Occupancy {
    private var ranges: [Int: [ClosedRange<Int>]] = [:]

    mutating func insert(universe: Int, _ range: ClosedRange<Int>) {
        var list = ranges[universe] ?? []
        // Index of the first range that ends at or after range.lowerBound − 1.
        var lo = 0, hi = list.count
        while lo < hi { let mid = (lo + hi) / 2; if list[mid].upperBound < range.lowerBound - 1 { lo = mid + 1 } else { hi = mid } }
        var merged = range
        var end = lo
        while end < list.count, list[end].lowerBound <= merged.upperBound + 1 {
            merged = min(merged.lowerBound, list[end].lowerBound)...max(merged.upperBound, list[end].upperBound)
            end += 1
        }
        list.replaceSubrange(lo..<end, with: [merged])
        ranges[universe] = list
    }

    func isFree(universe: Int, _ range: ClosedRange<Int>) -> Bool {
        guard let list = ranges[universe] else { return true }
        var lo = 0, hi = list.count
        while lo < hi { let mid = (lo + hi) / 2; if list[mid].upperBound < range.lowerBound { lo = mid + 1 } else { hi = mid } }
        return lo == list.count || list[lo].lowerBound > range.upperBound
    }

    /// The first address ≥ `from` in `universe` (or a later universe, when allowed) where `channels`
    /// free channels fit without crossing 512. Updates `universe` to where it was found.
    func firstFree(universe: inout Int, from: Int, channels: Int, options: AutoPatchOptions) -> Int? {
        let size = DMXAddress.channelsPerUniverse
        var start = from
        while universe <= options.lastUniverse {
            if let list = ranges[universe] {
                var lo = 0, hi = list.count
                while lo < hi { let mid = (lo + hi) / 2; if list[mid].upperBound < start { lo = mid + 1 } else { hi = mid } }
                var i = lo
                while i < list.count, list[i].lowerBound <= start + channels - 1 {
                    start = max(start, list[i].upperBound + 1)
                    i += 1
                }
            }
            if start + channels - 1 <= size { return start }
            guard options.continueInNextUniverses else { return nil }
            universe += 1
            start = 1
        }
        return nil
    }
}
