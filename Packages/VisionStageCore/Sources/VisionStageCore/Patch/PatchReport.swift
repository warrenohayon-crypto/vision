import Foundation

// The DMX patch as a table of rows, its conflicts and the usage of each universe (card L1-01).
// Everything here is derived from `FixtureData.patch`, `modeName` and the GDTF library; nothing
// is stored. Issues are codes plus parameters, never sentences, so the app can localize them.

/// One DMX break of one fixture: the unit the patch is made of.
public struct PatchSlot: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var nodeID: NodeID
    /// Patch numbering, from 0 (MVR `Address@break`).
    public var dmxBreak: Int

    public init(_ nodeID: NodeID, dmxBreak: Int = 0) { self.nodeID = nodeID; self.dmxBreak = dmxBreak }

    public static func < (a: PatchSlot, b: PatchSlot) -> Bool {
        a.nodeID != b.nodeID ? a.nodeID < b.nodeID : a.dmxBreak < b.dmxBreak
    }
    public var description: String { "\(nodeID.uuidString.prefix(8))/\(dmxBreak)" }
}

/// One row of the patch sheet: a fixture's break, patched or not.
public struct PatchEntry: Sendable, Hashable, Identifiable {
    /// Rows are unique per slot except when a fixture lists the same break twice (an error,
    /// reported as ``PatchIssue/duplicateBreak(_:)``); `index` tells those rows apart.
    public struct ID: Sendable, Hashable {
        public var slot: PatchSlot
        public var index: Int
        public init(slot: PatchSlot, index: Int) { self.slot = slot; self.index = index }
    }

    public var id: ID { ID(slot: slot, index: index) }
    public var slot: PatchSlot
    public var index: Int
    public var nodeID: NodeID { slot.nodeID }
    public var dmxBreak: Int { slot.dmxBreak }
    /// The patched address, nil for a break the mode defines but the patch does not list.
    public var address: DMXAddress?
    public var footprint: ResolvedFootprint
    /// Display fields, copied for the sheet.
    public var name: String
    public var fixtureID: String?
    public var fixtureIDNumeric: Int?
    public var modeName: String?
    public var multipatchParentID: NodeID?

    public init(slot: PatchSlot, index: Int = 0, address: DMXAddress?, footprint: ResolvedFootprint, name: String = "",
                fixtureID: String? = nil, fixtureIDNumeric: Int? = nil, modeName: String? = nil, multipatchParentID: NodeID? = nil) {
        self.slot = slot; self.index = index; self.address = address; self.footprint = footprint; self.name = name
        self.fixtureID = fixtureID; self.fixtureIDNumeric = fixtureIDNumeric; self.modeName = modeName
        self.multipatchParentID = multipatchParentID
    }

    public var isPatched: Bool { address != nil }
    public var universe: Int? { address?.universe }
    /// 1-based over all universes (`(universe − 1) × 512 + address`), nil if unpatched or invalid.
    /// Universes so large that the absolute address would overflow `Int` give nil too.
    public var absoluteAddress: Int? {
        guard let a = address, a.isValid else { return nil }
        let (base, overflow) = (a.universe - 1).multipliedReportingOverflow(by: DMXAddress.channelsPerUniverse)
        return overflow ? nil : base + a.address
    }
    /// The last channel the break uses in its universe (may exceed 512: see
    /// ``PatchIssue/exceedsUniverse(_:universe:address:footprint:)``). Nil if unpatched, invalid or
    /// of unknown footprint.
    public var lastChannel: Int? {
        guard let a = address, a.isValid, let c = footprint.channels else { return nil }
        return a.address + c - 1
    }
}

