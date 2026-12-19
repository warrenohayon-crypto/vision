import Foundation
import Testing
@testable import VisionStageDMX

@Suite struct SACNTests {
    let cid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    @Test func roundTrip() throws {
        var slots = [UInt8](repeating: 0, count: 512)
        slots[0] = 255; slots[511] = 7
        let p = SACN.dataPacket(universe: 300, slots: slots, cid: cid, sourceName: "Console A", priority: 150, sequence: 9)
        #expect(p.count == 638)
        let f = try SACN.parse(p, sourceAddress: "10.0.0.5").get()
        #expect(f.universe == 300 && f.priority == 150 && f.sequence == 9 && f.startCode == 0)
        #expect(f.sourceName == "Console A" && f.sourceAddress == "10.0.0.5")
        #expect(f.source == .sACN(cid: cid))
        #expect(f.slots.count == 512 && f.slots[0] == 255 && f.slots[511] == 7)
        #expect(!f.isPreview && !f.isTerminated)
    }

    /// A packet laid out by hand from the R-07 offset table (not by our builder), so the parser is
    /// checked against the documented layout and not only against itself.
    @Test func parsesHandBuiltPacket() throws {
        var p = [UInt8](repeating: 0, count: 126 + 4)
        p[0] = 0x00; p[1] = 0x10                                      // preamble
        for (i, b) in Array("ASC-E1.17".utf8).enumerated() { p[4 + i] = b }
        p[16] = 0x70; p[17] = UInt8(p.count - 16)                     // root flags+length
        p[21] = 0x04                                                  // root vector: data
        for i in 0..<16 { p[22 + i] = UInt8(i) }                      // CID
        p[38] = 0x70; p[39] = UInt8(p.count - 38); p[43] = 0x02       // framing
        for (i, b) in Array("Eos".utf8).enumerated() { p[44 + i] = b }
        p[108] = 100; p[111] = 42; p[112] = 0x80                      // priority, sequence, preview
        p[113] = 0x00; p[114] = 0x01                                  // universe 1
        p[115] = 0x70; p[116] = UInt8(p.count - 115)
        p[117] = 0x02; p[118] = 0xa1; p[122] = 0x01                   // DMP vector, type, increment
        p[124] = 5                                                    // start code + 4 slots
        p[125] = 0x00; p[126] = 10; p[127] = 20; p[128] = 30; p[129] = 40
        let f = try SACN.parse(p).get()
        #expect(f.universe == 1 && f.sequence == 42 && f.isPreview && f.sourceName == "Eos")
        #expect(f.slots == [10, 20, 30, 40])
        #expect(f.source.key == UUID(uuid: (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)).uuidString)
    }

    @Test func rejectsMalformed() {
        let good = SACN.dataPacket(universe: 1, slots: [1, 2, 3], cid: cid, sourceName: "x", sequence: 1)
        #expect(SACN.parse(Array(good.prefix(100))) == .failure(.tooShort))
        var bad = good; bad[4] = UInt8(ascii: "X")
        #expect(SACN.parse(bad) == .failure(.notACN))
        bad = good; bad[21] = 8
        #expect(SACN.parse(bad) == .failure(.notDataPacket(rootVector: 8)))
        bad = good; bad[118] = 0
        #expect(SACN.parse(bad) == .failure(.badDMP))
        bad = good; bad.append(0)                                     // lengths no longer match
        #expect(SACN.parse(bad) == .failure(.badLength))
        bad = SACN.dataPacket(universe: 64_000, slots: [1], cid: cid, sourceName: "x", sequence: 1)
        #expect(SACN.parse(bad) == .failure(.badUniverse(64_000)))
    }

