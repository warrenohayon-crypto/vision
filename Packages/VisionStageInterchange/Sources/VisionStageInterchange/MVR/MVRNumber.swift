import Foundation

/// Exact decimal text for MVR numbers.
///
/// The exporter writes metres as millimetres by moving the decimal point of the shortest
/// round-trip digits of the `Double` (`1.2345` m → `1234.5`), and the importer reads millimetre
/// text by moving it back before parsing (`1234.5` → `1234.5e-3`). Both steps are exact decimal
/// shifts and the final parse is correctly rounded, so every `Double` survives export and import
/// bit for bit. Multiplying by 0.001 after parsing would round twice and change about one value in
/// forty by one unit in the last place, which is enough to make an unchanged re-import look edited.
///
/// The text never uses an exponent: the MVR XSD's matrix pattern allows no `+` or `E`, and its CIE
/// colour pattern allows no exponent at all.
enum MVRNumber {
    /// `value × 10^shift` as plain decimal text (no exponent), from the shortest digits that
    /// round-trip `value`. Zero (either sign) is `0`; integers have no decimal point.
    /// A non-finite value has no MVR text: it gives `0` (never a trap — FIX-B). Callers check
    /// ``isWritable(_:)`` first and report what they leave out.
    static func decimal(_ value: Double, shift: Int = 0) -> String {
        guard value.isFinite else { return "0" }
        if value == 0 { return "0" }
        var text = Substring(value.description)   // "-1.25e-07", "100.0", "0.001"
        let negative = text.first == "-"
        if negative { text = text.dropFirst() }
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = text[..<e]
        }
        let integerPart: Substring, fraction: Substring
        if let dot = text.firstIndex(of: ".") {
            integerPart = text[..<dot]; fraction = text[text.index(after: dot)...]
        } else {
            integerPart = text; fraction = ""
        }
        var digits = Array(integerPart + fraction)
        // The decimal point sits after this many digits.
        var point = integerPart.count + exponent + shift
        while digits.count > 1, digits.first == "0" { digits.removeFirst(); point -= 1 }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        if digits == ["0"] { return "0" }
        let body: String
        if point <= 0 {
            body = "0." + String(repeating: "0", count: -point) + String(digits)
        } else if point >= digits.count {
            body = String(digits) + String(repeating: "0", count: point - digits.count)
        } else {
            body = String(digits[..<point]) + "." + String(digits[point...])
        }
        return negative ? "-" + body : body
    }

    /// True when `value` can be written (it is finite).
    static func isWritable(_ value: Double) -> Bool { value.isFinite }

    /// Millimetre text for a length in metres.
    static func millimetres(_ metres: Double) -> String { decimal(metres, shift: 3) }

    /// Parses decimal text as `value × 10^shift`, correctly rounded once. Accepts an optional sign,
    /// digits with an optional decimal point, and an optional `e`/`E` exponent; nil otherwise.
    static func parse(_ text: some StringProtocol, shift: Int = 0) -> Double? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        var mantissa = Substring(t)
        var exponent = 0
        if let e = mantissa.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            guard let x = Int(mantissa[mantissa.index(after: e)...]) else { return nil }
            exponent = x
            mantissa = mantissa[..<e]
        }
        var body = mantissa
        if body.first == "-" || body.first == "+" { body = body.dropFirst() }
        var sawDigit = false, sawPoint = false
        for c in body {
            if c.isASCII && c.isNumber { sawDigit = true } else if c == ".", !sawPoint { sawPoint = true } else { return nil }
        }
        guard sawDigit else { return nil }
        let (shifted, overflow) = exponent.addingReportingOverflow(shift)
        guard !overflow, let v = Double(mantissa + "e" + String(shifted)), v.isFinite else { return nil }
        return v
    }

    /// Metres from millimetre text, exactly (see the type's comment).
    static func metres(fromMillimetres text: some StringProtocol) -> Double? { parse(text, shift: -3) }
}
