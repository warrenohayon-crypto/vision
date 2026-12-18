import Foundation

/// A record format (Vectorworks record / worksheet columns): a named set of typed fields that
/// nodes can carry. Paperwork (Phase 4) reads these.
public struct RecordFormat: Identifiable, Sendable, Equatable, Codable {
    public struct Field: Sendable, Equatable, Codable {
        public var name: String
        public var type: PropertyValueType
        public var defaultValue: PropertyValue?

        public init(name: String, type: PropertyValueType, defaultValue: PropertyValue? = nil) {
            self.name = name; self.type = type; self.defaultValue = defaultValue
        }
    }

    public var id: RecordFormatID
    public var name: String
    public var fields: [Field]

    public init(id: RecordFormatID = RecordFormatID(), name: String, fields: [Field]) {
        self.id = id; self.name = name; self.fields = fields
    }

    public func field(named name: String) -> Field? { fields.first { $0.name == name } }
}

/// The values of one record format attached to a node. Missing fields fall back to the
/// format's default.
public struct RecordInstance: Sendable, Equatable, Codable {
    public var formatID: RecordFormatID
    public var values: [String: PropertyValue]

    public init(formatID: RecordFormatID, values: [String: PropertyValue] = [:]) {
        self.formatID = formatID; self.values = values
    }
}
