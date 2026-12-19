import Foundation
import Testing
@testable import VisionStageDMX

@Suite struct UniverseStoreTests {
    static let a = DMXSourceID(proto: .sACN, key: "A"), b = DMXSourceID(proto: .sACN, key: "B")
    static let s = UInt64(1_000_000_000)

    func frame(_ src: DMXSourceID, _ slots: [UInt8], priority: UInt8 = 100, seq: UInt8 = 0, start: UInt8 = 0,
               universe: Int = 1, terminated: Bool = false, preview: Bool = false) -> DMXFrame {
        DMXFrame(source: src, sourceName: src.key, universe: universe, priority: priority, sequence: seq, startCode: start,
                 slots: slots, isPreview: preview, isTerminated: terminated)
    }

    @Test func singleSourceAndSnapshot() {
        let store = UniverseStore()
        #expect(store.receive(frame(Self.a, [10, 20, 30]), now: 1))
        let snap = store.snapshot(now: 2)
        #expect(snap.level(universe: 1, address: 1) == 10 && snap.level(universe: 1, address: 3) == 30)
        #expect(snap.level(universe: 1, address: 4) == 0)
        #expect(snap.level(universe: 2, address: 1) == nil)
        #expect(snap.generation > 0)
    }

    @Test func zerosStillCountAsData() {
        let store = UniverseStore()
        store.receive(frame(Self.a, [0, 0]), now: 1)
        #expect(store.generation == 1)
        #expect(store.snapshot(now: 2).levels[1] != nil)
    }

    @Test func highestPriorityWins() {
        let store = UniverseStore()
        store.receive(frame(Self.a, [200, 200], priority: 100), now: 1)
        store.receive(frame(Self.b, [10, 0], priority: 150), now: 2)
        #expect(store.snapshot(now: 3).levels[1]!.prefix(2) == [10, 0])
    }

    @Test func equalPriorityMergesHTP() {
        let store = UniverseStore()
        store.receive(frame(Self.a, [200, 5, 0]), now: 1)
        store.receive(frame(Self.b, [10, 50]), now: 2)
        #expect(store.snapshot(now: 3).levels[1]!.prefix(3) == [200, 50, 0])
    }

    @Test func perAddressPriority() {
        let store = UniverseStore()
        store.receive(frame(Self.a, [100, 100, 100], priority: 100), now: 1)
        store.receive(frame(Self.b, [1, 2, 3], priority: 100), now: 1)
        // B: address 1 at 200 (wins though lower level), address 2 not sourced (0), address 3 at 50 (loses).
        store.receive(frame(Self.b, [200, 0, 50], start: 0xDD), now: 2)
        #expect(store.snapshot(now: 3).levels[1]!.prefix(3) == [1, 100, 100])
    }

    @Test func sequenceRule() {
        let store = UniverseStore()
        #expect(store.receive(frame(Self.a, [1], seq: 10), now: 1))
        #expect(!store.receive(frame(Self.a, [2], seq: 10), now: 2))       // duplicate
        #expect(!store.receive(frame(Self.a, [2], seq: 250), now: 3))      // 16 behind (wrapped)
        #expect(store.receive(frame(Self.a, [3], seq: 11), now: 4))
        #expect(store.receive(frame(Self.a, [4], seq: 200), now: 5))       // a jump back of more than 19: a restart
        #expect(store.snapshot(now: 6).level(universe: 1, address: 1) == 4)
        #expect(store.status(now: 6)[0].droppedCount == 2)
    }

    @Test func terminationAndTimeoutAndHold() {
        let store = UniverseStore()
        store.receive(frame(Self.a, [100]), now: 0)
        store.receive(frame(Self.b, [50], priority: 150), now: 0)
        #expect(store.snapshot(now: 1).level(universe: 1, address: 1) == 50)
        store.receive(frame(Self.b, [], terminated: true), now: 2)
        #expect(store.snapshot(now: 3).level(universe: 1, address: 1) == 100)
        // A goes silent: removed after 2.5 s; the last look is held, but the universe is no longer live.
        #expect(store.expireSources(now: 2 * Self.s) == 0)
        #expect(store.expireSources(now: 3 * Self.s) == 1)
        #expect(store.snapshot(now: 3 * Self.s).level(universe: 1, address: 1) == 100)
        #expect(store.status(now: 3 * Self.s)[0].isLive == false)
    }

    @Test func artNetTimeoutIsLonger() {
        let store = UniverseStore()
        let art = DMXSourceID.artNet(address: "10.0.0.9", physical: 0)
        store.receive(frame(art, [9]), now: 0)
        #expect(store.expireSources(now: 5 * Self.s) == 0)
        #expect(store.expireSources(now: 11 * Self.s) == 1)
    }

    @Test func startCodesAndPreview() {
        var config = UniverseStore.Configuration()
        config.acceptPreview = false
        let store = UniverseStore(configuration: config)
        #expect(!store.receive(frame(Self.a, [1], start: 0x17), now: 1))     // text packet
        #expect(!store.receive(frame(Self.a, [1], preview: true), now: 1))
        #expect(UniverseStore().receive(frame(Self.a, [1], preview: true), now: 1))   // accepted by default
    }

    @Test func packetRate() {
        let store = UniverseStore()
        for i in 0...44 { store.receive(frame(Self.a, [UInt8(i)], seq: UInt8(i + 1)), now: UInt64(i) * Self.s / 44) }
        let st = store.status(now: Self.s + 1)
        #expect(st[0].packetRate > 40 && st[0].packetRate < 48)
        #expect(st[0].sources[0].packetRate > 40)
        #expect(store.status(now: 4 * Self.s)[0].packetRate == 0)
    }

    @Test func concurrentReadersAndWriters() async {
        let store = UniverseStore()
        await withTaskGroup(of: Void.self) { g in
            for w in 0..<4 {
                g.addTask {
                    for i in 0..<2000 { store.receive(DMXFrame(source: DMXSourceID(proto: .sACN, key: "\(w)"), sourceName: "", universe: 1 + i % 8,
                                                               slots: [UInt8](repeating: UInt8(i % 256), count: 512))) }
                }
            }
            g.addTask { for _ in 0..<2000 { _ = store.snapshot() } }
        }
        #expect(store.snapshot().levels.count == 8)
    }
}
