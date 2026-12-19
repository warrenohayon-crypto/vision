import Foundation
import VisionStageCore

/// Which fixtures live input drives, with what layout and from which addresses (card L2-01).
///
/// Built from the document, the DMX modes read from its GDTF files, and the patch sheet's channel
/// counts (L1-02). Rebuild it when the document changes; evaluating it is cheap enough for every
/// rendered frame.
public struct LiveFixtureMap: Sendable {
    public struct Binding: Sendable, Equatable {
        public var nodeID: NodeID
        /// What the panel shows: the fixture ID, else the node name.
        public var label: String
        public var layout: DMXModeLayout
        /// Start address per GDTF break (from 1).
        public var addresses: [Int: DMXAddress]
        public var source: Source

        public enum Source: Sendable, Equatable {
            case gdtf(fileName: String)
            /// A catalog fixture with a channel count, read through ``DefaultProfile``.
            case defaultProfile(channels: Int)
        }

        /// Every (universe, address) this fixture reads.
        public var slots: [DMXAddress] {
            layout.channels.flatMap { ch -> [DMXAddress] in
                guard let base = addresses[ch.dmxBreak] else { return [] }
                return ch.offsets.compactMap { $0 > Int.min ? base.advanced(by: $0 - 1) : nil }
            }
        }
    }

    /// Why a patched fixture is not driven.
    public enum SkipReason: Sendable, Equatable, Hashable {
        /// A catalog fixture whose product has no channel count in the patch sheet.
        case noChannelCount(productID: String?)
        /// The GDTF file is not in the document (only its summary is).
        case gdtfMissing(fileName: String)
        /// The fixture's mode is not in its GDTF.
        case modeNotFound(mode: String)
        /// The mode has no channel that live input reads.
        case noUsableChannels(mode: String)
    }

    public struct Skipped: Sendable, Equatable {
        public var nodeID: NodeID
        public var label: String
        public var reason: SkipReason
    }

    public var bindings: [Binding]
    public var skipped: [Skipped]
    /// Fixtures with no patch (not reported as problems).
    public var unpatchedCount: Int

    public init(bindings: [Binding] = [], skipped: [Skipped] = [], unpatchedCount: Int = 0) {
        self.bindings = bindings; self.skipped = skipped; self.unpatchedCount = unpatchedCount
    }

    /// Universes the patched, driven fixtures use (to join and to announce).
    public var universes: Set<Int> { Set(bindings.flatMap { $0.slots.map(\.universe) }) }

    /// - Parameters:
    ///   - gdtfLayouts: the modes of each fixture type whose GDTF file could be read.
    ///   - channelCounts: channels per catalog product (the patch sheet's table).
    public static func build(document: StageDocument, gdtfLayouts: [FixtureTypeID: [DMXModeLayout]],
                             channelCounts: [String: Int], catalog: ProductCatalog) -> LiveFixtureMap {
        var map = LiveFixtureMap()
        for (node, f) in document.fixtures() {
            let label = f.fixtureID.flatMap { $0.isEmpty ? nil : $0 } ?? node.name
            guard let patch = f.patch, patch.addresses.contains(where: \.isValid) else { map.unpatchedCount += 1; continue }
            var addresses: [Int: DMXAddress] = [:]
            for a in patch.addresses where a.isValid { addresses[PatchFootprints.gdtfBreak(forPatchBreak: a.dmxBreak)] = a }

            let layout: DMXModeLayout
            let source: Binding.Source
            if let ref = f.gdtf, let type = document.fixtureTypes[ref.fixtureTypeID] {
                guard let modes = gdtfLayouts[type.id] else {
                    map.skipped.append(Skipped(nodeID: node.id, label: label, reason: .gdtfMissing(fileName: type.fileName)))
                    continue
                }
                let wanted = f.modeName
                guard let found = modes.first(where: { $0.modeName == wanted })
                        ?? modes.first(where: { wanted != nil && $0.modeName.caseInsensitiveCompare(wanted!) == .orderedSame })
                        ?? (wanted == nil ? modes.first : nil) else {
                    map.skipped.append(Skipped(nodeID: node.id, label: label, reason: .modeNotFound(mode: wanted ?? "")))
                    continue
                }
                layout = found
                source = .gdtf(fileName: type.fileName)
            } else if let product = f.catalogProductID, let count = channelCounts[product], count > 0 {
                layout = DefaultProfile.layout(channels: count, shape: catalog.product(id: product)?.shape)
                source = .defaultProfile(channels: count)
            } else {
                map.skipped.append(Skipped(nodeID: node.id, label: label, reason: .noChannelCount(productID: f.catalogProductID)))
                continue
            }
            guard layout.channels.contains(where: { FixtureEvaluator.isUsable($0) }) else {
                map.skipped.append(Skipped(nodeID: node.id, label: label, reason: .noUsableChannels(mode: layout.modeName)))
                continue
            }
            map.bindings.append(Binding(nodeID: node.id, label: label, layout: layout, addresses: addresses, source: source))
        }
        return map
    }

