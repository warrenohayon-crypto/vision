import Foundation

/// Text decoding for TEXT, ATTRIB and MTEXT values.
enum DXFText {
    /// `\U+XXXX` escapes (used by AutoCAD for characters outside the code page).
    static func decodeUnicodeEscapes(_ s: String) -> String {
        var out = ""
        var chars = Array(s.unicodeScalars)[...]
        while let c = chars.first {
            if c == "\\", chars.count >= 7, let u = chars.dropFirst().first, u == "U" || u == "u",
               chars.dropFirst(2).first == "+",
               let value = UInt32(String(String.UnicodeScalarView(chars.dropFirst(3).prefix(4))), radix: 16),
               let scalar = Unicode.Scalar(value) {
                out.unicodeScalars.append(scalar)
                chars = chars.dropFirst(7)
            } else {
                out.unicodeScalars.append(c)
                chars = chars.dropFirst()
            }
        }
        return out
    }

    /// TEXT/ATTRIB control codes: `%%c` ⌀, `%%d` °, `%%p` ±, `%%%` %, `%%nnn` character nnn;
    /// `%%o`/`%%u` (overline/underline toggles) are dropped.
    static func decodeSpecialCodes(_ s: String) -> String {
        guard s.contains("%%") else { return s }
        var out = ""
        var chars = Array(s)[...]
        while let c = chars.first {
            guard c == "%", chars.dropFirst().first == "%", let code = chars.dropFirst(2).first else {
                out.append(c); chars = chars.dropFirst(); continue
            }
            switch code.lowercased() {
            case "c": out.append("⌀"); chars = chars.dropFirst(3)
            case "d": out.append("°"); chars = chars.dropFirst(3)
            case "p": out.append("±"); chars = chars.dropFirst(3)
            case "%": out.append("%"); chars = chars.dropFirst(3)
            case "o", "u", "k": chars = chars.dropFirst(3)
            default:
                let digits = chars.dropFirst(2).prefix(3)
                if digits.count == 3, digits.allSatisfy(\.isNumber), let v = UInt32(String(digits)), let scalar = Unicode.Scalar(v) {
                    out.unicodeScalars.append(scalar); chars = chars.dropFirst(5)
                } else {
                    out.append(c); chars = chars.dropFirst()
                }
            }
        }
        return out
    }

    /// MTEXT inline formatting to plain text: paragraphs (`\P`) become line breaks, stacked
    /// fractions (`\Sa^b;`) become `a/b`, and font, height, colour and other codes are removed.
    static func plainMText(_ s: String) -> String {
        var out = ""
        var chars = Array(s)[...]
        // Codes that take an argument up to ';'.
        let argumentCodes: Set<Character> = ["f", "F", "H", "W", "Q", "T", "A", "C", "c", "p"]
        while let c = chars.first {
            chars = chars.dropFirst()
            switch c {
            case "{", "}":
                continue
            case "\\":
                guard let code = chars.first else { continue }
                chars = chars.dropFirst()
                switch code {
                case "P", "X": out.append("\n")
                case "~": out.append("\u{00A0}")
                case "\\", "{", "}": out.append(code)
                case "S":
                    let body = chars.prefix { $0 != ";" }
                    chars = chars.dropFirst(body.count + 1)
                    out += String(body).replacingOccurrences(of: "^", with: "/").replacingOccurrences(of: "#", with: "/")
                case "L", "l", "O", "o", "K", "k", "N":
                    continue
                default:
                    if argumentCodes.contains(code) {
                        let body = chars.prefix { $0 != ";" }
                        chars = chars.dropFirst(body.count + 1)
                    } else {
                        out.append(code)
                    }
                }
            default:
                out.append(c)
            }
        }
        return decodeSpecialCodes(out)
    }
}
