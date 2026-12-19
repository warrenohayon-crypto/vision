import Foundation

/// A typed, stable identifier backed by a `UUID`.
///
/// The phantom `Tag` keeps IDs of different tables apart at compile time
/// (a `NodeID` cannot be passed where a `LayerID` is expected), while the
/// encoded form stays a plain UUID string. Imported objects keep their source
/// UUID (for example the MVR `uuid` attribute) as their ID, so re-importing the
/// same file updates nodes instead of duplicating them.
public struct StageID<Tag>: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID) { self.rawValue = rawValue }

    /// A fresh random ID.
    public init() { self.rawValue = UUID() }

    /// Parses a UUID string (any case). Returns nil if it is not a UUID.
    public init?(uuidString: String) {
        guard let uuid = UUID(uuidString: uuidString) else { return nil }
        self.rawValue = uuid
    }

    public var uuidString: String { rawValue.uuidString }
    public var description: String { rawValue.uuidString }

    /// Order by the canonical (upper-case) UUID string, so encoded tables are deterministic.
    ///
    /// Compared as the 16 UUID bytes, most significant first, without building strings: each
    /// byte is two hex digits at fixed positions and `0-9` sort before `A-F`, so the byte order is
    /// the string order (checked by a test).
    public static func < (lhs: StageID, rhs: StageID) -> Bool {
        let l = lhs.halves, r = rhs.halves
        return l.high != r.high ? l.high < r.high : l.low < r.low
    }

    /// The UUID as two big-endian integers (bytes 0–7 and 8–15).
    private var halves: (high: UInt64, low: UInt64) {
        withUnsafeBytes(of: rawValue.uuid) { raw in
            (UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)),
             UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
        }
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum NodeTag {}
public enum LayerTag {}
public enum ClassTag {}
public enum SymbolTag {}
public enum MaterialTag {}
public enum MeshTag {}
public enum RecordFormatTag {}
public enum HangingPositionTag {}
public enum FixtureTypeTag {}

public typealias NodeID = StageID<NodeTag>
public typealias LayerID = StageID<LayerTag>
public typealias ClassID = StageID<ClassTag>
public typealias SymbolID = StageID<SymbolTag>
public typealias MaterialID = StageID<MaterialTag>
public typealias MeshID = StageID<MeshTag>
public typealias RecordFormatID = StageID<RecordFormatTag>
public typealias HangingPositionID = StageID<HangingPositionTag>
public typealias FixtureTypeID = StageID<FixtureTypeTag>