/// A patch problem. Codes and parameters only; ``code`` is a stable key for localization.
public enum PatchIssue: Sendable, Hashable {
    /// `slot`'s channels overlap `other`'s in `universe`; `channels` is the shared range.
    /// Reported once per offending slot (against the slot reaching furthest before it), so a pile of
    /// fixtures on one address gives one issue per fixture, not one per pair.
    case overlap(PatchSlot, with: PatchSlot, universe: Int, channels: ClosedRange<Int>)
    /// The break starts at `address` and needs `footprint` channels, which run past channel 512.
    case exceedsUniverse(PatchSlot, universe: Int, address: Int, footprint: Int)
    /// Universe below 1, address outside 1…512 (address 0 included), or a negative break.
    case invalidAddress(PatchSlot, universe: Int, address: Int)
    /// The break is patched but its channel count is unknown; it is treated as one channel when
    /// checking overlaps.
    case unknownFootprint(PatchSlot, reason: UnknownFootprintReason)
    /// The fixture's patch lists this break more than once.
    case duplicateBreak(PatchSlot)
    /// Several fixtures share a fixture number (``FixtureData/fixtureIDNumeric``). Multipatch
    /// fixtures sharing their parent's number are not counted.
    case duplicateFixtureNumber(Int, nodes: [NodeID])
    /// Several fixtures share a fixture ID text (``FixtureData/fixtureID``, compared trimmed).
    case duplicateFixtureID(String, nodes: [NodeID])

    public enum Code: String, Sendable, Hashable, CaseIterable {
        case overlap = "patch.overlap"
        case exceedsUniverse = "patch.exceedsUniverse"
        case invalidAddress = "patch.invalidAddress"
        case unknownFootprint = "patch.unknownFootprint"
        case duplicateBreak = "patch.duplicateBreak"
        case duplicateFixtureNumber = "patch.duplicateFixtureNumber"
        case duplicateFixtureID = "patch.duplicateFixtureID"
    }

    public enum Severity: String, Sendable, Hashable, Comparable {
        case warning, error
        public static func < (a: Severity, b: Severity) -> Bool { a == .warning && b == .error }
    }

    public var code: Code {
        switch self {
        case .overlap: .overlap
        case .exceedsUniverse: .exceedsUniverse
        case .invalidAddress: .invalidAddress
        case .unknownFootprint: .unknownFootprint
        case .duplicateBreak: .duplicateBreak
        case .duplicateFixtureNumber: .duplicateFixtureNumber
        case .duplicateFixtureID: .duplicateFixtureID
        }
    }

    public var severity: Severity { code == .unknownFootprint ? .warning : .error }

    /// Every fixture the issue concerns (for highlighting), sorted.
    public var nodeIDs: [NodeID] {
        switch self {
        case .overlap(let a, let b, _, _): a.nodeID == b.nodeID ? [a.nodeID] : [a.nodeID, b.nodeID].sorted()
        case .exceedsUniverse(let s, _, _, _), .invalidAddress(let s, _, _), .unknownFootprint(let s, _), .duplicateBreak(let s):
            [s.nodeID]
        case .duplicateFixtureNumber(_, let nodes), .duplicateFixtureID(_, let nodes): nodes
        }
    }
}

/// One break occupying channels in a universe, for the patch sheet's universe view.
public struct UniverseOccupant: Sendable, Hashable {
    public var slot: PatchSlot
    /// Clamped to 1…512.
    public var channels: ClosedRange<Int>
    /// False when the footprint is unknown and the occupant is drawn as one channel.
    public var footprintKnown: Bool

    public init(slot: PatchSlot, channels: ClosedRange<Int>, footprintKnown: Bool = true) {
        self.slot = slot; self.channels = channels; self.footprintKnown = footprintKnown
    }
}

/// The used and free channels of one universe.
public struct UniverseUsage: Sendable, Hashable, Identifiable {
    public var id: Int { universe }
    public var universe: Int
    /// Sorted by first channel, then slot.
    public var occupants: [UniverseOccupant]
    /// Merged, sorted, disjoint.
    public var used: [ClosedRange<Int>]
    /// The complement of `used` in 1…512.
    public var free: [ClosedRange<Int>]

    public init(universe: Int, occupants: [UniverseOccupant], used: [ClosedRange<Int>], free: [ClosedRange<Int>]) {
        self.universe = universe; self.occupants = occupants; self.used = used; self.free = free
    }

    public var usedChannelCount: Int { used.reduce(0) { $0 + $1.count } }
    public var freeChannelCount: Int { DMXAddress.channelsPerUniverse - usedChannelCount }
    public var hasUnknownFootprints: Bool { occupants.contains { !$0.footprintKnown } }
    /// The largest free block, for "where does a 40-channel fixture still fit?".
    public var largestFreeBlock: Int { free.map(\.count).max() ?? 0 }
}

