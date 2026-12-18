import Foundation

/// Why typed length input could not be read. `position` is a character offset into the
/// normalised input (after trimming), so a text field can highlight the problem.
public enum LengthParseError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Nothing but whitespace (or only a sign) was typed.
    case empty
    /// A character that has no meaning in a length, e.g. `#` or a second sign.
    case unexpectedCharacter(Character, position: Int)
    /// Letters that are not a known unit, e.g. `3 yd`.
    case unknownUnit(String, position: Int)
    /// A malformed number, e.g. `1.2.3` or `3,`.
    case invalidNumber(String, position: Int)
    /// `3,500` could be 3.5 or 3500: ask the user to type `3.5` or `3500`
    /// (or set ``StageLengthParser/Options/decimalMark`` explicitly).
    case ambiguousSeparator(String, position: Int)
    /// A fraction with a zero denominator, e.g. `1/0"`.
    case zeroDenominator(position: Int)
    /// A fraction where a whole number is required, e.g. `1/2 3/4`.
    case invalidFraction(String, position: Int)
    /// A number without a unit where one is needed, e.g. `3 4` or `2m 5`.
    case missingUnit(position: Int)
    /// Metric and imperial in one input, e.g. `3m 6"`.
    case mixedUnitSystems(position: Int)
    /// Imperial parts out of order or repeated, e.g. `6" 12'` or `1' 2' `.
    case unitOrder(position: Int)
    /// More than one metric part, e.g. `1m 20cm` (not supported, to keep typos visible).
    case multipleMetricParts(position: Int)
    /// The number is too large to represent.
    case notFinite

    public var description: String {
        switch self {
        case .empty: "Enter a length."
        case let .unexpectedCharacter(c, p): "Unexpected “\(c)” at position \(p + 1)."
        case let .unknownUnit(u, _): "Unknown unit “\(u)”. Use mm, cm, m, ft (') or in (\")."
        case let .invalidNumber(n, _): "“\(n)” is not a valid number."
        case let .ambiguousSeparator(n, _): "“\(n)” is ambiguous: type it without the comma, or with a decimal point."
        case .zeroDenominator: "A fraction cannot have 0 as its denominator."
        case let .invalidFraction(f, _): "“\(f)” must be a whole number followed by a fraction."
        case .missingUnit: "Add a unit to each part, for example 12' 6\" or 3.5 m."
        case .mixedUnitSystems: "Use either metric or feet and inches, not both."
        case .unitOrder: "Write feet before inches, each once."
        case .multipleMetricParts: "Enter a single metric value, for example 1.2 m."
        case .notFinite: "The value is too large."
        }
    }
}

/// Parses lengths as stage people type them, into model-space metres (``ModelSpace``).
///
/// Accepted forms (case-insensitive, spaces optional between parts):
/// - Metric: `3.5m`, `3,5 m`, `350cm`, `3500 mm`, `-1.2m`, `3.5 metres`.
/// - Imperial: `12'6"`, `12' 6 1/2"`, `12'-6"`, `12ft 6in`, `5'`, `6"`, `1/2"`, `6 1/2"`, `12.5'`,
///   `12' 6` (a trailing bare number after feet is inches). Typographic marks (`’ ” ′ ″`) from
///   smart punctuation are accepted.
/// - A bare number (`3500`) is in the document's unit. For a feet-inches document it is
///   **inches** by default (as AutoCAD does with architectural units); see ``Options/bareFeetInchesValue``.
/// - A leading `-` (or `−`) negates the whole length; a `-` between feet and inches is a separator.
///
/// The decimal mark never depends on the device locale; see ``DecimalMark``.
public struct StageLengthParser: Sendable {
    /// How `,` and `.` are read in numbers.
    public enum DecimalMark: Sendable, Equatable {
        /// `.` is decimal. `,` is decimal too when it cannot be a thousands separator
        /// (`3,5` → 3.5, `0,250` → 0.25); `3,500` is ``LengthParseError/ambiguousSeparator(_:position:)``
        /// and mixing both marks (`1,234.5`) is an error.
        case automatic
        /// `.` is decimal; `,` is a thousands separator in groups of three (`1,234.5`).
        case period
        /// `,` is decimal; `.` is a thousands separator in groups of three (`1.234,5`).
        case comma
    }

