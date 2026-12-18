import Foundation
import Testing
@testable import VisionStageCore

private func m(_ text: String, _ unit: LengthUnit = .millimeter, mark: StageLengthParser.DecimalMark = .automatic) throws -> Double {
    try StageLengthParser.metres(from: text, defaultUnit: unit, decimalMark: mark)
}

private func parseError(_ text: String, _ unit: LengthUnit = .millimeter, mark: StageLengthParser.DecimalMark = .automatic) -> LengthParseError? {
    do { _ = try StageLengthParser.metres(from: text, defaultUnit: unit, decimalMark: mark); return nil } catch { return error }
}

private func close(_ a: Double, _ b: Double, _ tol: Double = 1e-12) -> Bool { Swift.abs(a - b) <= tol }

@Suite("Length parsing")
struct LengthParserTests {
    @Test func metricForms() throws {
        #expect(try m("3.5m") == 3.5)
        #expect(try m("3.5 m") == 3.5)
        #expect(try m("350cm") == 3.5)
        #expect(try m("3500 mm") == 3.5)
        #expect(try m("3500mm") == 3.5)
        #expect(try m("-1.2m") == -1.2)
        #expect(try m("+2 M") == 2)
        #expect(try m("3.5 metres") == 3.5)
        #expect(try m("12 Millimeters") == 0.012)
        #expect(try m("0.5cm") == 0.005)
        #expect(try m(".5m") == 0.5)
        #expect(try m("  3.5m\t") == 3.5)
    }

    @Test func exactConversionsAgree() throws {
        // Dividing by exact integers makes equal lengths parse to identical doubles.
        #expect(try m("350cm") == m("3.5m"))
        #expect(try m("3500mm") == m("3.5m"))
        #expect(try m("12'6\"") == m("150\""))
        #expect(try m("1'") == 0.3048)
        #expect(try m("1\"") == 0.0254)
    }

    @Test func bareNumberUsesDocumentUnit() throws {
        #expect(try m("3500", .millimeter) == 3.5)
        #expect(try m("350", .centimeter) == 3.5)
        #expect(try m("3.5", .meter) == 3.5)
        // Feet-inches documents: a bare number is inches (AutoCAD / Vectorworks convention)…
        #expect(close(try m("150", .feetInches), 3.81))
        // …or feet if the caller chooses.
        let feet = StageLengthParser(options: .init(defaultUnit: .feetInches, bareFeetInchesValue: .feet))
        #expect(close(try feet.metres(from: "12.5"), 3.81))
    }

    @Test func commaDecimals() throws {
        #expect(try m("3,5 m") == 3.5)
        #expect(try m("3,5m") == 3.5)
        #expect(try m("-1,25 m") == -1.25)
        #expect(try m("0,250 m") == 0.25) // leading zero: cannot be thousands
        #expect(try m(",5 m") == 0.5)
        #expect(try m("3\u{202F}m") == 3) // narrow no-break space, as in French typography
        #expect(try m("3,5\u{00A0}m") == 3.5) // no-break space
    }

    @Test func ambiguousCommaIsAnErrorUnlessThePolicySaysOtherwise() throws {
        #expect(parseError("3,500") == .ambiguousSeparator("3,500", position: 0))
        #expect(parseError("3,500 mm") == .ambiguousSeparator("3,500", position: 0))
        #expect(parseError("1,234.5") == .ambiguousSeparator("1,234.5", position: 0))
        // Explicit policies resolve it.
        #expect(try m("3,500", mark: .period) == 3.5) // 3500 mm
        #expect(try m("3,500", mark: .comma) == 0.0035) // 3.5 mm
        #expect(try m("1,234.5 m", mark: .period) == 1234.5)
        #expect(try m("1.234,5 m", mark: .comma) == 1234.5)
        #expect(try m("1,234,567", mark: .period) == 1234.567)
        #expect(parseError("1,23", mark: .period) == .invalidNumber("1,23", position: 0))
        #expect(parseError("1,5,5 m", mark: .comma) == .invalidNumber("1,5,5", position: 0))
    }

