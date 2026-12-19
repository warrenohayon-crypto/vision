import Foundation
import Testing
import VisionStageCore
@testable import VisionStageDMX

/// A moving head mode like a real GDTF (built as data; the GDTF reading itself is tested in the
/// interchange package): 16-bit pan/tilt, dimmer, shutter, RGB, a colour wheel, zoom.
enum TestLayouts {
    static let mover = DMXModeLayout(modeName: "Standard", channels: [
        .init(dmxBreak: 1, offsets: [1, 2], attribute: "Pan", functions: [.init(attribute: "Pan", dmxFrom: 0, physicalFrom: -270, physicalTo: 270)]),
        .init(dmxBreak: 1, offsets: [3, 4], attribute: "Tilt", functions: [.init(attribute: "Tilt", dmxFrom: 0, physicalFrom: -135, physicalTo: 135)]),
        .init(dmxBreak: 1, offsets: [5], attribute: "Dimmer", functions: [.init(attribute: "Dimmer", dmxFrom: 0, physicalFrom: 0, physicalTo: 100)]),
        .init(dmxBreak: 1, offsets: [6], attribute: "Shutter1", functions: [
            .init(name: "Closed", attribute: "Shutter1", dmxFrom: 0),
            .init(name: "Open", attribute: "Shutter1", dmxFrom: 20),
            .init(name: "Strobe", attribute: "Shutter1Strobe", dmxFrom: 64, physicalFrom: 1, physicalTo: 20),
        ]),
        .init(dmxBreak: 1, offsets: [7], attribute: "ColorAdd_R", functions: [.init(attribute: "ColorAdd_R", dmxFrom: 0)]),
        .init(dmxBreak: 1, offsets: [8], attribute: "ColorAdd_G", functions: [.init(attribute: "ColorAdd_G", dmxFrom: 0)]),
        .init(dmxBreak: 1, offsets: [9], attribute: "ColorAdd_B", functions: [.init(attribute: "ColorAdd_B", dmxFrom: 0)]),
        .init(dmxBreak: 1, offsets: [10], attribute: "Zoom", functions: [.init(attribute: "Zoom", dmxFrom: 0, physicalFrom: 5, physicalTo: 45)]),
    ])

    static let wheelSpot = DMXModeLayout(modeName: "Wheel", channels: [
        .init(dmxBreak: 1, offsets: [1], attribute: "Dimmer", functions: [.init(attribute: "Dimmer", dmxFrom: 0)]),
        .init(dmxBreak: 1, offsets: [2], attribute: "Color1", functions: [
            .init(name: "Wheel", attribute: "Color1", dmxFrom: 0, wheel: "Color1", sets: [
                .init(name: "Open", dmxFrom: 0, wheelSlotIndex: 1), .init(name: "Red", dmxFrom: 10, wheelSlotIndex: 2),
            ]),
        ]),
        .init(dmxBreak: 2, offsets: [1], attribute: "ColorSub_C", functions: [.init(attribute: "ColorSub_C", dmxFrom: 0)]),
    ], wheels: ["Color1": [.init(name: "Open", color: CIEColor(x: 0.3127, y: 0.329)), .init(name: "Red", color: CIEColor(x: 0.64, y: 0.33))]])
}

@Suite struct FixtureEvaluatorTests {
    /// Levels from a dictionary keyed by absolute address in universe 1.
    func levels(_ values: [Int: UInt8], universe: Int = 1) -> FixtureEvaluator.Levels {
        { u, a in u == universe ? (values[a] ?? 0) : nil }
    }

    let at10 = [1: DMXAddress(universe: 1, address: 10)]

    @Test func moverAttributes() throws {
        // Pan 0x8000 = centre → 0°, tilt 0xFFFF → +135°, dimmer 50 %, shutter open, red 255 green 128, zoom 255.
        let v: [Int: UInt8] = [10: 0x80, 11: 0x00, 12: 0xff, 13: 0xff, 14: 128, 15: 30, 16: 255, 17: 128, 18: 0, 19: 255]
        let s = try #require(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: at10, levels: levels(v)))
        #expect(abs(s.pan! - 0.004) < 0.01)
        #expect(abs(s.tilt! - 135) < 1e-9)
        #expect(abs(s.intensity - 128.0 / 255) < 1e-6)                // dimmer 0–100 normalised; red at full
        #expect(s.color! == SIMD3(1, 128.0 / 255, 0))
        #expect(s.beamAngle == 45)
        #expect(s.shutter == .open)
    }

    @Test func shutterClosedAndStrobe() throws {
        var v: [Int: UInt8] = [14: 255, 15: 5, 16: 255]
        #expect(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: at10, levels: levels(v))?.shutter == .closed)
        v[15] = 255
        let s = try #require(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: at10, levels: levels(v)))
        #expect(s.shutter == .strobe(hz: 20))
        #expect(s.isAnimated)
        #expect(s.output(at: 0.001) == s.intensity && s.output(at: 0.04) == 0)
    }

    @Test func colourMixAtZeroIsDark() throws {
        let s = try #require(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: at10, levels: levels([14: 255, 15: 30])))
        #expect(s.intensity == 0)
    }

