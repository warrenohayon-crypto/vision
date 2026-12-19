import Foundation

// DMX footprints: how many channels a fixture uses on each of its DMX breaks (card L1-01).
//
// Break numbering: the patch (``DMXAddress/dmxBreak``) counts breaks from 0, as MVR's
// `Address@break` does; GDTF (``GDTFModeDetails/BreakFootprint/dmxBreak``) counts them from 1.
// ``PatchFootprints/gdtfBreak(forPatchBreak:)`` is the one place that converts.

/// Where a footprint came from, in order of trust.
public enum FootprintSource: String, Sendable, Hashable, Codable {
    /// The GDTF mode's footprint for this break (``GDTFModeDetails``, read from the `.gdtf` by I-02).
    case gdtfBreak
    /// The GDTF mode's single footprint (``GDTFFixtureType/Mode/footprint``), used for break 0 of a
    /// mode without per-break details.
    case gdtfMode
    /// The caller's fallback for the fixture's catalog product (the built-in catalog has no DMX data).
    case catalogFallback
}

/// Why a footprint is unknown. Stable keys for localization.
public enum UnknownFootprintReason: String, Sendable, Hashable, Codable {
    /// The fixture has neither a GDTF type nor a catalog product with a fallback footprint.
    case noFixtureType
    /// The fixture's GDTF reference points at a type missing from the document library.
    case fixtureTypeMissing
    /// The fixture has a GDTF type but no mode name.
    case noMode
    /// The mode name is not one of the GDTF type's modes.
    case modeNotFound
    /// The mode is known but gives no footprint for this break.
    case breakNotInMode
}

/// A resolved footprint for one DMX break of one fixture.
public enum ResolvedFootprint: Sendable, Hashable {
    case known(channels: Int, source: FootprintSource)
    case unknown(UnknownFootprintReason)

    public var channels: Int? { if case .known(let c, _) = self { c } else { nil } }
    public var source: FootprintSource? { if case .known(_, let s) = self { s } else { nil } }
    public var unknownReason: UnknownFootprintReason? { if case .unknown(let r) = self { r } else { nil } }
}

/// Resolves DMX footprints from the document's GDTF library, with an optional fallback per catalog
/// product. A value: build one per check and pass it to the patch queries and commands.
public struct PatchFootprints: Sendable {
    /// Channels per break for fixtures placed from the built-in catalog, keyed by
    /// ``CatalogProduct/id``. The catalog has no DMX data, so this is empty unless the app supplies it
    /// (for example from a user's own table); fixtures with a GDTF type never use it.
    public var catalogFallback: [String: Int]

    public init(catalogFallback: [String: Int] = [:]) { self.catalogFallback = catalogFallback }

    /// The GDTF break number (from 1) for a patch break (from 0).
    public static func gdtfBreak(forPatchBreak dmxBreak: Int) -> Int { dmxBreak + 1 }
    /// The patch break number (from 0) for a GDTF break (from 1).
    public static func patchBreak(forGDTFBreak dmxBreak: Int) -> Int { dmxBreak - 1 }

    /// The fixture's footprint on one break (patch numbering, from 0).
    public func footprint(of fixture: FixtureData, dmxBreak: Int, in document: StageDocument) -> ResolvedFootprint {
        resolve(fixture, in: document).footprint(dmxBreak)
    }

    /// The breaks (patch numbering, sorted) the fixture's mode defines. Empty when the mode, or its
    /// per-break details, are unknown; a single-footprint mode or catalog fallback defines break 0.
    public func modeBreaks(of fixture: FixtureData, in document: StageDocument) -> [Int] {
        resolve(fixture, in: document).breaks
    }

    /// Everything known about one fixture's footprints.
    struct Resolved {
        /// Per-break footprints from GDTF details (patch numbering), if the mode has details.
        var perBreak: [Int: Int]?
        /// A footprint for break 0 (mode footprint or catalog fallback) when there are no details.
        var single: (channels: Int, source: FootprintSource)?
        /// Why nothing is known (when `perBreak` and `single` are nil).
        var reason: UnknownFootprintReason

        var breaks: [Int] {
            if let perBreak { return perBreak.keys.sorted() }
            return single == nil ? [] : [0]
        }

        func footprint(_ dmxBreak: Int) -> ResolvedFootprint {
            if let perBreak {
                if let c = perBreak[dmxBreak] { return .known(channels: c, source: .gdtfBreak) }
                return .unknown(.breakNotInMode)
            }
            if let single {
                return dmxBreak == 0 || single.source == .catalogFallback
                    ? .known(channels: single.channels, source: single.source) : .unknown(.breakNotInMode)
            }
            return .unknown(reason)
        }
    }

    func resolve(_ f: FixtureData, in document: StageDocument) -> Resolved {
        var reason = UnknownFootprintReason.noFixtureType
        if let ref = f.gdtf {
            if let type = document.fixtureTypes[ref.fixtureTypeID] {
                if let modeName = f.modeName {
                    let details = type.details?.modes.first { $0.name == modeName }
                    let mode = type.modes.first { $0.name == modeName }
                    if let details, !details.footprints.isEmpty {
                        var perBreak: [Int: Int] = [:]
                        for b in details.footprints where b.footprint > 0 {
                            perBreak[Self.patchBreak(forGDTFBreak: b.dmxBreak)] = b.footprint
                        }
                        if !perBreak.isEmpty { return Resolved(perBreak: perBreak, single: nil, reason: .breakNotInMode) }
                        reason = .breakNotInMode
                    } else if let fp = mode?.footprint, fp > 0 {
                        return Resolved(perBreak: nil, single: (fp, .gdtfMode), reason: .breakNotInMode)
                    } else {
                        reason = (details == nil && mode == nil) ? .modeNotFound : .breakNotInMode
                    }
                } else {
                    reason = .noMode
                }
            } else {
                reason = .fixtureTypeMissing
            }
        }
        // Catalog fallback: only for fixtures without a usable GDTF footprint.
        if let product = f.catalogProductID, let fp = catalogFallback[product], fp > 0 {
            return Resolved(perBreak: nil, single: (fp, .catalogFallback), reason: reason)
        }
        return Resolved(perBreak: nil, single: nil, reason: reason)
    }
}

/// Caches resolution per (fixture type, mode, catalog product), so a 10,000-fixture check resolves
/// each distinct type once.
struct FootprintCache {
    let footprints: PatchFootprints
    let document: StageDocument
    private struct Key: Hashable { var type: FixtureTypeID?; var mode: String?; var product: String? }
    private var cache: [Key: PatchFootprints.Resolved] = [:]

    init(_ footprints: PatchFootprints, _ document: StageDocument) { self.footprints = footprints; self.document = document }

    mutating func resolve(_ f: FixtureData) -> PatchFootprints.Resolved {
        let key = Key(type: f.gdtf?.fixtureTypeID, mode: f.modeName, product: f.catalogProductID)
        if let hit = cache[key] { return hit }
        let r = footprints.resolve(f, in: document)
        cache[key] = r
        return r
    }
}
