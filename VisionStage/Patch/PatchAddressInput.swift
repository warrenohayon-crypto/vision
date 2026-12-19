//
//  PatchAddressInput.swift
//  VisionStage
//
//  Typing a DMX address in the patch sheet (card L1-02): "2.101" (universe 2, address 101), a
//  bare address in the row's universe, or an absolute address above 512. Foundation and
//  VisionStageCore only, so it is tested on a Mac (AppLogicTests).
//

import Foundation
import VisionStageCore

/// What a typed address means. Parsing never goes through `Double`, so "2.101" is never 2.101.
nonisolated enum PatchAddressInput: Equatable, Sendable {
    /// Patch the break at this address.
    case address(DMXAddress)
    /// Remove the break's address (empty text, "0" or "-").
    case unpatch
    /// Not an address; the field turns red and nothing is applied.
    case invalid

    /// The separators accepted between universe and address: "2.101", "2/101", "2:101", "2-101",
    /// "2,101" (a French keyboard's decimal key) and "2 101".
    static let separators: Set<Character> = [".", "/", ":", "-", ",", " "]

    /// Parses the address column's text.
    /// - A bare number from 1 to 512 is an address in `universe` (the row's universe, or 1).
    /// - A bare number above 512 is an absolute address: (universe − 1) × 512 + address.
    /// - "u.a" is universe `u`, address `a`.
    /// The result keeps `dmxBreak`.
    static func parseAddress(_ text: String, universe: Int?, dmxBreak: Int) -> PatchAddressInput {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == "0" || t == "-" || t == "–" { return .unpatch }
        if let n = integer(t) {
            if n == 0 { return .unpatch }
            if n <= DMXAddress.channelsPerUniverse {
                return valid(DMXAddress(dmxBreak: dmxBreak, universe: universe ?? 1, address: n))
            }
            guard let a = DMXAddress(dmxBreak: dmxBreak, absolute: n) else { return .invalid }
            return valid(a)
        }
        // "u.a": split at the separator; both halves must be plain integers. Spaces around a
        // separator are ignored ("2 . 101"); a space alone separates too ("2 101").
        let compact = t.filter { !$0.isWhitespace }
        let parts: [Substring]
        if compact.contains(where: { separators.contains($0) }) {
            guard let index = compact.firstIndex(where: { separators.contains($0) }) else { return .invalid }
            parts = [compact[..<index], compact[compact.index(after: index)...]]
        } else {
            parts = t.split(whereSeparator: \.isWhitespace)
        }
        guard parts.count == 2, let uValue = integer(parts[0]), let aValue = integer(parts[1]) else { return .invalid }
        return valid(DMXAddress(dmxBreak: dmxBreak, universe: uValue, address: aValue))
    }

    /// Parses the universe column's text: a new universe for the break, keeping its address (or
    /// address 1 for an unpatched break). Empty text or "0" unpatches.
    static func parseUniverse(_ text: String, address: Int?, dmxBreak: Int) -> PatchAddressInput {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == "-" || t == "–" { return .unpatch }
        guard let u = integer(t) else { return .invalid }
        if u == 0 { return .unpatch }
        return valid(DMXAddress(dmxBreak: dmxBreak, universe: u, address: address ?? 1))
    }

    private static func valid(_ a: DMXAddress) -> PatchAddressInput { a.isValid ? .address(a) : .invalid }

    /// A non-negative decimal integer made of ASCII digits only (no sign, no grouping), small
    /// enough not to overflow.
    private static func integer<S: StringProtocol>(_ s: S) -> Int? {
        guard !s.isEmpty, s.count <= 12, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(s)
    }
}

/// How addresses are written in the patch sheet. Never locale-grouped ("1 024" would not parse back).
nonisolated enum PatchFormat {
    /// "2.101".
    static func address(_ a: DMXAddress) -> String { "\(a.universe).\(a.address)" }

    /// Plain digits, no grouping.
    static func number(_ n: Int) -> String { String(n) }

    /// A channel range: "12" or "12–24".
    static func range(_ r: ClosedRange<Int>) -> String {
        r.lowerBound == r.upperBound ? String(r.lowerBound) : "\(r.lowerBound)–\(r.upperBound)"
    }

    /// The DMX break as shown: from 1, as GDTF and consoles number DMX inputs (the patch stores
    /// it from 0, as MVR does).
    static func dmxBreak(_ patchBreak: Int) -> String { String(PatchFootprints.gdtfBreak(forPatchBreak: patchBreak)) }
}
