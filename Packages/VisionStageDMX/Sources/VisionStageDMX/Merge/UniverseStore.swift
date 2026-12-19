import Foundation
import Synchronization

/// Per-universe DMX buffers fed by the receive thread and read once per rendered frame.
///
/// **Thread safety.** All state sits behind one `Mutex`. ``receive(_:now:)`` is called from the
/// socket thread; ``snapshot(now:)``, ``generation`` and ``status(now:)`` from the main actor. A
/// snapshot copies only the merged 512-byte buffers, so the lock is held for microseconds.
///
/// **Merge rules** (README.md has the decisions and what is unverified):
/// 1. Frames are dropped when their start code is neither 0x00 (levels) nor 0xDD (sACN per-address
///    priority), when they are out of sequence for their source (the sACN rule: a difference from
///    the last sequence in −19...0 is stale; Art-Net sequence 0 disables the check), and — only if
///    ``Configuration/acceptPreview`` is off — when they are sACN preview data.
/// 2. A source's levels and priority are kept per universe. sACN `Stream_Terminated` removes the
///    source at once; silence longer than the protocol's timeout removes it too.
/// 3. Each slot takes the value of the highest-priority source sourcing it (per-address priority
///    from 0xDD when that source sent one, 0 there meaning "not sourcing"; otherwise the packet
///    priority; Art-Net sources count as ``Configuration/artNetPriority``). Sources tied on priority
///    merge highest-takes-precedence (HTP).
/// 4. When the last source of a universe goes, the merged levels are held (the look on stage stays,
///    as a node holds its output); ``UniverseStatus/isLive`` turns false.
public final class UniverseStore: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// sACN data-loss timeout (E1.31 `E131_NETWORK_DATA_LOSS_TIMEOUT`, 2.5 s per R-07; UNVERIFIED).
        public var sACNTimeout: Double = 2.5
        /// Art-Net 4: "the failed source is held in the merge buffer for 10 seconds".
        public var artNetTimeout: Double = 10
        /// The priority Art-Net sources merge at against sACN sources.
        public var artNetPriority: UInt8 = 100
        /// Accept sACN preview data. On by default: VisionStage is a visualiser, which is what the
        /// option marks data for.
        public var acceptPreview = true
        public init() {}
    }

    public struct SourceStatus: Sendable, Equatable, Identifiable {
        public var id: DMXSourceID
        public var name: String
        public var address: String?
        public var priority: UInt8
        public var hasPerAddressPriority: Bool
        /// Packets per second over the last second.
        public var packetRate: Double
        public var secondsSinceLastPacket: Double
    }

    public struct UniverseStatus: Sendable, Equatable, Identifiable {
        public var id: Int { universe }
        public var universe: Int
        public var sources: [SourceStatus]
        /// Accepted level packets per second over the last second, all sources.
        public var packetRate: Double
        public var packetCount: Int
        public var droppedCount: Int
        /// At least one source is current.
        public var isLive: Bool
        public var secondsSinceLastPacket: Double
    }

    /// One frame's worth of merged levels.
    public struct Snapshot: Sendable {
        public var generation: UInt64
        /// Merged levels (512 bytes) per universe that has ever had data.
        public var levels: [Int: [UInt8]]
        /// When each universe last changed, `DispatchTime` nanoseconds.
        public var lastUpdate: [Int: UInt64]

        public func level(universe: Int, address: Int) -> UInt8? {
            guard let u = levels[universe], (1...512).contains(address) else { return nil }
            return u[address - 1]
        }
    }

    struct Source {
        var name: String
        var address: String?
        var priority: UInt8
        var levels: [UInt8] = []
        var perAddressPriority: [UInt8]?
        var lastSequence: UInt8?
        var lastSeen: UInt64
        var proto: DMXProtocol
        var rateWindowStart: UInt64
        var rateWindowCount = 0
        var rate: Double = 0
    }

    struct Universe {
        var sources: [DMXSourceID: Source] = [:]
        var merged = [UInt8](repeating: 0, count: 512)
        var lastUpdate: UInt64 = 0
        var lastPacket: UInt64 = 0
        var packetCount = 0
        var droppedCount = 0
        var rateWindowStart: UInt64 = 0
        var rateWindowCount = 0
        var rate: Double = 0
    }

    struct State {
        var configuration: Configuration
        var universes: [Int: Universe] = [:]
        var generation: UInt64 = 0
        var lastExpiry: UInt64 = 0
    }

    private let state: Mutex<State>

    public init(configuration: Configuration = Configuration()) {
        state = Mutex(State(configuration: configuration))
    }

    public var configuration: Configuration {
        get { state.withLock { $0.configuration } }
        set { state.withLock { $0.configuration = newValue } }
    }

    /// Increases whenever merged levels change (cheap to poll every frame).
    public var generation: UInt64 { state.withLock { $0.generation } }

    public static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Takes one frame. Returns whether it was accepted.
    @discardableResult
    public func receive(_ frame: DMXFrame, now: UInt64 = UniverseStore.now()) -> Bool {
        state.withLock { s in Self.receive(frame, now: now, state: &s) }
    }

    private static func receive(_ frame: DMXFrame, now: UInt64, state s: inout State) -> Bool {
        guard frame.universe >= 1 else { return false }
        let isNew = s.universes[frame.universe] == nil
        var u = s.universes[frame.universe] ?? Universe(rateWindowStart: now)
        defer { s.universes[frame.universe] = u }
        if frame.isTerminated {
            if u.sources.removeValue(forKey: frame.source) != nil, merge(&u) { u.lastUpdate = now; s.generation &+= 1 }
            return false
        }
        let config = s.configuration
        guard frame.startCode == 0x00 || (frame.startCode == 0xDD && frame.source.proto == .sACN),
              config.acceptPreview || !frame.isPreview else {
            u.droppedCount += 1
            return false
        }
        var src = u.sources[frame.source] ?? Source(name: frame.sourceName, address: frame.sourceAddress, priority: frame.priority,
                                                     lastSeen: now, proto: frame.source.proto, rateWindowStart: now)
        if frame.sequence != 0, let last = src.lastSequence, frame.startCode == 0 {
            let diff = Int(Int8(bitPattern: frame.sequence &- last))
            if diff <= 0 && diff > -20 {
                u.droppedCount += 1
                u.sources[frame.source] = src
                return false
            }
        }
        src.lastSeen = now
        src.name = frame.sourceName
        src.address = frame.sourceAddress ?? src.address
        if frame.startCode == 0xDD {
            src.perAddressPriority = Array(frame.slots.prefix(512))
        } else {
            if frame.sequence != 0 { src.lastSequence = frame.sequence }
            src.priority = frame.source.proto == .artNet ? config.artNetPriority : min(frame.priority, 200)
            src.levels = Array(frame.slots.prefix(512))
            tick(&src.rateWindowStart, &src.rateWindowCount, &src.rate, now: now)
            tick(&u.rateWindowStart, &u.rateWindowCount, &u.rate, now: now)
            u.packetCount += 1
            u.lastPacket = now
        }
        u.sources[frame.source] = src
        if merge(&u) || isNew {
            u.lastUpdate = now
            s.generation &+= 1
        }
        return true
    }

    /// Packets in the current one-second window, and the last full window's rate.
    private static func tick(_ start: inout UInt64, _ count: inout Int, _ rate: inout Double, now: UInt64) {
        count += 1
        let elapsed = now &- start
        if elapsed >= 1_000_000_000 {
            rate = Double(count) / (Double(elapsed) / 1e9)
            start = now
            count = 0
        }
    }

    /// Recomputes a universe's merged levels; returns whether they changed.
    static func merge(_ u: inout Universe) -> Bool {
        guard !u.sources.isEmpty else { return false }   // hold the last look
        var out = [UInt8](repeating: 0, count: 512)
        if u.sources.count == 1, let only = u.sources.values.first, only.perAddressPriority == nil {
            for i in 0..<min(only.levels.count, 512) { out[i] = only.levels[i] }
        } else {
            var best = [Int](repeating: -1, count: 512)
            for src in u.sources.values where !src.levels.isEmpty {
                for i in 0..<min(src.levels.count, 512) {
                    var p = Int(src.priority)
                    if let pap = src.perAddressPriority {
                        guard i < pap.count, pap[i] > 0 else { continue }
                        p = Int(pap[i])
                    }
                    let v = src.levels[i]
                    if p > best[i] { best[i] = p; out[i] = v } else if p == best[i], v > out[i] { out[i] = v }
                }
            }
        }
        guard out != u.merged else { return false }
        u.merged = out
        return true
    }

    /// Drops sources that have been silent longer than their protocol's timeout.
    @discardableResult
    public func expireSources(now: UInt64 = UniverseStore.now()) -> Int {
        state.withLock { s in Self.expire(now: now, state: &s) }
    }

    private static func expire(now: UInt64, state s: inout State) -> Int {
        var removed = 0
        let sacn = UInt64(s.configuration.sACNTimeout * 1e9), art = UInt64(s.configuration.artNetTimeout * 1e9)
        for key in Array(s.universes.keys) {
            var u = s.universes[key]!
            let before = u.sources.count
            u.sources = u.sources.filter { now &- $0.value.lastSeen <= ($0.value.proto == .sACN ? sacn : art) }
            guard u.sources.count != before else { continue }
            removed += before - u.sources.count
            if merge(&u) { u.lastUpdate = now; s.generation &+= 1 }
            s.universes[key] = u
        }
        s.lastExpiry = now
        return removed
    }

    /// The merged levels of every universe (call once per rendered frame). Expires silent sources
    /// first, at most ten times a second.
    public func snapshot(now: UInt64 = UniverseStore.now()) -> Snapshot {
        state.withLock { s in
            if now &- s.lastExpiry > 100_000_000 { _ = Self.expire(now: now, state: &s) }
            return Snapshot(generation: s.generation, levels: s.universes.mapValues(\.merged),
                            lastUpdate: s.universes.mapValues(\.lastUpdate))
        }
    }

    /// What the Live Input panel lists.
    public func status(now: UInt64 = UniverseStore.now()) -> [UniverseStatus] {
        state.withLock { s in
            let sacn = UInt64(s.configuration.sACNTimeout * 1e9), art = UInt64(s.configuration.artNetTimeout * 1e9)
            func rate(_ r: Double, _ start: UInt64, _ count: Int, _ last: UInt64) -> Double {
                let window = now &- start
                // A stream that stopped shows 0, not its last rate.
                if now &- last > 1_500_000_000 { return 0 }
                // A late status, or a new stream (no full window yet): the current window's rate.
                if window >= 1_000_000_000 || (r == 0 && window >= 100_000_000) { return Double(count) / (Double(window) / 1e9) }
                return r
            }
            return s.universes.keys.sorted().map { key in
                let u = s.universes[key]!
                let sources = u.sources.sorted { $0.key < $1.key }.map { id, src in
                    SourceStatus(id: id, name: src.name, address: src.address, priority: src.priority,
                                 hasPerAddressPriority: src.perAddressPriority != nil,
                                 packetRate: rate(src.rate, src.rateWindowStart, src.rateWindowCount, src.lastSeen),
                                 secondsSinceLastPacket: Double(now &- src.lastSeen) / 1e9)
                }
                let live = u.sources.values.contains { now &- $0.lastSeen <= ($0.proto == .sACN ? sacn : art) }
                return UniverseStatus(universe: key, sources: sources,
                                      packetRate: rate(u.rate, u.rateWindowStart, u.rateWindowCount, u.lastPacket),
                                      packetCount: u.packetCount, droppedCount: u.droppedCount, isLive: live,
                                      secondsSinceLastPacket: u.lastPacket == 0 ? .infinity : Double(now &- u.lastPacket) / 1e9)
            }
        }
    }

    /// Forgets every universe (when live input is switched off).
    public func reset() {
        state.withLock { s in
            s.universes.removeAll()
            s.generation &+= 1
        }
    }
}