    /// What a bare number means when the default unit is ``LengthUnit/feetInches``.
    public enum BareFeetInchesValue: Sendable, Equatable {
        case inches
        case feet
    }

    public struct Options: Sendable, Equatable {
        /// Unit for a bare number such as `3500`.
        public var defaultUnit: LengthUnit
        public var decimalMark: DecimalMark
        public var bareFeetInchesValue: BareFeetInchesValue

        public init(defaultUnit: LengthUnit = .millimeter, decimalMark: DecimalMark = .automatic,
                    bareFeetInchesValue: BareFeetInchesValue = .inches) {
            self.defaultUnit = defaultUnit
            self.decimalMark = decimalMark
            self.bareFeetInchesValue = bareFeetInchesValue
        }
    }

    public var options: Options

    public init(options: Options = Options()) { self.options = options }

    public init(defaultUnit: LengthUnit, decimalMark: DecimalMark = .automatic) {
        self.options = Options(defaultUnit: defaultUnit, decimalMark: decimalMark)
    }

    /// Parses `text` and returns metres. Throws ``LengthParseError``.
    public func metres(from text: String) throws(LengthParseError) -> Double {
        var scanner = LengthScanner(text, decimalMark: options.decimalMark)
        let parsed = try scanner.parse()
        let metres: Double
        switch parsed.content {
        case .bare(let value):
            switch options.defaultUnit {
            case .feetInches:
                metres = options.bareFeetInchesValue == .inches ? LengthMath.metres(fromInches: value) : LengthMath.metres(fromFeet: value)
            default:
                metres = options.defaultUnit.metres(fromValue: value)
            }
        case .metric(let value, let unit):
            metres = unit.metres(fromValue: value)
        case .imperial(let feet, let inches):
            // One exact conversion of total inches keeps 12'6" identical to 150".
            metres = LengthMath.metres(fromInches: feet * 12 + inches)
        }
        guard metres.isFinite else { throw .notFinite }
        let signed = parsed.negative ? -metres : metres
        return signed == 0 ? 0 : signed // never -0
    }

    /// Convenience: parse with a default unit.
    public static func metres(from text: String, defaultUnit: LengthUnit = .millimeter,
                              decimalMark: DecimalMark = .automatic) throws(LengthParseError) -> Double {
        try StageLengthParser(defaultUnit: defaultUnit, decimalMark: decimalMark).metres(from: text)
    }
}

// MARK: - Scanner

private enum ParsedUnit {
    case metric(LengthUnit)
    case feet
    case inches

    var isImperial: Bool {
        if case .metric = self { return false }
        return true
    }
}

private struct ParsedLength {
    enum Content {
        case bare(Double)
        case metric(Double, LengthUnit)
        case imperial(feet: Double, inches: Double)
    }
    var negative: Bool
    var content: Content
}

private struct LengthScanner {
    let chars: [Character]
    let decimalMark: StageLengthParser.DecimalMark
    var i = 0

    init(_ text: String, decimalMark: StageLengthParser.DecimalMark) {
        var normalised: [Character] = []
        for c in text {
            switch c {
            case "\u{2019}", "\u{2032}", "\u{2018}", "\u{00B4}", "`": normalised.append("'") // ’ ′ ‘ ´ `
            case "\u{201D}", "\u{2033}", "\u{201C}", "\u{02BA}": normalised.append("\"") // ” ″ “ ʺ
            case "\u{2212}", "\u{2013}", "\u{2010}", "\u{2011}": normalised.append("-") // − – ‐ ‑
            default:
                if c.isWhitespace { normalised.append(" ") } // NBSP, narrow NBSP, thin space, tabs
                else { normalised.append(c) }
            }
        }
        // Trim.
        while normalised.first == " " { normalised.removeFirst() }
        while normalised.last == " " { normalised.removeLast() }
        self.chars = normalised
        self.decimalMark = decimalMark
    }

    var atEnd: Bool { i >= chars.count }
    var current: Character? { atEnd ? nil : chars[i] }

    mutating func skipSpaces() { while current == " " { i += 1 } }

