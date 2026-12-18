import Foundation
import Testing
@testable import VisionStageCore

private func fmt(_ metres: Double, _ options: StageLengthFormatter.Options) -> String {
    StageLengthFormatter(options: options).string(fromMetres: metres)
}

private let inch = 0.0254

/// Deterministic generator (SplitMix64) so round-trip tests are reproducible.
private struct FormatterSeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Length formatting")
struct LengthFormatterTests {
    @Test func metric() {
        #expect(fmt(3.5, .init(unit: .millimeter)) == "3500 mm")
        #expect(fmt(3.5, .init(unit: .centimeter, decimals: 1)) == "350.0 cm")
        #expect(fmt(3.5, .init(unit: .meter, decimals: 3)) == "3.500 m")
        #expect(fmt(3.5, .init(unit: .meter, decimals: 3, trimsTrailingZeros: true)) == "3.5 m")
        #expect(fmt(3, .init(unit: .meter, decimals: 3, trimsTrailingZeros: true)) == "3 m")
        #expect(fmt(3.5, .init(unit: .meter, decimals: 2, spaceBeforeSymbol: false)) == "3.50m")
        #expect(fmt(3.5, .init(unit: .meter, decimals: 2, showsUnitSymbol: false)) == "3.50")
        #expect(fmt(3.5, .init(unit: .meter, decimals: 2, decimalMark: .comma)) == "3,50 m")
        #expect(fmt(-1.2, .init(unit: .meter, decimals: 1)) == "-1.2 m")
        #expect(fmt(0.0123456, .init(unit: .millimeter, decimals: 2)) == "12.35 mm")
        #expect(fmt(1234.5, .init(unit: .meter, decimals: 1)) == "1234.5 m") // no grouping
    }

    @Test func metricNeverPrintsNegativeZero() {
        #expect(fmt(-0.0001, .init(unit: .millimeter)) == "0 mm")
        #expect(fmt(-0.0, .init(unit: .meter, decimals: 2)) == "0.00 m")
        #expect(fmt(-0.000001, .init(unit: .meter, decimals: 2, decimalMark: .comma)) == "0,00 m")
    }

    @Test func feetAndInches() {
        let o = StageLengthFormatter.Options(unit: .feetInches, inchDenominator: 16)
        #expect(fmt(150 * inch, o) == "12'-6\"")
        #expect(fmt(150.5 * inch, o) == "12'-6 1/2\"")
        #expect(fmt(150.0625 * inch, o) == "12'-6 1/16\"")
        #expect(fmt(144 * inch, o) == "12'-0\"")
        #expect(fmt(6 * inch, o) == "0'-6\"")
        #expect(fmt(0.5 * inch, o) == "0'-1/2\"")
        #expect(fmt(0, o) == "0'-0\"")
        #expect(fmt(-150.5 * inch, o) == "-12'-6 1/2\"")
        #expect(fmt(3.5, o) == "11'-5 13/16\"") // 137.795…" → 137 13/16"
    }

    @Test func fractionsReduceAndCarry() {
        let o = StageLengthFormatter.Options(unit: .feetInches, inchDenominator: 16)
        #expect(fmt(6.25 * inch, o) == "0'-6 1/4\"") // 4/16 → 1/4
        #expect(fmt((11 + 31.0 / 32) * inch, o) == "1'-0\"") // rounds up to 12" and carries
        #expect(fmt((143 + 31.5 / 32) * inch, o) == "12'-0\"")
        #expect(fmt(6.3 * inch, .init(unit: .feetInches, inchDenominator: 64)) == "0'-6 19/64\"")
        #expect(fmt(6.4 * inch, .init(unit: .feetInches, inchDenominator: 1)) == "0'-6\"")
        #expect(fmt(6.6 * inch, .init(unit: .feetInches, inchDenominator: 0)) == "0'-7\"") // 0 = whole inches
        #expect(fmt(-0.01 * inch, o) == "0'-0\"") // no "-0"
    }

    @Test func feetInchesStyles() {
        let base = StageLengthFormatter.Options(unit: .feetInches, inchDenominator: 16)
        var spaced = base; spaced.feetInchesStyle = .spaced
        var compact = base; compact.feetInchesStyle = .compact
        var bare = base; bare.showsZeroFeet = false; bare.showsZeroInches = false
        #expect(fmt(150.5 * inch, spaced) == "12' 6 1/2\"")
        #expect(fmt(150.5 * inch, compact) == "12'6 1/2\"")
        #expect(fmt(6.5 * inch, bare) == "6 1/2\"")
        #expect(fmt(144 * inch, bare) == "12'")
        #expect(fmt(0, bare) == "0\"")
    }

