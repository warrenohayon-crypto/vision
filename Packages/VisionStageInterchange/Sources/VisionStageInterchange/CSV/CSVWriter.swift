import Foundation

/// Writes RFC 4180 CSV for spreadsheets (card P1-01).
///
/// - Comma separator, CRLF line ends, every record with the same number of fields.
/// - A field is quoted when it holds a comma, a double quote, CR or LF, or starts or ends with a
///   space; quotes inside are doubled.
/// - UTF-8 with a byte-order mark, so Excel opens accents correctly (without it Excel assumes the
///   system code page).
/// - Numbers use '.' as the decimal point whatever the user's locale (``number(_:fractionDigits:)``).
/// - Text that a spreadsheet would run as a formula (starting with `=`, `+`, `-`, `@`, tab or CR)
///   gets a leading `'`, the usual CSV-injection guard. Numbers are not text and are left alone.
public struct CSVWriter: Sendable {
    public enum Field: Sendable, Equatable, ExpressibleByStringLiteral {
        case text(String)
        /// Already formatted with ``CSVWriter/number(_:fractionDigits:)``; written as is.
        case number(String)
        case empty

        public init(stringLiteral value: String) { self = .text(value) }

        public static func text(_ value: String?) -> Field { value.map { .text($0) } ?? .empty }
        public static func int(_ value: Int?) -> Field { value.map { .number(String($0)) } ?? .empty }
        public static func decimal(_ value: Double?, fractionDigits: Int = 2) -> Field {
            value.map { .number(CSVWriter.number($0, fractionDigits: fractionDigits)) } ?? .empty
        }
    }

    public static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    private var text = ""
    public private(set) var columnCount: Int?

    public init() {}

    /// Appends one record. All records must have the same number of fields.
    public mutating func append(_ fields: [Field]) {
        precondition(columnCount == nil || columnCount == fields.count, "CSV records must have the same number of fields")
        columnCount = fields.count
        text += fields.map(Self.encode).joined(separator: ",")
        text += "\r\n"
    }

    public mutating func append(_ fields: [String]) { append(fields.map { Field.text($0) }) }

    /// The document as text (no byte-order mark).
    public var string: String { text }

    /// The file's bytes: byte-order mark, then UTF-8.
    public var data: Data { Data(Self.byteOrderMark) + Data(text.utf8) }

    static func encode(_ field: Field) -> String {
        switch field {
        case .empty: return ""
        case .number(let s): return s
        case .text(var s):
            if let first = s.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { s = "'" + s }
            let needsQuotes = s.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
                || s.hasPrefix(" ") || s.hasSuffix(" ")
            guard needsQuotes else { return s }
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    /// `value` with '.' as the decimal point, at most `fractionDigits` decimals, trailing zeros
    /// removed ("12", "12.5", "0.25"), no grouping, no exponent. Locale-independent.
    public static func number(_ value: Double, fractionDigits: Int = 2) -> String {
        guard value.isFinite else { return "" }
        var s = String(format: "%.\(max(0, fractionDigits))f", locale: nil, value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }
}
