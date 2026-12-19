// dmx-send: a small sACN / Art-Net test sender for this Mac (card L2-01), adapted from the R-07
// spike. By default it only talks to this machine: unicast goes to 127.0.0.1, and multicast is
// pinned to the loopback interface with TTL 0 so nothing leaves the Mac (pass --iface/--dest to
// reach a real network on purpose).
//
//   swift run dmx-send --universe 1 --set 1=128,2=128,5=255 --seconds 2
//   swift run dmx-send --mode multicast --universe 1 --sweep 1 --seconds 5
//   swift run dmx-send --proto artnet --universe 1 --set 5=255
//   swift run dmx-send --proto artnet --poll            (sends an ArtPoll, prints the replies)
//
// --stamp writes the sender's monotonic clock (DispatchTime nanoseconds, big-endian) into slots
// 505...512 of every packet, so a receiver on the same Mac can measure latency.
import Darwin
import Foundation
import VisionStageDMX

struct Options {
    var proto = "sacn"
    var mode = "unicast"
    var dest = "127.0.0.1"
    var iface = "127.0.0.1"
    var port: UInt16?
    var universe = 1
    var values: [Int: UInt8] = [:]
    var sweep: [Int] = []
    var rate = 44.0
    var seconds = 2.0
    var priority: UInt8 = 100
    var name = "dmx-send"
    var stamp = false
    var poll = false
    var terminate = true
}

func usage() -> Never {
    print("""
    usage: dmx-send [--proto sacn|artnet] [--mode unicast|multicast] [--dest IP] [--iface IP] [--port N]
                    [--universe N] [--set ch=val,...] [--sweep ch,...] [--rate Hz] [--seconds S]
                    [--priority P] [--name NAME] [--stamp] [--no-terminate] [--poll]
    """)
    exit(2)
}

var o = Options()
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    func v() -> String { if let s = args.next() { return s }; usage() }
    switch a {
    case "--proto": o.proto = v()
    case "--mode": o.mode = v()
    case "--dest": o.dest = v()
    case "--iface": o.iface = v()
    case "--port": o.port = UInt16(v())
    case "--universe": o.universe = Int(v()) ?? 1
    case "--set":
        for pair in v().split(separator: ",") {
            let kv = pair.split(separator: "=")
            guard kv.count == 2, let ch = Int(kv[0]), let val = Int(kv[1]), (1...512).contains(ch) else { usage() }
            o.values[ch] = UInt8(clamping: val)
        }
    case "--sweep": o.sweep = v().split(separator: ",").compactMap { Int($0) }
    case "--rate": o.rate = Double(v()) ?? 44
    case "--seconds": o.seconds = Double(v()) ?? 2
    case "--priority": o.priority = UInt8(v()) ?? 100
    case "--name": o.name = v()
    case "--stamp": o.stamp = true
    case "--no-terminate": o.terminate = false
    case "--poll": o.poll = true
    case "-h", "--help": usage()
    default: usage()
    }
}

let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
guard fd >= 0 else { perror("socket"); exit(1) }
var one: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, 4)
if o.mode == "multicast" {
    var ifaddr = in_addr(s_addr: inet_addr(o.iface))
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifaddr, socklen_t(MemoryLayout<in_addr>.size))
    var ttl: UInt8 = o.iface == "127.0.0.1" ? 0 : 1
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, 1)
    var loop: UInt8 = 1
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, 1)
}

func address(_ ip: String, _ port: UInt16) -> sockaddr_in {
    var s = sockaddr_in()
    s.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    s.sin_family = sa_family_t(AF_INET)
    s.sin_port = port.bigEndian
    s.sin_addr = in_addr(s_addr: inet_addr(ip))
    return s
}

func send(_ bytes: [UInt8], to dest: sockaddr_in) -> Bool {
    var d = dest
    return withUnsafePointer(to: &d) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } >= 0
}

if o.poll {
    // Bind so replies (unicast to port 6454 of this host) can be read: needs the port to be free
    // or shared (SO_REUSEPORT).
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, 4)
    var local = address("0.0.0.0", o.port ?? ArtNet.port)
    _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    _ = send(ArtNet.pollPacket(), to: address(o.dest, o.port ?? ArtNet.port))
    var tv = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var buf = [UInt8](repeating: 0, count: 1024)
    let end = Date().addingTimeInterval(2)
    while Date() < end {
        let n = recv(fd, &buf, buf.count, 0)
        guard n > 0 else { break }
        let p = Array(buf[0..<n])
        guard p.withUnsafeBytes({ ArtNet.opCode($0) }) == ArtNet.OpCode.pollReply.rawValue, n >= 214 else { continue }
        let name = String(decoding: p[26..<44].prefix { $0 != 0 }, as: UTF8.self)
        let ports = Int(p[173])
        let pas = (0..<ports).map { Int(p[18]) << 8 | Int(p[19]) << 4 | Int(p[190 + $0] & 0x0f) }
        print("ArtPollReply \(n) bytes from \(p[10]).\(p[11]).\(p[12]).\(p[13]) “\(name)” style \(p[200]) bind \(p[211]) ports \(pas)")
    }
    exit(0)
}

let port = o.port ?? (o.proto == "sacn" ? SACN.port : ArtNet.port)
let destIP = o.mode == "multicast" ? SACN.multicastAddress(universe: o.universe) : o.dest
let dest = address(destIP, port)
let cid = UUID()
var frame = 0, sent = 0, failed = 0
let period = 1 / max(o.rate, 1)
let start = Date()
while Date().timeIntervalSince(start) < o.seconds {
    var slots = [UInt8](repeating: 0, count: 512)
    for (ch, v) in o.values { slots[ch - 1] = v }
    for ch in o.sweep where (1...512).contains(ch) { slots[ch - 1] = UInt8(truncatingIfNeeded: frame * 3) }
    if o.stamp {
        let t = DispatchTime.now().uptimeNanoseconds
        for i in 0..<8 { slots[504 + i] = UInt8((t >> (56 - 8 * UInt64(i))) & 0xff) }
    }
    let seq = UInt8(truncatingIfNeeded: frame + 1)
    let packet = o.proto == "sacn"
        ? SACN.dataPacket(universe: o.universe, slots: slots, cid: cid, sourceName: o.name, priority: o.priority, sequence: seq)
        : ArtNet.dmxPacket(portAddress: UInt16(o.universe), sequence: seq == 0 ? 1 : seq, data: slots)
    if send(packet, to: dest) { sent += 1 } else { failed += 1 }
    frame += 1
    Thread.sleep(forTimeInterval: period)
}
if o.proto == "sacn" && o.terminate {
    // Stream_Terminated, three times (as senders do), so the receiver drops the source at once.
    for i in 0..<3 {
        _ = send(SACN.dataPacket(universe: o.universe, slots: [], cid: cid, sourceName: o.name, priority: o.priority,
                                 sequence: UInt8(truncatingIfNeeded: frame + 1 + i), options: SACN.optionTerminated), to: dest)
    }
}
print("dmx-send \(o.proto) \(o.mode) → \(destIP):\(port) universe \(o.universe): \(sent) packets, \(failed) failed")