    static func isNumberChar(_ c: Character) -> Bool { c.isASCII && (c.isNumber || c == "." || c == ",") }
    static func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }

    struct Term {
        var value: Double
        var unit: ParsedUnit?
        var position: Int
    }

    mutating func parse() throws(LengthParseError) -> ParsedLength {
        guard !chars.isEmpty else { throw .empty }
        var negative = false
        if current == "-" || current == "+" {
            negative = current == "-"
            i += 1
            skipSpaces()
        }
        guard !atEnd else { throw .empty }

        var terms: [Term] = []
        while true {
            skipSpaces()
            guard let c = current else { break }
            if !terms.isEmpty, c == "-" {
                // Separator between feet and inches: 12'-6".
                guard case .feet? = terms.last?.unit else { throw .unexpectedCharacter(c, position: i) }
                i += 1
                skipSpaces()
                guard !atEnd else { throw .unexpectedCharacter(c, position: i - 1) }
                continue
            }
            guard Self.isNumberChar(c) || c == "/" else { throw .unexpectedCharacter(c, position: i) }
            let start = i
            let value = try readMagnitude()
            skipSpaces()
            let unit = try readUnit()
            terms.append(Term(value: value, unit: unit, position: start))
        }
        guard !terms.isEmpty else { throw .empty }
        return ParsedLength(negative: negative, content: try combine(terms))
    }

    /// A number, a fraction `a/b`, or a mixed number `w a/b` (also `w-a/b`).
    mutating func readMagnitude() throws(LengthParseError) -> Double {
        let start = i
        if current == "/" { throw .invalidFraction("/", position: i) }
        let (whole, wholeText, wholeIsInteger) = try readNumber()
        if current == "/" {
            return try readFractionRest(numerator: whole, numeratorText: wholeText, numeratorIsInteger: wholeIsInteger, start: start)
        }
        // Mixed number: whole, separator (space or hyphen), then digits followed by '/'.
        var j = i
        if j < chars.count, chars[j] == " " || chars[j] == "-" {
            j += 1
            while j < chars.count, chars[j] == " " { j += 1 }
            var k = j
            while k < chars.count, Self.isDigit(chars[k]) { k += 1 }
            if k > j, k < chars.count, chars[k] == "/" {
                guard wholeIsInteger else { throw .invalidFraction(String(chars[start..<k]), position: start) }
                i = j
                let numberStart = i
                let (num, numText, numIsInteger) = try readNumber()
                let frac = try readFractionRest(numerator: num, numeratorText: numText, numeratorIsInteger: numIsInteger, start: numberStart)
                return whole + frac
            }
        }
        return whole
    }

    mutating func readFractionRest(numerator: Double, numeratorText: String, numeratorIsInteger: Bool,
                                   start: Int) throws(LengthParseError) -> Double {
        i += 1 // '/'
        let denStart = i
        guard let c = current, Self.isDigit(c) else { throw .invalidFraction(String(chars[start..<i]), position: start) }
        let (den, denText, denIsInteger) = try readNumber()
        guard numeratorIsInteger, denIsInteger else {
            throw .invalidFraction(numeratorText + "/" + denText, position: start)
        }
        guard den != 0 else { throw .zeroDenominator(position: denStart) }
        if current == "/" { throw .unexpectedCharacter("/", position: i) }
        return numerator / den
    }

    /// Reads digits with `,` / `.` and validates them against the decimal-mark policy.
    mutating func readNumber() throws(LengthParseError) -> (Double, String, Bool) {
        let start = i
        while let c = current, Self.isNumberChar(c) { i += 1 }
        let raw = String(chars[start..<i])
        let (value, isInteger) = try Self.interpret(raw, policy: decimalMark, position: start)
        return (value, raw, isInteger)
    }

    static func interpret(_ raw: String, policy: StageLengthParser.DecimalMark, position: Int) throws(LengthParseError) -> (Double, Bool) {
        let dots = raw.filter { $0 == "." }.count
        let commas = raw.filter { $0 == "," }.count
        guard raw.contains(where: isDigit) else { throw .invalidNumber(raw, position: position) }

        func groupedInteger(_ s: Substring, separator: Character) -> String? {
            // "1,234,567" → "1234567" when every group after the first has three digits.
            let groups = s.split(separator: separator, omittingEmptySubsequences: false)
            guard let first = groups.first, (1...3).contains(first.count) else { return nil }
            for g in groups.dropFirst() where g.count != 3 { return nil }
            return groups.joined()
        }

        var normalised: String
        switch policy {
        case .automatic:
            if dots > 0 && commas > 0 { throw .ambiguousSeparator(raw, position: position) }
            if dots > 1 || commas > 1 { throw .invalidNumber(raw, position: position) }
            if commas == 1 {
                let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
                let intPart = parts[0], fracPart = parts[1]
                let intIsZero = intPart.isEmpty || intPart.allSatisfy { $0 == "0" }
                if fracPart.count == 3 && !intIsZero { throw .ambiguousSeparator(raw, position: position) }
                normalised = raw.replacingOccurrences(of: ",", with: ".")
            } else {
                normalised = raw
            }
        case .period, .comma:
            let decimal: Character = policy == .period ? "." : ","
            let grouping: Character = policy == .period ? "," : "."
            let decimalCount = policy == .period ? dots : commas
            guard decimalCount <= 1 else { throw .invalidNumber(raw, position: position) }
            let parts = raw.split(separator: decimal, omittingEmptySubsequences: false)
            var intPart = String(parts[0])
            if intPart.contains(grouping) {
                guard let joined = groupedInteger(parts[0], separator: grouping) else { throw .invalidNumber(raw, position: position) }
                intPart = joined
            }
            if parts.count == 2, parts[1].contains(grouping) { throw .invalidNumber(raw, position: position) }
            normalised = parts.count == 2 ? intPart + "." + parts[1] : intPart
        }
        // Reject a lone mark or a trailing mark ("3," "."), allow ".5" and "5.".
        guard normalised.contains(where: isDigit), normalised != "." else { throw .invalidNumber(raw, position: position) }
        if normalised.hasSuffix(".") && raw.last == "," { throw .invalidNumber(raw, position: position) }
        if normalised.hasPrefix(".") { normalised = "0" + normalised }
        if normalised.hasSuffix(".") { normalised += "0" }
        guard let value = Double(normalised) else { throw .invalidNumber(raw, position: position) }
        guard value.isFinite else { throw .notFinite }
        return (value, !normalised.contains("."))
    }

    mutating func readUnit() throws(LengthParseError) -> ParsedUnit? {
        guard let c = current else { return nil }
        if c == "'" {
            i += 1
            if current == "'" { i += 1; return .inches } // '' typed as inch mark
            return .feet
        }
        if c == "\"" { i += 1; return .inches }
        guard c.isLetter else { return nil }
        let start = i
        while let l = current, l.isLetter { i += 1 }
        let word = String(chars[start..<i]).lowercased()
        switch word {
        case "mm", "millimeter", "millimeters", "millimetre", "millimetres": return .metric(.millimeter)
        case "cm", "centimeter", "centimeters", "centimetre", "centimetres": return .metric(.centimeter)
        case "m", "meter", "meters", "metre", "metres": return .metric(.meter)
        case "ft", "foot", "feet": return .feet
        case "in", "inch", "inches": return .inches
        default: throw .unknownUnit(String(chars[start..<i]), position: start)
        }
    }

    func combine(_ terms: [Term]) throws(LengthParseError) -> ParsedLength.Content {
        if terms.count == 1 {
            let t = terms[0]
            switch t.unit {
            case nil: return .bare(t.value)
            case .metric(let u)?: return .metric(t.value, u)
            case .feet?: return .imperial(feet: t.value, inches: 0)
            case .inches?: return .imperial(feet: 0, inches: t.value)
            }
        }
        // Several parts: only feet then inches (the inches mark may be omitted on the last part).
        if let metric = terms.first(where: { if case .metric = $0.unit { return true } else { return false } }) {
            if terms.contains(where: { $0.unit?.isImperial == true }) { throw .mixedUnitSystems(position: metric.position) }
            if let bare = terms.first(where: { $0.unit == nil }) { throw .missingUnit(position: bare.position) }
            throw .multipleMetricParts(position: terms[1].position)
        }
        guard terms.count == 2 else { throw .unitOrder(position: terms[2].position) }
        let first = terms[0], second = terms[1]
        guard case .feet? = first.unit else {
            if first.unit == nil { throw .missingUnit(position: first.position) }
            throw .unitOrder(position: second.position)
        }
        switch second.unit {
        case .inches?, nil: return .imperial(feet: first.value, inches: second.value)
        default: throw .unitOrder(position: second.position)
        }
    }
}
