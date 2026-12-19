//
//  LookProgrammer.swift
//  VisionStage
//
//  The programmer of the Looks & Cues panel (card L3-01): the fixtures being edited and the
//  values set on them, like a lighting console's programmer. Values sit on top of cue playback
//  until cleared, so the designer sees them at once in 3D. "Store Look" saves what is on stage
//  (programmer over playback), "Update Look" merges the programmer into an existing look, and
//  "Recall" loads a look into the programmer for editing. UI-free (Core only), tested in
//  AppLogicTests.
//

import Foundation
import VisionStageCore

struct LookProgrammer: Equatable {
    /// What the controls can set (and release).
    enum Attribute: CaseIterable, Hashable {
        case intensity, color, panTilt, zoom, strobe
    }

    /// A fixture in the panel's list.
    struct FixtureItem: Identifiable, Equatable {
        var id: NodeID
        var name: String
        /// Fixture ID / unit text for the list ("101"), empty when none.
        var label: String
    }

    /// The fixtures the controls act on.
    var selection: Set<NodeID> = []
    /// The values set, per fixture (sparse: only the attributes touched).
    private(set) var values: [NodeID: FixtureLookState] = [:]

    var isEmpty: Bool { values.isEmpty }

    // MARK: Fixtures and selection

    /// The document's fixtures in the scene, by fixture ID number then name.
    static func fixtures(in document: StageDocument) -> [FixtureItem] {
        document.sceneNodeIDs().compactMap { id -> (FixtureItem, Int)? in
            guard let node = document.node(id), let f = node.kind.fixture else { return nil }
            let label = f.fixtureID ?? f.fixtureIDNumeric.map(String.init) ?? ""
            return (FixtureItem(id: id, name: node.name, label: label), f.fixtureIDNumeric ?? .max)
        }
        .sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            let c = a.0.name.localizedStandardCompare(b.0.name)
            return c != .orderedSame ? c == .orderedAscending : a.0.id < b.0.id
        }
        .map(\.0)
    }

    /// Follows the editor's selection (3D view, plan or patch sheet): a fixture becomes the
    /// selection, or is toggled in it when `adding`. Non-fixtures are ignored.
    mutating func editorSelected(_ id: NodeID?, in document: StageDocument, adding: Bool) {
        guard let id, document.node(id)?.kind.fixture != nil, document.isInScene(id) else { return }
        if adding {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }

    mutating func toggle(_ id: NodeID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    /// Drops fixtures the document no longer has from the selection (values are kept, so undoing
    /// a delete brings them back).
    mutating func prune(to document: StageDocument) {
        selection = selection.filter { document.contains($0) }
    }

    // MARK: Setting values (on every selected fixture)

    mutating func setIntensity(_ v: Double) { edit { $0.intensity = min(max(v, 0), 1) } }
    mutating func setColor(_ c: LookColor) {
        edit { $0.color = LookColor(red: min(max(c.red, 0), 1), green: min(max(c.green, 0), 1), blue: min(max(c.blue, 0), 1)) }
    }
    mutating func setPan(_ v: Double) { edit { $0.pan = v } }
    mutating func setTilt(_ v: Double) { edit { $0.tilt = v } }
    mutating func setPanTilt(pan: Double, tilt: Double) { edit { $0.pan = pan; $0.tilt = tilt } }
    mutating func setZoom(_ v: Double) { edit { $0.zoom = min(max(v, 1), 120) } }
    /// Strobe rate in Hz; 0 opens the shutter.
    mutating func setStrobe(_ hz: Double) { edit { $0.strobe = max(hz, 0) } }

    /// Removes one attribute from the selected fixtures (the layer below shows again).
    mutating func release(_ attribute: Attribute) {
        for id in selection {
            guard var s = values[id] else { continue }
            switch attribute {
            case .intensity: s.intensity = nil
            case .color: s.color = nil
            case .panTilt: s.pan = nil; s.tilt = nil
            case .zoom: s.zoom = nil
            case .strobe: s.strobe = nil
            }
            values[id] = s.isEmpty ? nil : s
        }
    }

    /// Clears every value (the programmer no longer affects the stage). Keeps the selection.
    mutating func clear() { values = [:] }

    private mutating func edit(_ body: (inout FixtureLookState) -> Void) {
        for id in selection {
            var s = values[id] ?? FixtureLookState()
            body(&s)
            values[id] = s
        }
    }

    // MARK: What the controls show

    /// The state shown for the selection: the first selected fixture (in `order`) with the
    /// programmer over `onStage` (playback output), so the sliders start where the stage is.
    func displayed(order: [NodeID], onStage: [NodeID: FixtureLookState]) -> FixtureLookState {
        guard let first = order.first(where: selection.contains) ?? selection.min() else { return FixtureLookState() }
        return (values[first] ?? FixtureLookState()).over(onStage[first])
    }

    /// Whether any selected fixture has `attribute` set in the programmer.
    func isSet(_ attribute: Attribute) -> Bool {
        selection.contains { id in
            guard let s = values[id] else { return false }
            switch attribute {
            case .intensity: return s.intensity != nil
            case .color: return s.color != nil
            case .panTilt: return s.pan != nil || s.tilt != nil
            case .zoom: return s.zoom != nil
            case .strobe: return s.strobe != nil
            }
        }
    }

    // MARK: Looks

    /// What "Store Look" saves: the programmer over the playback output (what is on stage,
    /// without live DMX input).
    func stageStates(over playback: [NodeID: FixtureLookState]) -> [NodeID: FixtureLookState] {
        var out = playback
        for (id, s) in values { out[id] = s.over(playback[id]) }
        return out.filter { !$0.value.isEmpty }
    }

    func storeLookCommand(name: String, id: LookID = LookID(), playback: [NodeID: FixtureLookState],
                          in document: StageDocument) -> SetDocumentTablesCommand {
        LightingCommands.storeLook(name: name, states: stageStates(over: playback), id: id, in: document)
    }

    /// "Update Look": the programmer's values merged into `lookID` (attributes not set in the
    /// programmer keep the look's values).
    func updateLookCommand(_ lookID: LookID, in document: StageDocument) throws -> SetDocumentTablesCommand {
        try LightingCommands.updateLook(lookID, merging: values, in: document)
    }

    /// "Record Cue": stores what is on stage as a new look and appends a cue playing it.
    func recordCueCommand(lookName: String, fadeTime: Double, playback: [NodeID: FixtureLookState],
                          in document: StageDocument) -> (command: SetDocumentTablesCommand, cue: Cue) {
        let cue = Cue(lookID: LookID(), fadeTime: fadeTime)
        return (LightingCommands.recordCue(lookName: lookName, states: stageStates(over: playback), cue: cue, in: document), cue)
    }

    /// Loads a look into the programmer for editing: its fixtures become the selection and their
    /// values replace the programmer's.
    mutating func recall(_ look: Look) {
        for (id, s) in look.states { values[id] = s }
        selection = Set(look.states.keys)
    }

    /// "Look 1", "Look 2" … the first unused number.
    static func nextLookName(in program: LightingProgram) -> String {
        let names = Set(program.looks.values.map(\.name))
        var n = program.looks.count + 1
        while names.contains(lookName(n)) { n += 1 }
        return lookName(n)
    }

    private static func lookName(_ n: Int) -> String {
        String(localized: "Look \(n)", comment: "Default name of a stored look, with its number.")
    }
}
