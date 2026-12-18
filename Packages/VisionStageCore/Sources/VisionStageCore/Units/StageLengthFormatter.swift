import Foundation

/// Formats model-space metres for display. Output never depends on the device locale. Every string
/// it produces is accepted by ``matchingParser`` (round trip within half of ``quantum``); with
/// ``DecimalMark/comma`` output such as `3,500 m`, a parser using ``StageLengthParser/DecimalMark/automatic``
/// would report the comma as ambiguous, so parse with the matching decimal mark.
public struct StageLengthFormatter: Sendable, Equatable {
    public enum DecimalMark: Sendable, Equatable {
        case period
        case comma

        var character: Character { self == .period ? "." : "," }
    }

    /// How feet and inches are joined.
    public enum FeetInchesStyle: Sendable, Equatable {
        /// `12'-6 1/2"` (architectural drawings).
        case hyphenated
        /// `12' 6 1/2"`.
        case spaced
        /// `12'6 1/2"`.
        case compact
    }

    public struct Options: Sendable, Equatable {
        public var unit: LengthUnit
        /// Metric: digits after the decimal mark (clamped to 0...12).
        public var decimals: Int
        /// Metric: drop trailing zeros (`3.500 m` → `3.5 m`).
        public var trimsTrailingZeros: Bool
        /// Metric: append the unit symbol.
        public var showsUnitSymbol: Bool
        /// Metric: a space between the number and the symbol (`3.5 m` vs `3.5m`).
        public var spaceBeforeSymbol: Bool
        public var decimalMark: DecimalMark
        /// Feet-inches: round to 1/n inch (16 → 1/16"). 0 or 1 means whole inches.
        public var inchDenominator: Int
        public var feetInchesStyle: FeetInchesStyle
        /// Feet-inches: `0'-6"` (true) or `6"` (false) below one foot.
        public var showsZeroFeet: Bool
        /// Feet-inches: `12'-0"` (true) or `12'` (false) on whole feet.
        public var showsZeroInches: Bool

        public init(unit: LengthUnit = .millimeter, decimals: Int = 0, trimsTrailingZeros: Bool = false,
                    showsUnitSymbol: Bool = true, spaceBeforeSymbol: Bool = true, decimalMark: DecimalMark = .period,
                    inchDenominator: Int = 16, feetInchesStyle: FeetInchesStyle = .hyphenated,
                    showsZeroFeet: Bool = true, showsZeroInches: Bool = true) {
            self.unit = unit; self.decimals = decimals; self.trimsTrailingZeros = trimsTrailingZeros
            self.showsUnitSymbol = showsUnitSymbol; self.spaceBeforeSymbol = spaceBeforeSymbol; self.decimalMark = decimalMark
            self.inchDenominator = inchDenominator; self.feetInchesStyle = feetInchesStyle
            self.showsZeroFeet = showsZeroFeet; self.showsZeroInches = showsZeroInches
        }

        /// Options from a document's display settings: ``DocumentUnits/displayPrecision`` is the
        /// number of decimals for metric units and the inch denominator for feet-inches.
        public init(_ units: DocumentUnits) {
            switch units.displayUnit {
            case .feetInches: self.init(unit: .feetInches, inchDenominator: units.displayPrecision)
            default: self.init(unit: units.displayUnit, decimals: units.displayPrecision)
            }
        }
    }

    public var options: Options

    public init(options: Options = Options()) { self.options = options }
    public init(_ units: DocumentUnits) { self.options = Options(units) }

    /// The display step (in metres) that the formatter rounds to. Parsing the formatted string
    /// gives back the input to within half of this.
    public var quantum: Double {
        switch options.unit {
        case .feetInches: LengthMath.metres(fromInches: 1) / Double(effectiveDenominator)
        default: options.unit.metres(fromValue: 1) / pow(10, Double(clampedDecimals))
        }
    }

    /// A parser that reads this formatter's output back: same unit and decimal mark.
    public var matchingParser: StageLengthParser {
        StageLengthParser(defaultUnit: options.unit, decimalMark: options.decimalMark == .comma ? .comma : .automatic)
    }

    var clampedDecimals: Int { min(max(options.decimals, 0), 12) }
    var effectiveDenominator: Int { min(max(options.inchDenominator, 1), 1 << 20) }

    public func string(fromMetres metres: Double) -> String {
        guard metres.isFinite else { return metres.isNaN ? "—" : (metres < 0 ? "-∞" : "∞") }
        switch options.unit {
        case .feetInches: return feetInches(metres)
        default: return metric(metres)
        }
    }

    // MARK: Metric

    private func metric(_ metres: Double) -> String {
        let value = options.unit.value(fromMetres: metres)
        var text = String(format: "%.\(clampedDecimals)f", value)
        if text.hasPrefix("-"), text.dropFirst().allSatisfy({ $0 == "0" || $0 == "." }) { text.removeFirst() }
        if options.trimsTrailingZeros, text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        if options.decimalMark == .comma { text = text.replacingOccurrences(of: ".", with: ",") }
        guard options.showsUnitSymbol else { return text }
        return text + (options.spaceBeforeSymbol ? " " : "") + options.unit.symbol
    }

    // MARK: Feet and inches

    private func feetInches(_ metres: Double) -> String {
        let d = effectiveDenominator
        let totalInches = LengthMath.inches(fromMetres: Swift.abs(metres))
        let scaled = (totalInches * Double(d)).rounded()
        guard scaled < 9e15 else { // beyond exact Int64 steps: fall back to decimal feet
            return String(format: "%.0f'", LengthMath.feet(fromMetres: metres))
        }
        let units = Int64(scaled)
        let perFoot = Int64(12 * d)
        let feet = units / perFoot
        let rest = units % perFoot
        let wholeInches = rest / Int64(d)
        var numerator = rest % Int64(d)
        var denominator = Int64(d)
        if numerator > 0 {
            let g = gcd(numerator, denominator)
            numerator /= g; denominator /= g
        }

        var inchText = ""
        if numerator > 0 {
            inchText = wholeInches > 0 ? "\(wholeInches) \(numerator)/\(denominator)" : "\(numerator)/\(denominator)"
        } else {
            inchText = "\(wholeInches)"
        }
        inchText += "\""
        let inchesAreZero = rest == 0

        var text: String
        if feet == 0 && !options.showsZeroFeet {
            text = inchText
        } else if inchesAreZero && !options.showsZeroInches && feet != 0 {
            text = "\(feet)'"
        } else {
            let separator = switch options.feetInchesStyle {
            case .hyphenated: "-"
            case .spaced: " "
            case .compact: ""
            }
            text = "\(feet)'" + separator + inchText
        }
        return (metres < 0 && units > 0 ? "-" : "") + text
    }

    private func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var a = a, b = b
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }
}

// MARK: - Document conveniences

extension DocumentUnits {
    /// Formats metres in this document's display unit and precision.
    public func format(_ metres: Double) -> String { StageLengthFormatter(self).string(fromMetres: metres) }

    /// Parses typed input; a bare number is in ``displayUnit``.
    public func parseLength(_ text: String, decimalMark: StageLengthParser.DecimalMark = .automatic) throws(LengthParseError) -> Double {
        try StageLengthParser(defaultUnit: displayUnit, decimalMark: decimalMark).metres(from: text)
    }
}
