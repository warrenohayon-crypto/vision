import Foundation

// Patch commands (card L1-01). Each one resolves its new values against the document it is applied
// to and delegates to `SetNodeValuesCommand`, so the inverse is exact and the change lists exactly
// the fixtures written.

extension NodeProperty where Value == DMXPatch? {
    /// A fixture's whole patch; nil unpatches it. Throws ``PatchError/notAFixture(_:)`` for other nodes.
    public static var patch: Self {
        Self(name: "fixture.patch", get: { node in
            guard let f = node.kind.fixture else { throw PatchError.notAFixture(node.id) }
            return f.patch
        }, set: { node, value in
            guard var f = node.kind.fixture else { throw PatchError.notAFixture(node.id) }
            f.patch = value
            node.kind = .fixture(f)
        })
    }
}

/// A fixture's number and ID text, set together by renumbering.
public struct FixtureNumbering: Sendable, Hashable {
    public var fixtureIDNumeric: Int?
    public var fixtureID: String?
    public init(fixtureIDNumeric: Int?, fixtureID: String?) { self.fixtureIDNumeric = fixtureIDNumeric; self.fixtureID = fixtureID }
}

extension NodeProperty where Value == FixtureNumbering {
    public static var fixtureNumbering: Self {
        Self(name: "fixture.numbering", get: { node in
            guard let f = node.kind.fixture else { throw PatchError.notAFixture(node.id) }
            return FixtureNumbering(fixtureIDNumeric: f.fixtureIDNumeric, fixtureID: f.fixtureID)
        }, set: { node, value in
            guard var f = node.kind.fixture else { throw PatchError.notAFixture(node.id) }
            f.fixtureIDNumeric = value.fixtureIDNumeric
            f.fixtureID = value.fixtureID
            node.kind = .fixture(f)
        })
    }
}

extension DMXPatch {
    /// The patch with `address` for its break (replacing any address listed for that break).
    public func setting(_ address: DMXAddress) -> DMXPatch {
        DMXPatch(addresses: (addresses.filter { $0.dmxBreak != address.dmxBreak } + [address]).sorted { $0.dmxBreak < $1.dmxBreak })
    }

    /// The patch without the given breaks, or nil when no address is left.
    public func removing(breaks: Set<Int>) -> DMXPatch? {
        let rest = addresses.filter { !breaks.contains($0.dmxBreak) }
        return rest.isEmpty ? nil : DMXPatch(addresses: rest)
    }
}

/// Sets one break of one fixture to an address (the other breaks are kept).
public struct SetPatchAddressCommand: DocumentCommand {
    public var nodeID: NodeID
    public var address: DMXAddress
    public var actionName: String

    public init(_ nodeID: NodeID, _ address: DMXAddress, actionName: String = "Patch") {
        self.nodeID = nodeID; self.address = address; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard address.isValid else { throw PatchError.invalidAddress(address) }
        guard let node = document.node(nodeID) else { throw DocumentError.unknownNode(nodeID) }
        guard let f = node.kind.fixture else { throw PatchError.notAFixture(nodeID) }
        let patch = (f.patch ?? DMXPatch(addresses: [])).setting(address)
        return try SetNodeValuesCommand(.patch, values: [nodeID: patch], actionName: actionName).apply(to: &document)
    }
}

/// Sets the whole patch of several fixtures (nil unpatches). Addresses must be valid.
public struct SetPatchesCommand: DocumentCommand {
    public var patches: [NodeID: DMXPatch?]
    public var actionName: String

    public init(_ patches: [NodeID: DMXPatch?], actionName: String = "Patch") {
        self.patches = patches; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        for case let patch? in patches.values {
            if let bad = patch.addresses.first(where: { !$0.isValid }) { throw PatchError.invalidAddress(bad) }
        }
        let normalized = patches.mapValues { p -> DMXPatch? in
            guard let p, !p.addresses.isEmpty else { return nil }
            return DMXPatch(addresses: p.addresses.sorted { $0.dmxBreak < $1.dmxBreak })
        }
        return try SetNodeValuesCommand(.patch, values: normalized, actionName: actionName).apply(to: &document)
    }
}

