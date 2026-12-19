import Darwin
import Foundation
import Synchronization

/// The thin socket layer: BSD UDP sockets for sACN (5568) and Art-Net (6454), one receive thread,
/// frames handed to a ``UniverseStore``. Everything protocol-specific is in the pure parsers.
///
/// - sACN: one socket bound to `INADDR_ANY:5568` receives unicast, plus one multicast membership per
///   universe in ``Configuration/universes`` (on the chosen interface, or the system's default).
///   Joining needs the multicast entitlement on iOS, iPadOS and visionOS (R-07, TN3179); when the
///   join fails the error is reported and unicast keeps working.
/// - Art-Net: one socket bound to `INADDR_ANY:6454` with `SO_BROADCAST`. ArtDmx is taken from anyone.
///   An ArtPoll is answered as a visualiser node (`StVisual`) after a random 0–1 s delay, unicast to
///   the poller, listing the patched universes (Art-Net 4: a console only unicasts ArtDmx to nodes
///   that announced the universe). Receiving the broadcast ArtPoll also needs the entitlement on
///   iOS-family devices; without it, set the console to unicast to this device's address.
///
/// Both sockets use `SO_REUSEADDR` and `SO_REUSEPORT`, so another app (a console's own visualiser)
/// can share the ports. With shared ports, the system gives each *unicast* datagram to one socket only.
public final class DMXReceiver: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var sACN = true
        public var artNet = true
        /// Join sACN multicast groups (otherwise sACN unicast only).
        public var multicast = true
        /// The interface to join groups on and to name in ArtPollReply; nil = the system's choice.
        public var interface: NetworkInterface?
        /// Patched universes: the sACN groups to join and the universes Art-Net announces.
        public var universes: Set<Int> = []
        public var artNetMapping: ArtNetUniverseMapping = .portAddressIsUniverse
        /// Ports (tests use free ports; the protocols' own are the defaults).
        public var sACNPort: UInt16 = SACN.port
        public var artNetPort: UInt16 = ArtNet.port
        /// Where ArtPollReply goes on the poller (Art-Net: always 6454).
        public var artNetReplyPort: UInt16 = ArtNet.port
        /// Longest random wait before an ArtPollReply (Art-Net 4: up to 1 s).
        public var pollReplyMaxDelay: Double = 1
        public var nodeShortName = "VisionStage"
        public var nodeLongName = "VisionStage previz"
        public init() {}
    }

    /// What went wrong, for the panel (the receiver keeps running with what works).
    public enum Problem: Sendable, Equatable {
        case socket(proto: DMXProtocol, errno: Int32)
        case bind(proto: DMXProtocol, port: UInt16, errno: Int32)
        case multicastJoin(universe: Int, errno: Int32)
        case send(errno: Int32)
    }

    public struct Counters: Sendable, Equatable {
        public var datagrams = 0
        public var malformed = 0
        public var artPolls = 0
        public var artPollReplies = 0
    }

    public let store: UniverseStore
    private struct State {
        var configuration = Configuration()
        var sacnFD: Int32 = -1
        var artFD: Int32 = -1
        var joined: Set<Int> = []
        var problems: [Problem] = []
        var counters = Counters()
        var running = false
        var wakePipe: (Int32, Int32) = (-1, -1)
    }
    private let state = Mutex(State())

    public init(store: UniverseStore) { self.store = store }

    deinit { stop() }

    public var isRunning: Bool { state.withLock { $0.running } }
    public var problems: [Problem] { state.withLock { $0.problems } }
    public var counters: Counters { state.withLock { $0.counters } }
    public var configuration: Configuration { state.withLock { $0.configuration } }
    public var joinedUniverses: Set<Int> { state.withLock { $0.joined } }

    /// Opens the sockets and starts the receive thread. Restarts if already running.
    public func start(_ configuration: Configuration) {
        stop()
        var problems: [Problem] = []
        var sacnFD: Int32 = -1, artFD: Int32 = -1
        if configuration.sACN {
            sacnFD = Self.openSocket(port: configuration.sACNPort, broadcast: false, proto: .sACN, problems: &problems)
        }
        if configuration.artNet {
            artFD = Self.openSocket(port: configuration.artNetPort, broadcast: true, proto: .artNet, problems: &problems)
        }
        var fds: [Int32] = [0, 0]
        pipe(&fds)
        for fd in fds { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        state.withLock { s in
            s.configuration = configuration
            s.sacnFD = sacnFD; s.artFD = artFD
            s.problems = problems
            s.joined = []
            s.counters = Counters()
            s.running = true
            s.wakePipe = (fds[0], fds[1])
        }
        if sacnFD >= 0 && configuration.multicast { updateMemberships() }
        // The thread owns these descriptors and closes them when it ends, so a datagram being
        // parsed never reads a closed (or reused) descriptor.
        let owned = (sacn: sacnFD, art: artFD, wakeRead: fds[0], wakeWrite: fds[1])
        let thread = Thread { [weak self] in
            self?.run(sacn: owned.sacn, art: owned.art, wake: owned.wakeRead)
            for fd in [owned.sacn, owned.art, owned.wakeRead, owned.wakeWrite] where fd >= 0 { close(fd) }
        }
        thread.name = "VisionStage DMX receive"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Changes the universes (re-joins sACN groups; later ArtPollReplies list the new set).
    public func setUniverses(_ universes: Set<Int>) {
        let changed = state.withLock { s -> Bool in
            guard s.configuration.universes != universes else { return false }
            s.configuration.universes = universes
            return s.running
        }
        if changed { updateMemberships() }
    }

    /// Stops receiving. The receive thread closes the sockets within one poll interval.
    public func stop() {
        let wakeWrite = state.withLock { s -> Int32 in
            let w = s.wakePipe.1
            s.running = false
            s.sacnFD = -1; s.artFD = -1; s.wakePipe = (-1, -1); s.joined = []
            return w
        }
        if wakeWrite >= 0 { var b: UInt8 = 1; _ = write(wakeWrite, &b, 1) }
    }

    // MARK: Sockets

    private static func openSocket(port: UInt16, broadcast: Bool, proto: DMXProtocol, problems: inout [Problem]) -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { problems.append(.socket(proto: proto, errno: errno)); return -1 }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        if broadcast { setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size)) }
        var size: Int32 = 4 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else {
            problems.append(.bind(proto: proto, port: port, errno: errno))
            close(fd)
            return -1
        }
        return fd
    }

    /// Joins the groups of the configured universes and leaves the others.
    private func updateMemberships() {
        state.withLock { s in
            guard s.sacnFD >= 0 else { return }
            let wanted: Set<Int> = s.configuration.multicast ? s.configuration.universes.filter { SACN.validUniverses.contains($0) } : []
            let iface = s.configuration.interface.flatMap { IPv4.parse($0.address) }.map { in_addr(s_addr: $0.bigEndian) }
                ?? in_addr(s_addr: INADDR_ANY)
            s.problems.removeAll { if case .multicastJoin = $0 { true } else { false } }
            for u in s.joined.subtracting(wanted) {
                var m = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(SACN.multicastAddress(universe: u))), imr_interface: iface)
                setsockopt(s.sacnFD, IPPROTO_IP, IP_DROP_MEMBERSHIP, &m, socklen_t(MemoryLayout<ip_mreq>.size))
                s.joined.remove(u)
            }
            for u in wanted.subtracting(s.joined).sorted() {
                var m = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(SACN.multicastAddress(universe: u))), imr_interface: iface)
                if setsockopt(s.sacnFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &m, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 {
                    s.joined.insert(u)
                } else {
                    s.problems.append(.multicastJoin(universe: u, errno: errno))
                }
            }
        }
    }

    // MARK: Receive loop

    private func run(sacn: Int32, art: Int32, wake: Int32) {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var pfds = [pollfd(fd: sacn, events: Int16(POLLIN), revents: 0), pollfd(fd: art, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
        while state.withLock({ $0.running && $0.wakePipe.0 == wake }) {
            for i in pfds.indices { pfds[i].revents = 0 }
            let n = poll(&pfds, nfds_t(pfds.count), 250)
            if n <= 0 { continue }
            if pfds[2].revents != 0 { break }
            for (i, fd) in [sacn, art].enumerated() where fd >= 0 && pfds[i].revents & Int16(POLLIN) != 0 {
                drain(fd, isSACN: i == 0, buffer: &buffer)
            }
        }
    }

    private func drain(_ fd: Int32, isSACN: Bool, buffer: inout [UInt8]) {
        while true {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { b in
                withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, b.baseAddress, b.count, 0, $0, &fromLen) } }
            }
            guard count > 0 else { return }
            let sender = IPv4.string(from.sin_addr)
            let now = UniverseStore.now()
            buffer.withUnsafeBytes { raw in
                let p = UnsafeRawBufferPointer(rebasing: raw[0..<count])
                if isSACN { handleSACN(p, sender: sender, now: now) } else { handleArtNet(p, sender: sender, now: now) }
            }
        }
    }

    private func handleSACN(_ p: UnsafeRawBufferPointer, sender: String, now: UInt64) {
        switch SACN.parse(p, sourceAddress: sender) {
        case .success(let frame):
            store.receive(frame, now: now)
            state.withLock { $0.counters.datagrams += 1 }
        case .failure(.notDataPacket):
            state.withLock { $0.counters.datagrams += 1 }   // sync / discovery: not used yet
        case .failure:
            state.withLock { $0.counters.datagrams += 1; $0.counters.malformed += 1 }
        }
    }

    private func handleArtNet(_ p: UnsafeRawBufferPointer, sender: String, now: UInt64) {
        switch ArtNet.parse(p) {
        case .success(.dmx(let pa, let sequence, let physical, let data)):
            let mapping = state.withLock { s -> ArtNetUniverseMapping in s.counters.datagrams += 1; return s.configuration.artNetMapping }
            let universe = mapping.universe(forPortAddress: pa)
            guard universe >= 1 else { return }
            store.receive(DMXFrame(source: .artNet(address: sender, physical: physical), sourceName: "Art-Net \(sender)",
                                   sourceAddress: sender, universe: universe, sequence: sequence, slots: data), now: now)
        case .success(.poll(_, let target)):
            state.withLock { $0.counters.datagrams += 1; $0.counters.artPolls += 1 }
            schedulePollReply(to: sender, target: target)
        case .success:
            state.withLock { $0.counters.datagrams += 1 }
        case .failure:
            state.withLock { $0.counters.datagrams += 1; $0.counters.malformed += 1 }
        }
    }

    // MARK: Art-Net node

    /// The replies this node sends to a poller at `pollerAddress` (exposed for tests).
    public func pollReplies(for pollerAddress: String, target: ClosedRange<UInt16>? = nil) -> [[UInt8]] {
        let (config, live) = state.withLock { ($0.configuration, $0.running) }
        guard live else { return [] }
        let receiving = Set(store.status().filter(\.isLive).compactMap { config.artNetMapping.portAddress(forUniverse: $0.universe) })
        var ports = config.universes.compactMap { config.artNetMapping.portAddress(forUniverse: $0) }
        if let target { ports = ports.filter { target.contains($0) }; if ports.isEmpty { return [] } }
        // Our address: the chosen interface, else the interface on the poller's subnet.
        let interfaces = NetworkInterface.list()
        let own = config.interface?.address
            ?? interfaces.first { $0.contains(pollerAddress) }?.address
            ?? interfaces.first { !$0.isLoopback }?.address ?? "127.0.0.1"
        let node = ArtNet.NodeInfo(ip: IPv4.octets(own), shortName: config.nodeShortName, longName: config.nodeLongName)
        return ArtNet.pollReplies(node: node, portAddresses: ports, receiving: receiving)
    }

    private func schedulePollReply(to poller: String, target: ClosedRange<UInt16>?) {
        let maxDelay = state.withLock { $0.configuration.pollReplyMaxDelay }
        let delay = maxDelay > 0 ? Double.random(in: 0...maxDelay) : 0
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.sendPollReplies(to: poller, target: target)
        }
    }

    private func sendPollReplies(to poller: String, target: ClosedRange<UInt16>?) {
        let replies = pollReplies(for: poller, target: target)
        state.withLock { s in
            guard s.running, s.artFD >= 0 else { return }
            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = s.configuration.artNetReplyPort.bigEndian
            dest.sin_addr = in_addr(s_addr: inet_addr(poller))
            for reply in replies {
                let r = withUnsafePointer(to: &dest) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(s.artFD, reply, reply.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                if r < 0 { s.problems.append(.send(errno: errno)) } else { s.counters.artPollReplies += 1 }
            }
        }
    }
}