    @Test func feetAndInchesForms() throws {
        let inch = 0.0254
        #expect(close(try m("12'6\""), 150 * inch))
        #expect(close(try m("12' 6\""), 150 * inch))
        #expect(close(try m("12'-6\""), 150 * inch))
        #expect(close(try m("12' - 6\""), 150 * inch))
        #expect(close(try m("12' 6 1/2\""), 150.5 * inch))
        #expect(close(try m("12'-6 1/2\""), 150.5 * inch))
        #expect(close(try m("12' 6-1/2\""), 150.5 * inch))
        #expect(close(try m("12'6"), 150 * inch)) // trailing bare number after feet = inches
        #expect(close(try m("12ft 6in"), 150 * inch))
        #expect(close(try m("12 feet 6 inches"), 150 * inch))
        #expect(close(try m("5'"), 60 * inch))
        #expect(close(try m("6\""), 6 * inch))
        #expect(close(try m("1/2\""), 0.5 * inch))
        #expect(close(try m("6 1/2\""), 6.5 * inch))
        #expect(close(try m("12.5'"), 150 * inch))
        #expect(close(try m("6.25\""), 6.25 * inch))
        #expect(close(try m("6''"), 6 * inch)) // two apostrophes as an inch mark
        #expect(close(try m("0'-0 1/16\""), inch / 16))
    }

    @Test func signs() throws {
        let inch = 0.0254
        #expect(close(try m("-12'6\""), -150 * inch))
        #expect(close(try m("-12'-6\""), -150 * inch)) // leading minus negates, inner hyphen separates
        #expect(close(try m("- 6\""), -6 * inch))
        #expect(try m("-0") == 0)
        #expect(try m("-0").sign == .plus) // never -0
        #expect(try m("\u{2212}1.2m") == -1.2) // typographic minus
    }

    @Test func smartPunctuation() throws {
        let inch = 0.0254
        #expect(close(try m("12\u{2019}6\u{201D}"), 150 * inch)) // ’ ”
        #expect(close(try m("12\u{2032}6\u{2033}"), 150 * inch)) // ′ ″
        #expect(close(try m("12\u{2019} 6 1/2\u{201D}"), 150.5 * inch))
    }

    @Test func errors() {
        #expect(parseError("") == .empty)
        #expect(parseError("   ") == .empty)
        #expect(parseError("-") == .empty)
        #expect(parseError("3 yd") == .unknownUnit("yd", position: 2))
        #expect(parseError("3.5 mx") == .unknownUnit("mx", position: 4))
        #expect(parseError("1.2.3") == .invalidNumber("1.2.3", position: 0))
        #expect(parseError("3,") == .invalidNumber("3,", position: 0))
        #expect(parseError(".") == .invalidNumber(".", position: 0))
        #expect(parseError("1/0\"") == .zeroDenominator(position: 2))
        #expect(parseError("1.5/2\"") == .invalidFraction("1.5/2", position: 0))
        #expect(parseError("1/2/3\"") == .unexpectedCharacter("/", position: 3))
        #expect(parseError("/2\"") == .invalidFraction("/", position: 0))
        #expect(parseError("3 4") == .missingUnit(position: 0))
        #expect(parseError("3m 6\"") == .mixedUnitSystems(position: 0))
        #expect(parseError("1m 20cm") == .multipleMetricParts(position: 3))
        #expect(parseError("2m 5") == .missingUnit(position: 3))
        #expect(parseError("6\" 12'") == .unitOrder(position: 3))
        #expect(parseError("1' 2'") == .unitOrder(position: 3))
        #expect(parseError("1' 2\" 3\"") == .unitOrder(position: 6))
        #expect(parseError("3m-2") == .unexpectedCharacter("-", position: 2))
        #expect(parseError("--3") == .unexpectedCharacter("-", position: 1))
        #expect(parseError("3 # m") == .unexpectedCharacter("#", position: 2))
        #expect(parseError("12'-") == .unexpectedCharacter("-", position: 3))
        #expect(parseError("1" + String(repeating: "0", count: 400)) == .notFinite)
    }

    @Test func errorsHaveMessages() {
        let all: [LengthParseError] = [.empty, .unexpectedCharacter("#", position: 0), .unknownUnit("yd", position: 0),
                                       .invalidNumber("x", position: 0), .ambiguousSeparator("3,500", position: 0),
                                       .zeroDenominator(position: 0), .invalidFraction("1.5/2", position: 0), .missingUnit(position: 0),
                                       .mixedUnitSystems(position: 0), .unitOrder(position: 0), .multipleMetricParts(position: 0), .notFinite]
        for e in all { #expect(!e.description.isEmpty) }
    }

    @Test func documentUnitsConvenience() throws {
        let doc = DocumentUnits(displayUnit: .centimeter, displayPrecision: 1)
        #expect(try doc.parseLength("350") == 3.5)
        #expect(try doc.parseLength("2 m") == 2)
        #expect(throws: LengthParseError.self) { try doc.parseLength("abc") }
    }
}
