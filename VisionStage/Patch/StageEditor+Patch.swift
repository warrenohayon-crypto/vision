//
//  StageEditor+Patch.swift
//  VisionStage
//
//  The patch sheet's edits (card L1-02), each one VisionStageCore patch command applied through
//  `StageEditor.perform`, so it is one undo step on the window's undo manager. Every command is
//  given the same footprints the sheet shows (`StageDocument.patchFootprints`), so a preview and
//  what is applied agree. Foundation and VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import VisionStageCore

extension StageEditor {
    /// Applies a typed address to one break: patches it, or removes that break's address.
    /// Returns false, without touching the document, for invalid input or a node that is not a
    /// fixture.
    @discardableResult
    func applyPatchInput(_ input: PatchAddressInput, to nodeID: NodeID, dmxBreak: Int) -> Bool {
        guard let fixture = document.node(nodeID)?.kind.fixture else { return false }
        switch input {
        case .invalid:
            return false
        case .address(let a):
            guard a.isValid, a.dmxBreak == dmxBreak else { return false }
            if fixture.patch?.addresses.filter({ $0.dmxBreak == dmxBreak }) == [a] { return true }
            return perform(SetPatchAddressCommand(nodeID, a, actionName: String(localized: "Patch")))
        case .unpatch:
            guard fixture.patch?.addresses.contains(where: { $0.dmxBreak == dmxBreak }) == true else { return true }
            return perform(UnpatchCommand([nodeID], breaks: [dmxBreak], actionName: String(localized: "Unpatch")))
        }
    }

    /// Removes every address of the given fixtures (other nodes are ignored).
    @discardableResult
    func unpatch(_ nodeIDs: [NodeID]) -> Bool {
        let ids = nodeIDs.filter { document.node($0)?.kind.fixture?.patch != nil }
        guard !ids.isEmpty else { return false }
        return perform(UnpatchCommand(ids, actionName: String(localized: "Unpatch")))
    }

    /// Previews an auto-patch of `nodeIDs` against the current document (what ``autoPatch(_:options:)``
    /// would apply).
    func autoPatchPlan(_ nodeIDs: [NodeID], options: AutoPatchOptions) throws -> AutoPatchPlan {
        try AutoPatch.plan(nodeIDs, in: document, options: options, footprints: document.patchFootprints)
    }

    @discardableResult
    func autoPatch(_ nodeIDs: [NodeID], options: AutoPatchOptions) -> Bool {
        guard !nodeIDs.isEmpty else { return false }
        return perform(AutoPatchCommand(nodeIDs, options: options, footprints: document.patchFootprints,
                                        actionName: String(localized: "Auto-Patch")))
    }

    @discardableResult
    func renumber(_ nodeIDs: [NodeID], start: Int, step: Int, order: FixtureOrder, setsIDText: Bool) -> Bool {
        let ids = nodeIDs.filter { document.node($0)?.kind.fixture != nil }
        guard !ids.isEmpty, step != 0 else { return false }
        return perform(RenumberFixturesCommand(ids, start: start, step: step, order: order, setsIDText: setsIDText,
                                               actionName: String(localized: "Renumber Fixtures")))
    }

    /// Sets how many channels a catalog product uses per break (nil removes it), for fixtures
    /// without a GDTF footprint. Stored in the document; one undo step.
    @discardableResult
    func setChannelCount(_ productID: String, _ channels: Int?) -> Bool {
        let current = PatchChannelCounts(document: document)
        let next = current.setting(productID, to: channels)
        guard next != current else { return true }
        return perform(SetDocumentTablesCommand(next.edit(of: document), actionName: String(localized: "Channel Count")))
    }
}
