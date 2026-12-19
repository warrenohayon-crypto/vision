import Foundation
import Testing
@testable import VisionStageCore

/// The exact change between two documents, computed by brute force. Commands report a change that
/// must match this for `added`/`removed`, and cover it for `changed`/`tables`.
func referenceChange(from before: StageDocument, to after: StageDocument) -> DocumentChange {
    let oldIDs = Set(before.nodes.ids), newIDs = Set(after.nodes.ids)
    var change = DocumentChange(added: newIDs.subtracting(oldIDs), removed: oldIDs.subtracting(newIDs))
    for id in oldIDs.intersection(newIDs) where before.node(id) != after.node(id) { change.changed.insert(id) }
    if before.info != after.info { change.tables.insert(.info) }
    if before.units != after.units { change.tables.insert(.units) }
    if before.layers != after.layers { change.tables.insert(.layers) }
    if before.classes != after.classes { change.tables.insert(.classes) }
    if before.materials != after.materials { change.tables.insert(.materials) }
    if before.meshes != after.meshes { change.tables.insert(.meshes) }
    if before.recordFormats != after.recordFormats { change.tables.insert(.recordFormats) }
    if before.hangingPositions != after.hangingPositions { change.tables.insert(.hangingPositions) }
    if before.fixtureTypes != after.fixtureTypes { change.tables.insert(.fixtureTypes) }
    if before.foreignData != after.foreignData { change.tables.insert(.foreignData) }
    if before.symbols != after.symbols { change.tables.insert(.symbols) }
    if before.sceneRootIDs != after.sceneRootIDs { change.tables.insert(.sceneRoots) }
    if before.lighting != after.lighting { change.tables.insert(.lighting) }
    if before.presentation != after.presentation { change.tables.insert(.presentation) }
    if before.sheets != after.sheets { change.tables.insert(.sheets) }
    return change
}

/// Checks a reported change against the brute-force one.
func expectChange(_ reported: DocumentChange, from before: StageDocument, to after: StageDocument,
                  sourceLocation: SourceLocation = #_sourceLocation) {
    let reference = referenceChange(from: before, to: after)
    #expect(reported.added == reference.added, "added", sourceLocation: sourceLocation)
    #expect(reported.removed == reference.removed, "removed", sourceLocation: sourceLocation)
    #expect(reported.changed.isSuperset(of: reference.changed),
            "missed changed nodes: \(reference.changed.subtracting(reported.changed))", sourceLocation: sourceLocation)
    let common = Set(before.nodes.ids).intersection(after.nodes.ids)
    #expect(reported.changed.isSubset(of: common), "changed must exist before and after", sourceLocation: sourceLocation)
    #expect(reported.tables.isSuperset(of: reference.tables),
            "missed tables: \(reference.tables.subtracting(reported.tables).rawValue)", sourceLocation: sourceLocation)
}

/// Applies a command, its inverse, and the command again, checking each result and change.
/// Returns the document after the command.
@discardableResult
func checkApplyUndoRedo(_ command: any DocumentCommand, on start: StageDocument,
                        sourceLocation: SourceLocation = #_sourceLocation) throws -> (after: StageDocument, change: DocumentChange) {
    var doc = start
    let applied = try command.apply(to: &doc)
    let after = doc
    expectChange(applied.change, from: start, to: after, sourceLocation: sourceLocation)

    let undone = try applied.inverse.apply(to: &doc)
    #expect(doc == start, "undo must restore the document exactly", sourceLocation: sourceLocation)
    expectChange(undone.change, from: after, to: start, sourceLocation: sourceLocation)

    let redone = try command.apply(to: &doc)
    #expect(doc == after, "redo must reproduce the result", sourceLocation: sourceLocation)
    expectChange(redone.change, from: start, to: after, sourceLocation: sourceLocation)

    _ = try redone.inverse.apply(to: &doc)
    #expect(doc == start, "the redo's inverse must restore too", sourceLocation: sourceLocation)
    return (after, applied.change)
}

/// A small deterministic random number generator (SplitMix64), so randomized tests are reproducible.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension StageDocument {
    /// The first scene node with this name (sample documents have unique names where tests need them).
    func id(named name: String) -> NodeID? {
        sceneNodeIDs().first { node($0)?.name == name }
    }
}
