import Foundation

extension LinearUnit {
    /// The unit for a metres-per-unit factor: a named unit when it matches one (to 1e-6
    /// relative), otherwise a custom one named after the factor. Nil outside 1 nm … 1,000 km
    /// per unit: such a factor is a broken file, and its inverse (1e-320 → infinity) trapped in
    /// the coordinate conversion (FIX-B). The file's unit is then unknown and the fallback applies.
    public static func fromMetresPerUnit(_ factor: Double) -> LinearUnit? {
        guard factor.isFinite, factor >= 1e-9, factor <= 1e6 else { return nil }
        let named: [LinearUnit] = [.millimetre, .centimetre, .decimetre, .metre, .kilometre, .inch, .foot, .yard]
        if let match = named.first(where: { abs($0.metresPerUnit - factor) <= 1e-6 * factor }) { return match }
        return LinearUnit(metresPerUnit: factor, name: String(format: "%g m", factor))
    }
}

/// Unit and up-axis metadata of USD layers, which Model I/O does not expose (R-03 §3.1:
/// a centimetre USD came in 100× too large). I-06.
public enum USDLayerMetadata {
    public struct Values: Sendable, Equatable {
        /// `metersPerUnit`, if authored.
        public var metersPerUnit: Double?
        /// `upAxis`, if authored.
        public var upAxis: UpAxis?
        /// The layer's metadata could be read at all (false for binary crate layers).
        public var readable: Bool

        public init(metersPerUnit: Double? = nil, upAxis: UpAxis? = nil, readable: Bool) {
            self.metersPerUnit = metersPerUnit; self.upAxis = upAxis; self.readable = readable
        }
    }

    /// USD's fallback when `metersPerUnit` is not authored (OpenUSD `UsdGeomLinearUnits`): centimetres.
    public static let unauthoredMetersPerUnit = 0.01

    /// Reads the root layer's metadata from a `.usda`, `.usdc`/`.usd` or `.usdz` file's bytes.
    public static func read(data: Data) -> Values {
        if data.starts(with: Array("PK".utf8)) {
            // USDZ: the first layer in the package is the root layer.
            guard let archive = try? ZipArchive(data: data),
                  let first = archive.entries.first(where: { e in ["usda", "usdc", "usd"].contains((e.name as NSString).pathExtension.lowercased()) }),
                  let layer = try? archive.read(first) else { return Values(readable: false) }
            return read(data: layer)
        }
        if data.starts(with: Array("PXR-USDC".utf8)) {
            return USDCrateMetadata.read(data) ?? Values(readable: false)
        }
        let head = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        guard head.hasPrefix("#usda") else { return Values(readable: false) }
        return parseText(head)
    }

    /// Parses the layer metadata block `( … )` that follows the `#usda` line.
    static func parseText(_ text: String) -> Values {
        guard let block = metadataBlock(in: text) else { return Values(readable: true) }
        var values = Values(readable: true)
        if let m = block.firstMatch(of: /(?m)^\s*metersPerUnit\s*=\s*([-+0-9.eE]+)/), let v = Double(m.1), v > 0 {
            values.metersPerUnit = v
        }
        if let m = block.firstMatch(of: /(?m)^\s*upAxis\s*=\s*"([A-Za-z])"/) {
            values.upAxis = UpAxis(rawValue: m.1.lowercased())
        }
        return values
    }

    /// The text between the first top-level `(` after the header line and its matching `)`,
    /// skipping quoted strings; nil if the layer has no metadata block.
    private static func metadataBlock(in text: String) -> Substring? {
        guard let headerEnd = text.firstIndex(of: "\n") else { return nil }
        var i = text.index(after: headerEnd)
        // Only whitespace and comments may precede the block.
        while i < text.endIndex {
            let c = text[i]
            if c == "(" { break }
            if c == "#" { i = text[i...].firstIndex(of: "\n") ?? text.endIndex; continue }
            if !c.isWhitespace { return nil }
            i = text.index(after: i)
        }
        guard i < text.endIndex else { return nil }
        let start = text.index(after: i)
        var depth = 1
        var j = start
        var quote: Character? = nil
        while j < text.endIndex {
            let c = text[j]
            if let q = quote {
                if c == "\\" { j = text.index(after: j) } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "(" {
                depth += 1
            } else if c == ")" {
                depth -= 1
                if depth == 0 { return text[start..<j] }
            }
            if j < text.endIndex { j = text.index(after: j) }
        }
        return nil
    }
}

/// FBX global settings: `UnitScaleFactor` is centimetres per file unit (1 = cm, 100 = m,
/// 2.54 = inch); `UpAxis` 0/1/2 = X/Y/Z with `UpAxisSign`. Assimp reports them as scene
/// metadata but does not apply them (R-03 §4). I-06.
public enum FBXGlobalSettings {
    public static func unit(unitScaleFactor: Double) -> LinearUnit? {
        LinearUnit.fromMetresPerUnit(unitScaleFactor * 0.01)
    }

    /// The up-axis for FBX's `UpAxis`/`UpAxisSign`; nil for X-up or negative axes (reported).
    public static func upAxis(axis: Int, sign: Int) -> UpAxis? {
        guard sign >= 0 else { return nil }
        switch axis {
        case 1: return .y
        case 2: return .z
        default: return nil
        }
    }
}