/// The whole patch of a document: rows, issues and universe usage. Build it with
/// ``StageDocument/patchReport(footprints:)``.
public struct PatchReport: Sendable {
    /// Scene fixtures in document order; per fixture, its breaks in order (the union of the mode's
    /// breaks and the patched ones; break 0 alone for an unpatched fixture of unknown mode).
    public var entries: [PatchEntry]
    /// Sorted by severity (errors first), then code, then fixtures.
    public var issues: [PatchIssue]
    /// Every universe with at least one valid patched break, by universe number.
    public var universes: [UniverseUsage]

    /// An empty report by default (for initial UI state and previews).
    public init(entries: [PatchEntry] = [], issues: [PatchIssue] = [], universes: [UniverseUsage] = []) {
        self.entries = entries; self.issues = issues; self.universes = universes
    }

    public var hasErrors: Bool { issues.contains { $0.severity == .error } }

    /// Issues that concern one fixture.
    public func issues(for nodeID: NodeID) -> [PatchIssue] { issues.filter { $0.nodeIDs.contains(nodeID) } }
    public func usage(ofUniverse universe: Int) -> UniverseUsage? { universes.first { $0.universe == universe } }
}

extension StageDocument {
    /// Builds the patch report for the scene's fixtures (fixtures inside symbol definitions are not
    /// patched individually and are left out). Linear apart from one sort per universe.
    public func patchReport(footprints: PatchFootprints = PatchFootprints()) -> PatchReport {
        var cache = FootprintCache(footprints, self)
        var entries: [PatchEntry] = []
        var issues: [PatchIssue] = []
        let fixtures = self.fixtures()
        entries.reserveCapacity(fixtures.count)

        for (node, f) in fixtures {
            let resolved = cache.resolve(f)
            let patched = f.patch?.addresses ?? []
            var counts: [Int: Int] = [:]
            for a in patched { counts[a.dmxBreak, default: 0] += 1 }
            var breaks = Set(resolved.breaks).union(counts.keys)
            if breaks.isEmpty { breaks = [0] }
            for b in breaks.sorted() {
                let slot = PatchSlot(node.id, dmxBreak: b)
                let footprint = resolved.footprint(b)
                func row(_ address: DMXAddress?, _ index: Int) -> PatchEntry {
                    PatchEntry(slot: slot, index: index, address: address, footprint: footprint, name: node.name,
                               fixtureID: f.fixtureID, fixtureIDNumeric: f.fixtureIDNumeric, modeName: f.modeName,
                               multipatchParentID: f.multipatchParentID)
                }
                let addresses = patched.filter { $0.dmxBreak == b }
                if addresses.isEmpty { entries.append(row(nil, 0)); continue }
                if addresses.count > 1 { issues.append(.duplicateBreak(slot)) }
                for (i, a) in addresses.enumerated() { entries.append(row(a, i)) }
            }
        }

        // Per-entry checks, and the ranges to sweep per universe.
        struct Range { var start: Int; var end: Int; var slot: PatchSlot; var known: Bool; var order: Int }
        var byUniverse: [Int: [Range]] = [:]
        for (order, e) in entries.enumerated() {
            guard let a = e.address else { continue }
            guard a.isValid else {
                issues.append(.invalidAddress(e.slot, universe: a.universe, address: a.address))
                continue
            }
            var channels = 1
            switch e.footprint {
            case .known(let c, _): channels = c
            case .unknown(let reason): issues.append(.unknownFootprint(e.slot, reason: reason))
            }
            // A footprint from a damaged file can be Int.max (or ≤ 0): keep the arithmetic in range.
            let span = min(max(channels, 1), DMXAddress.channelsPerUniverse * 2)
            let end = a.address + span - 1
            if end > DMXAddress.channelsPerUniverse {
                issues.append(.exceedsUniverse(e.slot, universe: a.universe, address: a.address, footprint: channels))
            }
            byUniverse[a.universe, default: []].append(
                Range(start: a.address, end: min(end, DMXAddress.channelsPerUniverse), slot: e.slot,
                      known: e.footprint.channels != nil, order: order))
        }

        // Overlaps: sort by start and sweep, keeping the range that reaches furthest so far.
        var universes: [UniverseUsage] = []
        for universe in byUniverse.keys.sorted() {
            var ranges = byUniverse[universe]!
            ranges.sort { $0.start != $1.start ? $0.start < $1.start : $0.order < $1.order }
            var reach: Range?
            var used: [ClosedRange<Int>] = []
            for r in ranges {
                if let m = reach, r.start <= m.end, !(m.slot == r.slot) {
                    issues.append(.overlap(r.slot, with: m.slot, universe: universe, channels: r.start...min(r.end, m.end)))
                }
                if reach == nil || r.end > reach!.end { reach = r }
                if let last = used.last, r.start <= last.upperBound + 1 {
                    used[used.count - 1] = last.lowerBound...max(last.upperBound, r.end)
                } else {
                    used.append(r.start...r.end)
                }
            }
            var free: [ClosedRange<Int>] = []
            var next = 1
            for u in used {
                if u.lowerBound > next { free.append(next...(u.lowerBound - 1)) }
                next = u.upperBound + 1
            }
            if next <= DMXAddress.channelsPerUniverse { free.append(next...DMXAddress.channelsPerUniverse) }
            universes.append(UniverseUsage(
                universe: universe,
                occupants: ranges.map { UniverseOccupant(slot: $0.slot, channels: $0.start...$0.end, footprintKnown: $0.known) },
                used: used, free: free))
        }

        issues += duplicateIDIssues(fixtures)
        issues.sort(by: Self.issueOrder)
        return PatchReport(entries: entries, issues: issues, universes: universes)
    }

