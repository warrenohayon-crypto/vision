import Darwin
import Foundation
import Testing
@testable import VisionStageDMX

/// The socket layer on this Mac's loopback interface, on free ports (other agents may use the real
/// ones). Nothing leaves the machine: unicast goes to 127.0.0.1, multicast is pinned to lo0 with TTL 0.
@Suite(.serialized) struct ReceiverTests {
    static func freePort() -> UInt16 {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(fd) }
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return UInt16(bigEndian: a.sin_port)
    }

    struct Sender {
        let fd: Int32
        init(multicastOnLoopback: Bool = false) {
            fd = socket(AF_INET, SOCK_DGRAM, 0)
            if multicastOnLoopback {
                var lo = in_addr(s_addr: inet_addr("127.0.0.1"))
                setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &lo, socklen_t(MemoryLayout<in_addr>.size))
                var ttl: UInt8 = 0; setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, 1)
                var loop: UInt8 = 1; setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, 1)
            }
        }
        func send(_ bytes: [UInt8], to ip: String, port: UInt16) {
            var d = sockaddr_in(); d.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); d.sin_family = sa_family_t(AF_INET)
            d.sin_port = port.bigEndian; d.sin_addr = in_addr(s_addr: inet_addr(ip))
            _ = withUnsafePointer(to: &d) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        func close() { Darwin.close(fd) }
    }

    func waitFor(_ timeout: Double = 2, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    func configuration() -> DMXReceiver.Configuration {
        var c = DMXReceiver.Configuration()
        c.sACNPort = Self.freePort(); c.artNetPort = Self.freePort()
        c.interface = NetworkInterface(name: "lo0", address: "127.0.0.1", netmask: "255.0.0.0", isLoopback: true)
        c.pollReplyMaxDelay = 0
        return c
    }

    @Test func sACNUnicastAndLatency() async {
        let store = UniverseStore()
        let rx = DMXReceiver(store: store)
        let config = configuration()
        rx.start(config)
        defer { rx.stop() }
        #expect(rx.problems.isEmpty)
        let tx = Sender()
        defer { tx.close() }
        var latencies: [Double] = []
        for i in 1...20 {
            let before = store.generation
            let sent = UniverseStore.now()
            tx.send(SACN.dataPacket(universe: 1, slots: [UInt8(i), 0, 0], cid: UUID(), sourceName: "test", sequence: UInt8(i)),
                    to: "127.0.0.1", port: config.sACNPort)
            _ = await waitFor { store.generation != before }
            // The store stamps each change with the receive thread's clock (same clock as `sent`).
            if let stamped = store.snapshot().lastUpdate[1] { latencies.append(Double(stamped &- sent) / 1e6) }
        }
        #expect(store.snapshot().level(universe: 1, address: 1) == 20)
        latencies.sort()
        print("sACN unicast loopback, sendto → merged in store (ms): median \(latencies[latencies.count / 2]), max \(latencies.last!)")
        #expect(latencies.count == 20 && latencies[10] < 20)
    }

    @Test func sACNMulticastOnLoopback() async {
        let store = UniverseStore()
        let rx = DMXReceiver(store: store)
        var config = configuration()
        config.universes = [7]
        rx.start(config)
        defer { rx.stop() }
        #expect(rx.joinedUniverses == [7])
        #expect(rx.problems.isEmpty)
        let tx = Sender(multicastOnLoopback: true)
        defer { tx.close() }
        tx.send(SACN.dataPacket(universe: 7, slots: [42], cid: UUID(), sourceName: "mc", sequence: 1),
                to: SACN.multicastAddress(universe: 7), port: config.sACNPort)
        #expect(await waitFor { store.snapshot().level(universe: 7, address: 1) == 42 })
        rx.setUniverses([8])
        #expect(rx.joinedUniverses == [8])
    }

    @Test func artNetDmxAndPollReply() async throws {
        let store = UniverseStore()
        let rx = DMXReceiver(store: store)
        var config = configuration()
        config.universes = [1, 2]
        config.artNetReplyPort = Self.freePort()
        rx.start(config)
        defer { rx.stop() }

        // A "console" socket listening where the reply goes.
        let console = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(console) }
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_port = config.artNetReplyPort.bigEndian; a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(console, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(console, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let tx = Sender()
        defer { tx.close() }
        tx.send(ArtNet.pollPacket(), to: "127.0.0.1", port: config.artNetPort)
        var buf = [UInt8](repeating: 0, count: 512)
        let n = recv(console, &buf, buf.count, 0)
        #expect(n == 239)
        #expect(buf[8] == 0x00 && buf[9] == 0x21 && buf[200] == ArtNet.styleVisual)
        #expect(buf[173] == 2 && buf[190] == 1 && buf[191] == 2)          // announces universes 1 and 2
        #expect(Array(buf[10..<14]) == [127, 0, 0, 1])
        #expect(rx.counters.artPolls == 1)

        tx.send(ArtNet.dmxPacket(portAddress: 2, sequence: 1, data: [9, 8, 7, 6]), to: "127.0.0.1", port: config.artNetPort)
        #expect(await waitFor { store.snapshot().level(universe: 2, address: 3) == 7 })
        let status = store.status()
        #expect(status.first?.sources.first?.id.proto == .artNet)
    }

    @Test func busyPortIsReported() {
        // A plain socket (no SO_REUSEPORT) holding the port makes our bind fail; that is reported.
        let blocker = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(blocker) }
        let port = Self.freePort()
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian; a.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(blocker, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        let rx = DMXReceiver(store: UniverseStore())
        var config = configuration()
        config.sACNPort = port
        config.artNet = false
        rx.start(config)
        defer { rx.stop() }
        #expect(rx.problems.contains { if case .bind(.sACN, port, _) = $0 { true } else { false } })
    }

    @Test func interfacesIncludeLoopback() {
        #expect(NetworkInterface.list().contains { $0.isLoopback && $0.address == "127.0.0.1" })
        let lo = NetworkInterface(name: "lo0", address: "127.0.0.1", netmask: "255.0.0.0")
        #expect(lo.contains("127.4.5.6") && !lo.contains("10.0.0.1"))
    }
}
