//
//  PatchChannelCounts.swift
//  VisionStage
//
//  The document's "channels per product" table (card L1-02). The built-in catalog has no DMX
//  data, so a fixture placed from the library has an unknown footprint until the user says how
//  many channels its product uses. The table feeds `PatchFootprints(catalogFallback:)`; fixtures
//  with a GDTF footprint never use it.
//
//  Storage: the document's `foreignData`, one entry per product, key
//  `visionstage.patch.channels.<catalog product ID>`, value the channel count in decimal digits.
//  The same place as the event details (`visionstage.event.*`, F-08): saved in the `.vstage`
//  file without a format change (no new `StageDocument` field, so no migration and no change to
//  the byte-compared v1 fixture), and edited with `SetDocumentTablesCommand`, so every change is
//  undoable. One key per product keeps unrelated edits from touching each other's values.
//  Foundation and VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import VisionStageCore

nonisolated struct PatchChannelCounts: Equatable, Sendable {
    static let keyPrefix = "visionstage.patch.channels."
    /// The largest count accepted: one break never uses more than a universe.
    static let maximum = DMXAddress.channelsPerUniverse

    /// Channels per break, by catalog product ID.
    var channels: [String: Int]

    init(_ channels: [String: Int] = [:]) { self.channels = channels }

    /// The table stored in `document`. Unreadable or out-of-range values are ignored.
    init(document: StageDocument) {
        var channels: [String: Int] = [:]
        for (key, value) in document.foreignData where key.hasPrefix(Self.keyPrefix) {
            let product = String(key.dropFirst(Self.keyPrefix.count))
            guard !product.isEmpty, let n = Int(value), (1...Self.maximum).contains(n) else { continue }
            channels[product] = n
        }
        self.channels = channels
    }

    /// The footprints to check and plan the patch with.
    var footprints: PatchFootprints { PatchFootprints(catalogFallback: channels) }

    /// The table edit that stores this table in `document`, replacing the stored one and keeping
    /// every other `foreignData` entry.
    func edit(of document: StageDocument) -> DocumentTablesEdit {
        var foreign = document.foreignData.filter { !$0.key.hasPrefix(Self.keyPrefix) }
        for (product, n) in channels where (1...Self.maximum).contains(n) {
            foreign[Self.keyPrefix + product] = String(n)
        }
        return DocumentTablesEdit(foreignData: foreign)
    }

    /// The table with one product's count set (nil or 0 removes it).
    func setting(_ product: String, to count: Int?) -> PatchChannelCounts {
        var copy = self
        if let count, count > 0 { copy.channels[product] = min(count, Self.maximum) } else { copy.channels[product] = nil }
        return copy
    }
}

extension StageDocument {
    /// The footprints the patch sheet uses for this document: GDTF first, then the document's
    /// channels-per-product table.
    nonisolated var patchFootprints: PatchFootprints { PatchChannelCounts(document: self).footprints }
}
