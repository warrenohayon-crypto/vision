import Foundation
import VisionStageCore

/// Stable IDs for formats that have none (DXF handles and layer names, OBJ group names, glTF
/// node paths), so re-importing a changed file maps the same source object to the same node.
///
/// Name-based UUIDs (RFC 9562 version 5, SHA-1). Derive from what is stable in the source:
/// a DXF entity handle, a layer name, a glTF node path; never from array positions that shift
/// when the file is edited, unless there is nothing better.
public enum DeterministicID {
    /// Namespace for VisionStage interchange IDs. Combine with a per-file key (e.g. the file
    /// name) when objects from different files must not collide.
    public static let namespace = UUID(uuidString: "6B1F4E0A-3C2D-5E7F-9A1B-2C3D4E5F6071")!

    /// The version-5 UUID of `name` in `namespace`.
    public static func uuid(namespace: UUID = namespace, name: String) -> UUID {
        var bytes = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        bytes += Array(name.utf8)
        var hash = SHA1.hash(bytes)
        hash[6] = (hash[6] & 0x0F) | 0x50   // version 5
        hash[8] = (hash[8] & 0x3F) | 0x80   // RFC variant
        return UUID(uuid: (hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
                           hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]))
    }

    /// A typed ID from path components, e.g. `let id: NodeID = DeterministicID.make("dxf", fileKey, "handle", "2A3")`.
    /// Components are joined with an unprintable separator, so `("a", "bc")` and `("ab", "c")` differ.
    public static func make<Tag>(_ components: String..., namespace: UUID = namespace) -> StageID<Tag> {
        StageID<Tag>(uuid(namespace: namespace, name: components.joined(separator: "\u{1F}")))
    }

    /// The same with the type spelled out: `DeterministicID.make(NodeID.self, "dxf", fileKey, "handle", "2A3")`.
    public static func make<Tag>(_ type: StageID<Tag>.Type, _ components: String..., namespace: UUID = namespace) -> StageID<Tag> {
        StageID<Tag>(uuid(namespace: namespace, name: components.joined(separator: "\u{1F}")))
    }
}

/// SHA-1, only for name-based UUIDs (not for security).
enum SHA1 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for i in (0..<8).reversed() { data.append(UInt8(truncatingIfNeeded: bitLength >> (UInt64(i) * 8))) }

        var w = [UInt32](repeating: 0, count: 80)
        for chunk in stride(from: 0, to: data.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = UInt32(data[j]) << 24 | UInt32(data[j + 1]) << 16 | UInt32(data[j + 2]) << 8 | UInt32(data[j + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = (x << 1) | (x >> 31)
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A827999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC
                default: f = b ^ c ^ d; k = 0xCA62C1D6
                }
                let temp = ((a << 5) | (a >> 27)) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = (b << 30) | (b >> 2); b = a; a = temp
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
        }
        return h.flatMap { v in (0..<4).reversed().map { UInt8(truncatingIfNeeded: v >> (UInt32($0) * 8)) } }
    }
}