    @Test func documentPrecision() {
        #expect(DocumentUnits(displayUnit: .millimeter, displayPrecision: 0).format(3.5) == "3500 mm")
        #expect(DocumentUnits(displayUnit: .meter, displayPrecision: 2).format(3.5) == "3.50 m")
        #expect(DocumentUnits(displayUnit: .feetInches, displayPrecision: 16).format(150.5 * inch) == "12'-6 1/2\"")
        // The default precision 0 must not divide by zero in a feet-inches document.
        #expect(DocumentUnits(displayUnit: .feetInches, displayPrecision: 0).format(150.5 * inch) == "12'-7\"")
        #expect(StageLengthFormatter(DocumentUnits(displayUnit: .feetInches, displayPrecision: 8)).quantum == inch / 8)
        #expect(StageLengthFormatter(DocumentUnits(displayUnit: .centimeter, displayPrecision: 1)).quantum == 0.001)
    }

    @Test func nonFiniteValues() {
        #expect(fmt(.nan, .init(unit: .meter)) == "—")
        #expect(fmt(.infinity, .init(unit: .meter)) == "∞")
    }

    // MARK: Round trips

    /// format → parse returns the value within half the display step, for every unit, precision,
    /// style and decimal mark, on random lengths from -100 m to 100 m.
    @Test func formatThenParseRoundTrips() throws {
        var rng = FormatterSeededGenerator(state: 0x5EED)
        var optionSets: [(StageLengthFormatter.Options, StageLengthParser.DecimalMark)] = []
        for unit in [LengthUnit.millimeter, .centimeter, .meter] {
            for decimals in 0...4 {
                optionSets.append((.init(unit: unit, decimals: decimals), .automatic))
                optionSets.append((.init(unit: unit, decimals: decimals, decimalMark: .comma), .comma))
                optionSets.append((.init(unit: unit, decimals: decimals, trimsTrailingZeros: true, spaceBeforeSymbol: false), .period))
            }
        }
        for denominator in [0, 1, 2, 4, 8, 16, 32, 64] {
            for style in [StageLengthFormatter.FeetInchesStyle.hyphenated, .spaced, .compact] {
                optionSets.append((.init(unit: .feetInches, inchDenominator: denominator, feetInchesStyle: style), .automatic))
            }
            optionSets.append((.init(unit: .feetInches, inchDenominator: denominator, showsZeroFeet: false, showsZeroInches: false), .automatic))
        }
        var checked = 0
        for (options, mark) in optionSets {
            let formatter = StageLengthFormatter(options: options)
            let parser = StageLengthParser(options: .init(defaultUnit: options.unit, decimalMark: mark))
            for _ in 0..<200 {
                let value = Double.random(in: -100...100, using: &rng)
                let text = formatter.string(fromMetres: value)
                let back = try parser.metres(from: text)
                #expect(Swift.abs(back - value) <= formatter.quantum / 2 + 1e-12, "\(value) → \(text) → \(back)")
                checked += 1
            }
        }
        #expect(checked > 10_000)
    }

    @Test func commaOutputNeedsTheMatchingParser() throws {
        let formatter = StageLengthFormatter(options: .init(unit: .meter, decimals: 3, decimalMark: .comma))
        let text = formatter.string(fromMetres: 3.5)
        #expect(text == "3,500 m")
        // The automatic policy cannot tell 3,500 from 3500, so it refuses…
        #expect(throws: LengthParseError.ambiguousSeparator("3,500", position: 0)) { try StageLengthParser.metres(from: text) }
        // …and the formatter's matching parser reads it back.
        #expect(try formatter.matchingParser.metres(from: text) == 3.5)
        let period = StageLengthFormatter(options: .init(unit: .feetInches, inchDenominator: 16))
        #expect(Swift.abs(try period.matchingParser.metres(from: period.string(fromMetres: 1)) - 1) <= period.quantum / 2)
    }

    /// parse → format → parse is stable: re-parsing the formatted value gives the same double.
    @Test func parseFormatParseIsStable() throws {
        let cases: [(String, DocumentUnits)] = [
            ("12' 6 1/2\"", .init(displayUnit: .feetInches, displayPrecision: 16)),
            ("-3'-0 3/8\"", .init(displayUnit: .feetInches, displayPrecision: 8)),
            ("3.5m", .init(displayUnit: .meter, displayPrecision: 3)),
            ("350cm", .init(displayUnit: .centimeter, displayPrecision: 0)),
            ("3500", .init(displayUnit: .millimeter, displayPrecision: 0)),
            ("-1.2m", .init(displayUnit: .millimeter, displayPrecision: 1)),
        ]
        for (text, units) in cases {
            let first = try units.parseLength(text)
            let shown = units.format(first)
            let second = try units.parseLength(shown)
            #expect(first == second, "\(text) → \(shown)")
            #expect(units.format(second) == shown)
        }
    }

    @Test func conversionHelpers() {
        #expect(LengthUnit.millimeter.value(fromMetres: 3.5) == 3500)
        #expect(LengthUnit.feetInches.value(fromMetres: 0.3048) == 1)
        #expect(LengthUnit.centimeter.metres(fromValue: 350) == 3.5)
        #expect(LengthMath.inches(fromMetres: 0.0254) == 1)
        #expect(LengthUnit.meter.symbol == "m")
    }
}