    /// Evaluates every binding against `snapshot`. Fixtures whose universes have no data are left out.
    public func states(_ snapshot: UniverseStore.Snapshot) -> [NodeID: FixtureLiveState] {
        var out: [NodeID: FixtureLiveState] = [:]
        out.reserveCapacity(bindings.count)
        for b in bindings {
            if let s = FixtureEvaluator.state(layout: b.layout, addresses: b.addresses, levels: snapshot.level) { out[b.nodeID] = s }
        }
        return out
    }
}

extension FixtureEvaluator {
    /// Whether live input reads anything from this channel.
    static func isUsable(_ c: DMXModeLayout.Channel) -> Bool {
        if canonical(c.attribute) != nil || c.attribute.hasPrefix("Shutter") || isColorWheel(c.attribute) { return true }
        return c.functions.contains { canonical($0.attribute) != nil || $0.attribute.hasPrefix("Shutter") || ($0.wheel != nil && isColorWheel($0.attribute)) }
    }
}

/// The layout assumed for a catalog fixture that has a channel count but no GDTF (the built-in
/// catalog has no DMX data). Documented in the Live Input panel and the package README:
///
/// - Moving heads (`movingHead`, `movingHeadWash`): Pan, Tilt, Dimmer, Red, Green, Blue, Shutter, Zoom.
/// - Three channels on anything else: Red, Green, Blue.
/// - Otherwise: Dimmer, Red, Green, Blue, Shutter, Zoom.
///
/// Truncated to the channel count; extra channels are not read. All 8-bit. Pan −270...270°,
/// Tilt −135...135°, Zoom 5...45°; Shutter 0–7 open, 8–255 strobe 1–20 Hz.
public enum DefaultProfile {
    public static func layout(channels count: Int, shape: CatalogShape?) -> DMXModeLayout {
        let order: [String]
        if shape == .movingHead || shape == .movingHeadWash {
            order = ["Pan", "Tilt", "Dimmer", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B", "Shutter1", "Zoom"]
        } else if count == 3 {
            order = ["ColorAdd_R", "ColorAdd_G", "ColorAdd_B"]
        } else {
            order = ["Dimmer", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B", "Shutter1", "Zoom"]
        }
        let channels = order.prefix(max(count, 0)).enumerated().map { i, attr -> DMXModeLayout.Channel in
            let functions: [DMXModeLayout.Function] = switch attr {
            case "Pan": [.init(name: "Pan", attribute: "Pan", dmxFrom: 0, physicalFrom: -270, physicalTo: 270)]
            case "Tilt": [.init(name: "Tilt", attribute: "Tilt", dmxFrom: 0, physicalFrom: -135, physicalTo: 135)]
            case "Zoom": [.init(name: "Zoom", attribute: "Zoom", dmxFrom: 0, physicalFrom: 5, physicalTo: 45)]
            case "Shutter1": [.init(name: "Open", attribute: "Shutter1", dmxFrom: 0),
                              .init(name: "Strobe", attribute: "Shutter1Strobe", dmxFrom: 8, physicalFrom: 1, physicalTo: 20)]
            default: [.init(name: attr, attribute: attr, dmxFrom: 0)]
            }
            return DMXModeLayout.Channel(dmxBreak: 1, offsets: [i + 1], geometry: "Beam", attribute: attr, functions: functions)
        }
        return DMXModeLayout(modeName: "Default \(count)ch", channels: channels)
    }
}