/// Removes fixtures' addresses: all of them, or only the given breaks. Fixtures left without an
/// address get `patch = nil` (address 0 is never written).
public struct UnpatchCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    /// Nil removes every break.
    public var breaks: Set<Int>?
    public var actionName: String

    public init(_ nodeIDs: [NodeID], breaks: Set<Int>? = nil, actionName: String = "Unpatch") {
        self.nodeIDs = nodeIDs; self.breaks = breaks; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        var values: [NodeID: DMXPatch?] = [:]
        for id in nodeIDs {
            guard let node = document.node(id) else { throw DocumentError.unknownNode(id) }
            guard let f = node.kind.fixture else { throw PatchError.notAFixture(id) }
            let remaining: DMXPatch? = breaks.flatMap { f.patch?.removing(breaks: $0) }
            values.updateValue(remaining, forKey: id)   // not `values[id] = nil`, which would drop the key
        }
        return try SetNodeValuesCommand(.patch, values: values, actionName: actionName).apply(to: &document)
    }
}

/// Auto-patches fixtures (see ``AutoPatch/plan(_:in:options:footprints:)``), planning against the
/// document it is applied to. Throws ``PatchError/nothingToPatch(_:)`` when every fixture is
/// skipped; otherwise skipped fixtures are left as the plan says. Preview with `AutoPatch.plan`.
public struct AutoPatchCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    public var options: AutoPatchOptions
    public var footprints: PatchFootprints
    public var actionName: String

    public init(_ nodeIDs: [NodeID], options: AutoPatchOptions, footprints: PatchFootprints = PatchFootprints(),
                actionName: String = "Auto-Patch") {
        self.nodeIDs = nodeIDs; self.options = options; self.footprints = footprints; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        let plan = try AutoPatch.plan(nodeIDs, in: document, options: options, footprints: footprints)
        guard !plan.patches.isEmpty else { throw PatchError.nothingToPatch(plan.skipped) }
        return try SetNodeValuesCommand(.patch, values: plan.patches, actionName: actionName).apply(to: &document)
    }
}

/// Gives fixtures consecutive numbers (``FixtureData/fixtureIDNumeric``) in an order, and optionally
/// the same number as their ID text. Multipatch fixtures follow their parent: they are not numbered
/// themselves and take the parent's new number when the parent is renumbered.
public struct RenumberFixturesCommand: DocumentCommand {
    public var nodeIDs: [NodeID]
    public var start: Int
    public var step: Int
    public var order: FixtureOrder
    /// Also set ``FixtureData/fixtureID`` to the number, as text.
    public var setsIDText: Bool
    public var actionName: String

    public init(_ nodeIDs: [NodeID], start: Int = 1, step: Int = 1, order: FixtureOrder = .fixtureID, setsIDText: Bool = true,
                actionName: String = "Renumber Fixtures") {
        self.nodeIDs = nodeIDs; self.start = start; self.step = step; self.order = order
        self.setsIDText = setsIDText; self.actionName = actionName
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        guard step != 0 else { throw PatchError.invalidOptions }
        var fixtures: [NodeID: FixtureData] = [:]
        var leaders: [NodeID] = []
        let selected = Set(nodeIDs)
        for id in nodeIDs where fixtures[id] == nil {
            guard let node = document.node(id) else { throw DocumentError.unknownNode(id) }
            guard let f = node.kind.fixture else { throw PatchError.notAFixture(id) }
            fixtures[id] = f
            // A multipatch child whose root is also selected follows the root.
            let root = document.multipatchRoot(id)
            if root == id || !selected.contains(root) { leaders.append(id) }
        }
        let ordered = AutoPatch.order(leaders, fixtures: fixtures, by: order, in: document)
        var values: [NodeID: FixtureNumbering] = [:]
        var numberByRoot: [NodeID: FixtureNumbering] = [:]
        for (i, id) in ordered.enumerated() {
            let n = start + i * step
            let numbering = FixtureNumbering(fixtureIDNumeric: n, fixtureID: setsIDText ? String(n) : fixtures[id]!.fixtureID)
            values[id] = numbering
            numberByRoot[id] = numbering
        }
        // Followers: every scene fixture whose multipatch root was renumbered.
        for (node, f) in document.fixtures() where values[node.id] == nil && f.multipatchParentID != nil {
            let root = document.multipatchRoot(node.id)
            if let numbering = numberByRoot[root] {
                values[node.id] = FixtureNumbering(fixtureIDNumeric: numbering.fixtureIDNumeric,
                                                   fixtureID: setsIDText ? numbering.fixtureID : f.fixtureID)
            }
        }
        return try SetNodeValuesCommand(.fixtureNumbering, values: values, actionName: actionName).apply(to: &document)
    }
}
