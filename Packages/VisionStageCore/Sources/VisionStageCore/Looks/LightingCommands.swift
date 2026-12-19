import Foundation

/// Undoable edits of looks and the cue list (card L3-01). Each builds a
/// ``SetDocumentTablesCommand`` that replaces `StageDocument.lighting` as a whole, so the inverse
/// is exact by construction and repeated edits of one cue coalesce into one undo step (pass the
/// same coalescing key to `DocumentStore.apply`). The program is small (looks × fixtures), so
/// replacing it is cheap.
public enum LightingCommands {
    public static func setProgram(_ program: LightingProgram, actionName: String) -> SetDocumentTablesCommand {
        SetDocumentTablesCommand(DocumentTablesEdit(lighting: .some(program.isEmpty ? nil : program)), actionName: actionName)
    }

    // MARK: Looks

    /// Stores a new look. Empty fixture states are dropped.
    public static func storeLook(name: String, states: [NodeID: FixtureLookState], id: LookID = LookID(),
                                 in document: StageDocument) -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        p.looks.upsert(Look(id: id, name: name, states: states.filter { !$0.value.isEmpty }))
        return setProgram(p, actionName: "Store Look")
    }

    /// Merges `states` into an existing look: attributes set in `states` replace the look's,
    /// the others are kept ("Update Look").
    public static func updateLook(_ id: LookID, merging states: [NodeID: FixtureLookState],
                                  in document: StageDocument) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard var look = p.looks[id] else { throw LightingError.unknownLook(id) }
        for (fixture, s) in states where !s.isEmpty { look.states[fixture] = s.over(look.states[fixture]) }
        p.looks.upsert(look)
        return setProgram(p, actionName: "Update Look")
    }

    /// Removes fixtures from a look (they go back to their designed state in it).
    public static func removeFixtures(_ fixtures: Set<NodeID>, from id: LookID, in document: StageDocument) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard var look = p.looks[id] else { throw LightingError.unknownLook(id) }
        for f in fixtures { look.states[f] = nil }
        p.looks.upsert(look)
        return setProgram(p, actionName: "Update Look")
    }

    public static func renameLook(_ id: LookID, to name: String, in document: StageDocument) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard var look = p.looks[id] else { throw LightingError.unknownLook(id) }
        look.name = name
        p.looks.upsert(look)
        return setProgram(p, actionName: "Rename Look")
    }

    /// Deletes a look and every cue that plays it.
    public static func deleteLook(_ id: LookID, in document: StageDocument) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard p.looks.remove(id) != nil else { throw LightingError.unknownLook(id) }
        p.cues.removeAll { $0.lookID == id }
        return setProgram(p, actionName: "Delete Look")
    }

    // MARK: Cues

    /// Adds a cue playing `cue.lookID`, after `index` (default: at the end).
    public static func addCue(_ cue: Cue, at index: Int? = nil, in document: StageDocument) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard p.looks.contains(cue.lookID) else { throw LightingError.unknownLook(cue.lookID) }
        let i = min(max(index ?? p.cues.count, 0), p.cues.count)
        p.cues.insert(cue, at: i)
        return setProgram(p, actionName: "Add Cue")
    }

    /// Stores a new look and appends a cue playing it, as one undo step ("Record Cue").
    public static func recordCue(lookName: String, states: [NodeID: FixtureLookState], cue: Cue, at index: Int? = nil,
                                 in document: StageDocument) -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        p.looks.upsert(Look(id: cue.lookID, name: lookName, states: states.filter { !$0.value.isEmpty }))
        let i = min(max(index ?? p.cues.count, 0), p.cues.count)
        p.cues.insert(cue, at: i)
        return setProgram(p, actionName: "Record Cue")
    }

    /// Edits one cue (timing, name, look). Its ID is kept.
    public static func editCue(_ id: CueID, in document: StageDocument, _ body: (inout Cue) -> Void) throws -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        guard let i = p.cueIndex(id) else { throw LightingError.unknownCue(id) }
        body(&p.cues[i])
        p.cues[i].id = id
        guard p.looks.contains(p.cues[i].lookID) else { throw LightingError.unknownLook(p.cues[i].lookID) }
        return setProgram(p, actionName: "Edit Cue")
    }

    public static func deleteCues(_ ids: Set<CueID>, in document: StageDocument) -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        p.cues.removeAll { ids.contains($0.id) }
        return setProgram(p, actionName: "Delete Cue")
    }

    /// Moves cues like SwiftUI's `onMove` (`offsets` taken out, inserted before `destination`).
    public static func moveCues(fromOffsets offsets: IndexSet, toOffset destination: Int, in document: StageDocument) -> SetDocumentTablesCommand {
        var p = document.lightingProgram
        let moving = offsets.filter { p.cues.indices.contains($0) }.map { p.cues[$0] }
        let before = offsets.filter { $0 < destination }.count
        for i in offsets.sorted(by: >) where p.cues.indices.contains(i) { p.cues.remove(at: i) }
        let at = min(max(destination - before, 0), p.cues.count)
        p.cues.insert(contentsOf: moving, at: at)
        return setProgram(p, actionName: "Move Cue")
    }
}

public enum LightingError: Error, Equatable, Sendable {
    case unknownLook(LookID)
    case unknownCue(CueID)
}

/// How the app layers fixture states before drawing them (card L3-01).
///
/// Per fixture, highest first:
/// 1. **Live DMX input** (L2-01), when Live Input runs and the fixture's universe has data. A
///    console in the room is the ground truth, so it takes the whole fixture. Fixtures on silent
///    universes are not listed by live input, so playback still shows on them.
/// 2. **Programmer**: the values being set in the Looks & Cues panel (only the attributes set).
/// 3. **Cue playback**.
/// 4. The **designed** beam (fixtures in none of the above are not listed).
public enum FixtureOutputMerge {
    public static func merge(live: [NodeID: FixtureLiveState], programmer: [NodeID: FixtureLookState],
                             playback: [NodeID: FixtureLookState]) -> [NodeID: FixtureLiveState] {
        var out: [NodeID: FixtureLiveState] = [:]
        out.reserveCapacity(playback.count + programmer.count + live.count)
        for (id, s) in playback where !s.isEmpty { out[id] = s.liveState }
        for (id, s) in programmer where !s.isEmpty { out[id] = s.over(playback[id]).liveState }
        for (id, s) in live { out[id] = s }
        return out
    }
}
