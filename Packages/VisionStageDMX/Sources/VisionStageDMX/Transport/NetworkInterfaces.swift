import Darwin
import Foundation

/// An IPv4 network interface the receiver can listen on.
public struct NetworkInterface: Sendable, Hashable, Identifiable, Codable {
    public var id: String { name }
    /// BSD name (`en0`, `en7`, `lo0` …). Shown to the user, never assumed (TN3179: Wi-Fi is not always `en0`).
    public var name: String
    public var address: String
    public var netmask: String
    public var broadcast: String?
    public var isLoopback: Bool
    public var supportsMulticast: Bool

    public init(name: String, address: String, netmask: String, broadcast: String? = nil, isLoopback: Bool = false,
                supportsMulticast: Bool = true) {
        self.name = name; self.address = address; self.netmask = netmask; self.broadcast = broadcast
        self.isLoopback = isLoopback; self.supportsMulticast = supportsMulticast
    }

    /// Whether `ip` is on this interface's subnet.
    public func contains(_ ip: String) -> Bool {
        guard let a = IPv4.parse(address), let m = IPv4.parse(netmask), let x = IPv4.parse(ip) else { return false }
        return a & m == x & m
    }

    /// Up IPv4 interfaces, loopback last.
    public static func list() -> [NetworkInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [NetworkInterface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0, let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            guard let address = IPv4.string(sa) else { continue }
            let mask = ifa.pointee.ifa_netmask.flatMap(IPv4.string) ?? "255.255.255.255"
            let broadcast = flags & IFF_BROADCAST != 0 ? ifa.pointee.ifa_dstaddr.flatMap(IPv4.string) : nil
            out.append(NetworkInterface(name: name, address: address, netmask: mask, broadcast: broadcast,
                                        isLoopback: flags & IFF_LOOPBACK != 0, supportsMulticast: flags & IFF_MULTICAST != 0))
        }
        return out.sorted { ($0.isLoopback ? 1 : 0, $0.name) < ($1.isLoopback ? 1 : 0, $1.name) }
    }
}

/// IPv4 helpers (host byte order integers).
enum IPv4 {
    static func parse(_ s: String) -> UInt32? {
        var a = in_addr()
        guard inet_pton(AF_INET, s, &a) == 1 else { return nil }
        return UInt32(bigEndian: a.s_addr)
    }

    static func string(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        guard sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { string($0.pointee.sin_addr) }
    }

    static func string(_ a: in_addr) -> String {
        var a = a
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func octets(_ s: String) -> (UInt8, UInt8, UInt8, UInt8) {
        let v = parse(s) ?? 0
        return (UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff))
    }
}
