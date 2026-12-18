import Foundation

/// Linear-light RGBA colour, components 0...1.
public struct StageColor: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public static let white = StageColor(red: 1, green: 1, blue: 1)
    public static let black = StageColor(red: 0, green: 0, blue: 0)
    public static let gray = StageColor(red: 0.5, green: 0.5, blue: 0.5)
}

/// A CIE 1931 xyY colour, as MVR stores fixture colours.
public struct CIEColor: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var luminance: Double

    public init(x: Double, y: Double, luminance: Double = 100) {
        self.x = x; self.y = y; self.luminance = luminance
    }
}

/// The type of a ``PropertyValue``; used by record-format field definitions.
public enum PropertyValueType: String, Sendable, Codable, CaseIterable {
    case string, int, double, bool, length, angle, vector3, color, uuid, array, dictionary
}

/// A closed set of value types for parametric-object parameters and record fields.
///
/// Encoded as `{"type": "<type>", "value": <value>}` so the JSON stays readable and stable.
public indirect enum PropertyValue: Sendable, Hashable, Codable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    /// A length in model-space metres (formatted in the display unit).
    case length(Double)
    /// An angle in degrees.
    case angle(Double)
    case vector3(SIMD3<Double>)
    case color(StageColor)
    case uuid(UUID)
    case array([PropertyValue])
    case dictionary([String: PropertyValue])

    public var type: PropertyValueType {
        switch self {
        case .string: .string
        case .int: .int
        case .double: .double
        case .bool: .bool
        case .length: .length
        case .angle: .angle
        case .vector3: .vector3
        case .color: .color
        case .uuid: .uuid
        case .array: .array
        case .dictionary: .dictionary
        }
    }

    public var stringValue: String? { if case .string(let v) = self { v } else { nil } }
    public var intValue: Int? { if case .int(let v) = self { v } else { nil } }
    public var boolValue: Bool? { if case .bool(let v) = self { v } else { nil } }
    /// The number for `.double`, `.length`, `.angle` and `.int`.
    public var doubleValue: Double? {
        switch self {
        case .double(let v), .length(let v), .angle(let v): v
        case .int(let v): Double(v)
        default: nil
        }
    }

    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(PropertyValueType.self, forKey: .type)
        switch type {
        case .string: self = .string(try c.decode(String.self, forKey: .value))
        case .int: self = .int(try c.decode(Int.self, forKey: .value))
        case .double: self = .double(try c.decode(Double.self, forKey: .value))
        case .bool: self = .bool(try c.decode(Bool.self, forKey: .value))
        case .length: self = .length(try c.decode(Double.self, forKey: .value))
        case .angle: self = .angle(try c.decode(Double.self, forKey: .value))
        case .vector3: self = .vector3(try c.decode(SIMD3<Double>.self, forKey: .value))
        case .color: self = .color(try c.decode(StageColor.self, forKey: .value))
        case .uuid: self = .uuid(try c.decode(UUID.self, forKey: .value))
        case .array: self = .array(try c.decode([PropertyValue].self, forKey: .value))
        case .dictionary: self = .dictionary(try c.decode([String: PropertyValue].self, forKey: .value))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        switch self {
        case .string(let v): try c.encode(v, forKey: .value)
        case .int(let v): try c.encode(v, forKey: .value)
        case .double(let v), .length(let v), .angle(let v): try c.encode(v, forKey: .value)
        case .bool(let v): try c.encode(v, forKey: .value)
        case .vector3(let v): try c.encode(v, forKey: .value)
        case .color(let v): try c.encode(v, forKey: .value)
        case .uuid(let v): try c.encode(v, forKey: .value)
        case .array(let v): try c.encode(v, forKey: .value)
        case .dictionary(let v): try c.encode(v, forKey: .value)
        }
    }
}