    @Test func colourWheelSubtractiveAndSecondBreak() throws {
        let addresses = [1: DMXAddress(universe: 1, address: 1), 2: DMXAddress(dmxBreak: 1, universe: 2, address: 1)]
        func lv(_ u1: [Int: UInt8], _ u2: [Int: UInt8]?) -> FixtureEvaluator.Levels {
            { u, a in u == 1 ? (u1[a] ?? 0) : (u == 2 ? u2.map { $0[a] ?? 0 } : nil) }
        }
        let red = try #require(FixtureEvaluator.state(layout: TestLayouts.wheelSpot, addresses: addresses, levels: lv([1: 255, 2: 12], nil)))
        #expect(red.color!.x == 1 && red.color!.y < 0.1 && red.intensity == 1)   // break 2 has no data: wheel only
        let cyan = try #require(FixtureEvaluator.state(layout: TestLayouts.wheelSpot, addresses: addresses, levels: lv([1: 255, 2: 0], [1: 255])))
        #expect(cyan.color!.x == 0 || cyan.intensity < 0.05)            // white through full cyan: no red left
    }

    @Test func noDataNoState() {
        #expect(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: at10, levels: { _, _ in nil }) == nil)
    }

    @Test func universeSpill() throws {
        // A fixture at 510 in universe 1: its channels from 3 on are in universe 2 (absolute addressing).
        let lv: FixtureEvaluator.Levels = { u, a in u == 1 ? 0x80 : (u == 2 && a == 3 ? 255 : 0) }
        let s = try #require(FixtureEvaluator.state(layout: TestLayouts.mover, addresses: [1: DMXAddress(universe: 1, address: 510)], levels: lv))
        #expect(s.intensity == 0)            // the dimmer (offset 5) is universe 2 address 2, at 0
    }

    @Test func defaultProfiles() {
        #expect(DefaultProfile.layout(channels: 8, shape: .movingHead).channels.map(\.attribute)
                == ["Pan", "Tilt", "Dimmer", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B", "Shutter1", "Zoom"])
        #expect(DefaultProfile.layout(channels: 3, shape: .ledPar).channels.map(\.attribute) == ["ColorAdd_R", "ColorAdd_G", "ColorAdd_B"])
        #expect(DefaultProfile.layout(channels: 1, shape: .parCan).channels.map(\.attribute) == ["Dimmer"])
        #expect(DefaultProfile.layout(channels: 20, shape: nil).channels.count == 6)
        let pan = DefaultProfile.layout(channels: 2, shape: .movingHead)
        let s = FixtureEvaluator.state(layout: pan, addresses: [1: DMXAddress(universe: 1, address: 1)], levels: { _, a in a == 1 ? 255 : 0 })
        #expect(s?.pan == 270 && s?.tilt == -135 && s?.intensity == 1)
    }
}

@Suite struct LiveFixtureMapTests {
    @Test func bindingsAndSkips() throws {
        var doc = StageDocument()
        let type = GDTFFixtureType(name: "Mover", manufacturer: "Test", fileName: "mover.gdtf", modes: [.init(name: "Standard")])
        let lost = GDTFFixtureType(name: "Lost", manufacturer: "Test", fileName: "lost.gdtf")
        doc.fixtureTypes.upsert(type)
        doc.fixtureTypes.upsert(lost)
        func add(_ name: String, _ f: FixtureData) throws -> NodeID {
            let n = StageNode(name: name, kind: .fixture(f))
            try doc.insert(n)
            return n.id
        }
        let mover = try add("Mover 1", FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "standard",
                                                     patch: DMXPatch(universe: 3, address: 1), fixtureID: "101"))
        let badMode = try add("Mover 2", FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: "Extended", patch: DMXPatch(universe: 3, address: 20)))
        let missing = try add("Lost 1", FixtureData(gdtf: GDTFReference(fixtureTypeID: lost.id), patch: DMXPatch(universe: 3, address: 40)))
        let par = try add("Par 1", FixtureData(patch: DMXPatch(universe: 4, address: 1), catalogProductID: "robe-megapointe"))
        let noCount = try add("Par 2", FixtureData(patch: DMXPatch(universe: 4, address: 20), catalogProductID: "unknown-product"))
        _ = try add("Spare", FixtureData(catalogProductID: "robe-megapointe"))

        let map = LiveFixtureMap.build(document: doc, gdtfLayouts: [type.id: [TestLayouts.mover]],
                                       channelCounts: ["robe-megapointe": 8], catalog: .bundled)
        #expect(Set(map.bindings.map(\.nodeID)) == [mover, par])
        #expect(map.bindings.first { $0.nodeID == mover }?.label == "101")
        #expect(map.bindings.first { $0.nodeID == par }?.source == .defaultProfile(channels: 8))
        #expect(map.bindings.first { $0.nodeID == par }?.layout.channels.first?.attribute == "Pan")   // MegaPointe is a moving head
        #expect(Set(map.skipped.map(\.nodeID)) == [badMode, missing, noCount])
        #expect(map.skipped.first { $0.nodeID == missing }?.reason == .gdtfMissing(fileName: "lost.gdtf"))
        #expect(map.skipped.first { $0.nodeID == badMode }?.reason == .modeNotFound(mode: "Extended"))
        #expect(map.skipped.first { $0.nodeID == noCount }?.reason == .noChannelCount(productID: "unknown-product"))
        #expect(map.unpatchedCount == 1)
        #expect(map.universes == [3, 4])

        // States through a store snapshot.
        let store = UniverseStore()
        var slots = [UInt8](repeating: 0, count: 512)
        slots[4] = 255; slots[5] = 30; slots[6] = 255                  // dimmer, shutter open, red
        store.receive(DMXFrame(source: .sACN(cid: UUID()), sourceName: "t", universe: 3, slots: slots))
        let states = map.states(store.snapshot())
        #expect(states.keys.sorted() == [mover])                       // universe 4 has no data
        #expect(states[mover]?.intensity == 1)
    }
}