    @Test func truncationAndNoiseNeverCrash() {
        let good = SACN.dataPacket(universe: 1, slots: [UInt8](repeating: 9, count: 512), cid: cid, sourceName: "x", sequence: 1)
        for n in 0..<good.count { _ = SACN.parse(Array(good.prefix(n))) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var p = good
            for _ in 0..<4 { p[Int.random(in: 0..<p.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            _ = SACN.parse(p)
            _ = ArtNet.parse(p)
        }
    }

    @Test func multicastAddress() {
        #expect(SACN.multicastAddress(universe: 1) == "239.255.0.1")
        #expect(SACN.multicastAddress(universe: 300) == "239.255.1.44")
        #expect(SACN.multicastAddress(universe: 63_999) == "239.255.249.255")
    }
}

@Suite struct ArtNetTests {
    @Test func dmxRoundTrip() throws {
        let p = ArtNet.dmxPacket(portAddress: 0x1234, sequence: 5, physical: 2, data: [1, 2, 3])
        #expect(p.count == 18 + 4)                                    // padded to an even length
        #expect(p[8] == 0x00 && p[9] == 0x50)                         // OpDmx, low byte first
        #expect(p[14] == 0x34 && p[15] == 0x12)                       // SubUni, Net
        guard case .dmx(let pa, let seq, let phys, let data) = try ArtNet.parse(p).get() else { Issue.record(); return }
        #expect(pa == 0x1234 && seq == 5 && phys == 2 && data == [1, 2, 3, 0])
    }

    @Test func pollAndTargetedPoll() throws {
        #expect(try ArtNet.parse(ArtNet.pollPacket()).get() == .poll(flags: 0, target: nil))
        var p = ArtNet.pollPacket(flags: 0x20)
        p[14] = 0; p[15] = 20; p[16] = 0; p[17] = 10                  // top 20, bottom 10
        #expect(try ArtNet.parse(p).get() == .poll(flags: 0x20, target: 10...20))
    }

    @Test func rejectsShortOrForeign() {
        #expect(ArtNet.parse([1, 2, 3]) == .failure(.tooShort))
        #expect(ArtNet.parse(Array("Art-Nat\0xxxxxxxxx".utf8)) == .failure(.notArtNet))
        var p = ArtNet.dmxPacket(portAddress: 1, sequence: 1, data: [1, 2])
        p[17] = 200                                                    // claims more data than sent
        #expect(ArtNet.parse(p) == .failure(.badLength))
    }

    /// ArtPollReply byte offsets against the Art-Net 4 table (Release V1.4, revision 1.4dp).
    @Test func pollReplyLayout() throws {
        let node = ArtNet.NodeInfo(ip: (192, 168, 1, 40), shortName: "VisionStage", longName: "VisionStage previz", mac: [1, 2, 3, 4, 5, 6])
        let replies = ArtNet.pollReplies(node: node, portAddresses: [0x0101, 0x0102, 0x0103], receiving: [0x0102])
        #expect(replies.count == 1)
        let r = replies[0]
        #expect(r.count == 239)
        #expect(Array(r[0..<8]) == Array("Art-Net".utf8) + [0])
        #expect(r[8] == 0x00 && r[9] == 0x21)                          // OpPollReply 0x2100, low byte first
        #expect(Array(r[10..<14]) == [192, 168, 1, 40])
        #expect(r[14] == 0x36 && r[15] == 0x19)                        // Port 0x1936, low byte first
        #expect(r[18] == 0x01 && r[19] == 0x00)                        // NetSwitch, SubSwitch
        #expect(String(decoding: r[26..<37], as: UTF8.self) == "VisionStage" && r[37] == 0)
        #expect(String(decoding: r[44..<62], as: UTF8.self) == "VisionStage previz")
        #expect(r[108] == UInt8(ascii: "#"))                           // NodeReport
        #expect(r[172] == 0 && r[173] == 3)                            // NumPorts
        #expect(Array(r[174..<178]) == [0x80, 0x80, 0x80, 0])          // PortTypes: output from Art-Net, DMX512
        #expect(Array(r[182..<186]) == [0, 0x80, 0, 0])                // GoodOutputA
        #expect(Array(r[190..<194]) == [1, 2, 3, 0])                   // SwOut
        #expect(r[200] == 0x06)                                        // Style StVisual
        #expect(Array(r[201..<207]) == [1, 2, 3, 4, 5, 6])             // MAC
        #expect(Array(r[207..<211]) == [192, 168, 1, 40])              // BindIp
        #expect(r[211] == 1)                                           // BindIndex
        #expect(r[212] & 0x08 != 0)                                    // Status2: 15-bit Port-Address
        #expect(Array(r[229..<239]) == [UInt8](repeating: 0, count: 10))   // filler
    }

    @Test func pollRepliesGroupByNetSubnetAndFour() {
        let node = ArtNet.NodeInfo(ip: (10, 0, 0, 2))
        let pas: [UInt16] = [1, 2, 3, 4, 5, 6, 0x10, 0x200]
        let replies = ArtNet.pollReplies(node: node, portAddresses: pas)
        // 1–4, 5–6 (same Net/Sub-Net 0:0), 0x10 (Sub-Net 1), 0x200 (Net 2).
        #expect(replies.count == 4)
        #expect(replies.map { $0[211] } == [1, 2, 3, 4])
        #expect(replies.map { $0[173] } == [4, 2, 1, 1])
        #expect(replies[2][19] == 1 && replies[2][190] == 0)
        #expect(replies[3][18] == 2 && replies[3][19] == 0)
        #expect(ArtNet.pollReplies(node: node, portAddresses: []).count == 1)
    }

    @Test func universeMapping() {
        #expect(ArtNetUniverseMapping.portAddressIsUniverse.universe(forPortAddress: 1) == 1)
        #expect(ArtNetUniverseMapping.portAddressIsUniverse.portAddress(forUniverse: 1) == 1)
        #expect(ArtNetUniverseMapping.portAddressZeroIsUniverseOne.universe(forPortAddress: 0) == 1)
        #expect(ArtNetUniverseMapping.portAddressZeroIsUniverseOne.portAddress(forUniverse: 1) == 0)
        #expect(ArtNetUniverseMapping.portAddressIsUniverse.portAddress(forUniverse: 40_000) == nil)
    }
}