    /// The root of a fixture's multipatch chain (itself if it is not a multipatch child).
    func multipatchRoot(_ id: NodeID) -> NodeID {
        var current = id
        var seen: Set<NodeID> = [id]
        while let parent = nodes[current]?.kind.fixture?.multipatchParentID, nodes[parent]?.kind.fixture != nil,
              seen.insert(parent).inserted {
            current = parent
        }
        return current
    }

    private func duplicateIDIssues(_ fixtures: [(node: StageNode, fixture: FixtureData)]) -> [PatchIssue] {
        var numbers: [Int: [NodeID]] = [:]
        var texts: [String: [NodeID]] = [:]
        for (node, f) in fixtures {
            if let n = f.fixtureIDNumeric { numbers[n, default: []].append(node.id) }
            if let t = f.fixtureID?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                texts[t, default: []].append(node.id)
            }
        }
        func isDuplicate(_ ids: [NodeID]) -> Bool {
            guard ids.count > 1 else { return false }
            return Set(ids.map(multipatchRoot)).count > 1
        }
        var issues: [PatchIssue] = []
        for (n, ids) in numbers where isDuplicate(ids) { issues.append(.duplicateFixtureNumber(n, nodes: ids.sorted())) }
        for (t, ids) in texts where isDuplicate(ids) { issues.append(.duplicateFixtureID(t, nodes: ids.sorted())) }
        return issues
    }

    static func issueOrder(_ a: PatchIssue, _ b: PatchIssue) -> Bool {
        if a.severity != b.severity { return a.severity > b.severity }
        if a.code != b.code {
            let all = PatchIssue.Code.allCases
            return all.firstIndex(of: a.code)! < all.firstIndex(of: b.code)!
        }
        return a.sortKey < b.sortKey
    }
}

extension PatchIssue {
    /// A deterministic order within one code: universe and channel first where there is one.
    fileprivate var sortKey: SortKey {
        switch self {
        case .overlap(let s, _, let u, let c): SortKey(universe: u, channel: c.lowerBound, slot: s, text: "")
        case .exceedsUniverse(let s, let u, let a, _), .invalidAddress(let s, let u, let a): SortKey(universe: u, channel: a, slot: s, text: "")
        case .unknownFootprint(let s, _), .duplicateBreak(let s): SortKey(universe: 0, channel: 0, slot: s, text: "")
        case .duplicateFixtureNumber(let n, let ids): SortKey(universe: n, channel: 0, slot: ids.first.map { PatchSlot($0) }, text: "")
        case .duplicateFixtureID(let t, let ids): SortKey(universe: 0, channel: 0, slot: ids.first.map { PatchSlot($0) }, text: t)
        }
    }

    fileprivate struct SortKey: Comparable {
        var universe: Int, channel: Int, slot: PatchSlot?, text: String
        static func < (a: SortKey, b: SortKey) -> Bool {
            if a.universe != b.universe { return a.universe < b.universe }
            if a.channel != b.channel { return a.channel < b.channel }
            if a.text != b.text { return a.text < b.text }
            switch (a.slot, b.slot) {
            case let (x?, y?): return x < y
            case (nil, _?): return true
            default: return false
            }
        }
    }
}
