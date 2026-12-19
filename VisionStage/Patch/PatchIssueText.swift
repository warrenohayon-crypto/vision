//
//  PatchIssueText.swift
//  VisionStage
//
//  Sentences for the patch core's coded issues and auto-patch skips (card L1-02). The core gives
//  codes and parameters only (`PatchIssue`, `UnknownFootprintReason`, `AutoPatchSkip.Reason`);
//  the words are here, in English and French (Localizable.xcstrings, symbolic `patch.*` keys).
//  Numbers are passed as plain digit strings: addresses are never written with a grouping
//  separator. Foundation and VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import VisionStageCore

/// Names the fixtures an issue mentions. Built by `PatchIndex`; a closure here keeps the sentences
/// independent of where the names come from.
nonisolated struct PatchNamer: Sendable {
    /// The fixture's label ("101 · Mac Aura 3").
    var fixture: @Sendable (NodeID) -> String
    /// True when the fixture has more than one DMX break, so a slot needs its break number.
    var isMultiBreak: @Sendable (NodeID) -> Bool

    func slot(_ s: PatchSlot) -> String {
        let name = fixture(s.nodeID)
        guard isMultiBreak(s.nodeID) else { return name }
        let b = PatchFormat.dmxBreak(s.dmxBreak)
        return String(localized: "patch.slot", defaultValue: "\(name) (break \(b))",
                      comment: "A fixture and one of its DMX breaks, in patch issue sentences. Break numbers count from 1.")
    }

    /// Up to five names, then "and N more".
    func list(_ ids: [NodeID]) -> String {
        let shown = ids.prefix(5).map(fixture)
        let list = shown.formatted(.list(type: .and))
        guard ids.count > shown.count else { return list }
        let more = PatchFormat.number(ids.count - shown.count)
        return String(localized: "patch.list.more", defaultValue: "\(list) and \(more) more",
                      comment: "A list of fixture names cut short: the names, then how many more fixtures there are.")
    }
}

nonisolated enum PatchIssueText {
    /// The heading of an issue group in the issues panel.
    static func title(_ code: PatchIssue.Code) -> String {
        switch code {
        case .overlap:
            String(localized: "patch.group.overlap", defaultValue: "Overlapping Addresses", comment: "Patch issues panel: group heading.")
        case .exceedsUniverse:
            String(localized: "patch.group.exceedsUniverse", defaultValue: "Past Channel 512", comment: "Patch issues panel: group heading. Fixtures whose channels run past the end of their universe.")
        case .invalidAddress:
            String(localized: "patch.group.invalidAddress", defaultValue: "Invalid Addresses", comment: "Patch issues panel: group heading.")
        case .unknownFootprint:
            String(localized: "patch.group.unknownFootprint", defaultValue: "Unknown Channel Counts", comment: "Patch issues panel: group heading. Fixtures whose number of DMX channels is not known.")
        case .duplicateBreak:
            String(localized: "patch.group.duplicateBreak", defaultValue: "Break Patched Twice", comment: "Patch issues panel: group heading. A fixture lists the same DMX break more than once.")
        case .duplicateFixtureNumber:
            String(localized: "patch.group.duplicateFixtureNumber", defaultValue: "Duplicate Fixture Numbers", comment: "Patch issues panel: group heading.")
        case .duplicateFixtureID:
            String(localized: "patch.group.duplicateFixtureID", defaultValue: "Duplicate Fixture IDs", comment: "Patch issues panel: group heading.")
        }
    }

    /// One issue as a sentence.
    static func sentence(_ issue: PatchIssue, names: PatchNamer) -> String {
        switch issue {
        case let .overlap(slot, other, universe, channels):
            let a = names.slot(slot), b = names.slot(other)
            let u = PatchFormat.number(universe), c = PatchFormat.range(channels)
            return String(localized: "patch.issue.overlap", defaultValue: "\(a) overlaps \(b) in universe \(u) (channels \(c)).",
                          comment: "Patch issue: two fixtures share DMX channels. 1: fixture, 2: other fixture, 3: universe, 4: shared channels (\"12–24\").")
        case let .exceedsUniverse(slot, universe, address, footprint):
            let a = names.slot(slot), start = "\(universe).\(address)", n = PatchFormat.number(footprint)
            return String(localized: "patch.issue.exceedsUniverse", defaultValue: "\(a) starts at \(start) and needs \(n) channels: it runs past channel 512.",
                          comment: "Patch issue. 1: fixture, 2: start address (universe.address), 3: channel count.")
        case let .invalidAddress(slot, universe, address):
            let a = names.slot(slot), at = "\(universe).\(address)"
            return String(localized: "patch.issue.invalidAddress", defaultValue: "\(a) has an invalid address (\(at)).",
                          comment: "Patch issue. 1: fixture, 2: the address as stored (universe.address).")
        case let .unknownFootprint(slot, reason):
            let a = names.slot(slot), why = Self.reason(reason)
            return String(localized: "patch.issue.unknownFootprint", defaultValue: "\(a): channel count unknown (\(why)). Counted as one channel.",
                          comment: "Patch issue (warning). 1: fixture, 2: why the count is unknown.")
        case let .duplicateBreak(slot):
            let a = names.fixture(slot.nodeID), b = PatchFormat.dmxBreak(slot.dmxBreak)
            return String(localized: "patch.issue.duplicateBreak", defaultValue: "\(a) lists DMX break \(b) more than once.",
                          comment: "Patch issue. 1: fixture, 2: break number (from 1).")
        case let .duplicateFixtureNumber(number, nodes):
            let n = PatchFormat.number(number), list = names.list(nodes)
            return String(localized: "patch.issue.duplicateFixtureNumber", defaultValue: "Fixture number \(n) is shared by \(list).",
                          comment: "Patch issue. 1: fixture number, 2: list of fixtures.")
        case let .duplicateFixtureID(text, nodes):
            let list = names.list(nodes)
            return String(localized: "patch.issue.duplicateFixtureID", defaultValue: "Fixture ID “\(text)” is shared by \(list).",
                          comment: "Patch issue. 1: fixture ID text, 2: list of fixtures.")
        }
    }

    /// Why a footprint is unknown, as a clause.
    static func reason(_ reason: UnknownFootprintReason) -> String {
        switch reason {
        case .noFixtureType:
            String(localized: "patch.reason.noFixtureType", defaultValue: "no GDTF type and no channel count for its product", comment: "Why a fixture's DMX channel count is unknown (a clause inside a sentence).")
        case .fixtureTypeMissing:
            String(localized: "patch.reason.fixtureTypeMissing", defaultValue: "its GDTF type is missing from the document", comment: "Why a fixture's DMX channel count is unknown (a clause inside a sentence).")
        case .noMode:
            String(localized: "patch.reason.noMode", defaultValue: "no DMX mode chosen", comment: "Why a fixture's DMX channel count is unknown (a clause inside a sentence).")
        case .modeNotFound:
            String(localized: "patch.reason.modeNotFound", defaultValue: "its DMX mode is not in its GDTF type", comment: "Why a fixture's DMX channel count is unknown (a clause inside a sentence).")
        case .breakNotInMode:
            String(localized: "patch.reason.breakNotInMode", defaultValue: "its DMX mode has no such break", comment: "Why a fixture's DMX channel count is unknown (a clause inside a sentence).")
        }
    }

    /// Why auto-patch left a fixture out. `wasUnpatched`: the fixture had a patch and loses it
    /// (``AutoPatchSkip/Reason/noSpace`` with an old address, whose channels were given away).
    static func skip(_ reason: AutoPatchSkip.Reason, wasUnpatched: Bool = false) -> String {
        switch reason {
        case .notAFixture:
            return String(localized: "patch.skip.notAFixture", defaultValue: "Not a fixture.", comment: "Auto-patch preview: why an item is left out.")
        case let .unknownFootprint(dmxBreak, why):
            let b = PatchFormat.dmxBreak(dmxBreak), r = Self.reason(why)
            return String(localized: "patch.skip.unknownFootprint", defaultValue: "Break \(b): channel count unknown (\(r)).",
                          comment: "Auto-patch preview: why a fixture is left out. 1: break number (from 1), 2: why the count is unknown.")
        case let .footprintTooLarge(dmxBreak, channels):
            let b = PatchFormat.dmxBreak(dmxBreak), n = PatchFormat.number(channels)
            return String(localized: "patch.skip.footprintTooLarge", defaultValue: "Break \(b) needs \(n) channels, more than fit in the space allowed.",
                          comment: "Auto-patch preview: why a fixture is left out. 1: break number (from 1), 2: channel count.")
        case .noSpace:
            return wasUnpatched
                ? String(localized: "patch.skip.noSpaceUnpatched", defaultValue: "No free channels left: its current address will be removed.", comment: "Auto-patch preview: a fixture that found no room and loses its old address.")
                : String(localized: "patch.skip.noSpace", defaultValue: "No free channels left.", comment: "Auto-patch preview: why a fixture is left out.")
        }
    }

    /// A short label for the issues column of the table.
    static func severityLabel(_ severity: PatchIssue.Severity) -> String {
        switch severity {
        case .error: String(localized: "patch.severity.error", defaultValue: "Error", comment: "Patch issue severity.")
        case .warning: String(localized: "patch.severity.warning", defaultValue: "Warning", comment: "Patch issue severity.")
        }
    }
}
