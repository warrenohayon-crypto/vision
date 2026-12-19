//
//  FixtureOutputHub.swift
//  VisionStage
//
//  The one writer of fixture states to a document's 3D views (card L3-01). Live DMX input
//  (L2-01), the Looks & Cues programmer and cue playback each hand their states here; the hub
//  layers them (`FixtureOutputMerge`: live DMX > programmer > playback > designed) and calls
//  `DocumentRenderer.setLiveStates` on every registered renderer. `setLiveStates` replaces the
//  whole map, so no other code may call it, or the sources would wipe each other.
//
//  Precedence decision: a console in the room is the ground truth, so a fixture that live input
//  drives shows only the console. Live input lists only fixtures whose universe has received data,
//  so switching Live Input on without a console sending leaves playback visible.
//
//  One hub per editor (`FixtureOutputHub.for(_:)`); `SpaceRig` registers its renderer.
//

import Foundation
import VisionStageCore
import VisionStageRender

@MainActor
final class FixtureOutputHub {
    private static var hubs: [ObjectIdentifier: FixtureOutputHub] = [:]

    /// The hub of `editor`'s document (created on first use).
    static func `for`(_ editor: StageEditor) -> FixtureOutputHub {
        hubs = hubs.filter { $0.value.editor != nil }
        if let h = hubs[ObjectIdentifier(editor)] { return h }
        let h = FixtureOutputHub(editor: editor)
        hubs[ObjectIdentifier(editor)] = h
        return h
    }

    /// Seconds on the monotonic clock every source uses (strobe phase, fades).
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    private weak var editor: StageEditor?
    private struct WeakRenderer { weak var renderer: DocumentRenderer? }
    private var renderers: [WeakRenderer] = []
    private(set) var live: [NodeID: FixtureLiveState] = [:]
    private(set) var programmer: [NodeID: FixtureLookState] = [:]
    private(set) var playback: [NodeID: FixtureLookState] = [:]
    /// The merged states last drawn.
    private(set) var output: [NodeID: FixtureLiveState] = [:]

    private init(editor: StageEditor) { self.editor = editor }

    // MARK: Renderers

    func register(_ renderer: DocumentRenderer) {
        renderers.removeAll { $0.renderer == nil || $0.renderer === renderer }
        renderers.append(WeakRenderer(renderer: renderer))
        renderer.setLiveStates(output, time: Self.now)
    }

    func unregister(_ renderer: DocumentRenderer) {
        renderers.removeAll { $0.renderer == nil || $0.renderer === renderer }
        renderer.setLiveStates([:], time: Self.now)
    }

    var hasRenderer: Bool { renderers.contains { $0.renderer != nil } }

    /// The designed colour and beam angle of every fixture (from the first live renderer), so
    /// fades to unset attributes are continuous. Empty without a 3D view.
    func designedStates() -> [NodeID: FixtureLookState] {
        renderers.lazy.compactMap(\.renderer).first?.designedLookStates() ?? [:]
    }

    // MARK: Sources

    /// Live DMX states (all of them; an empty map when input stops).
    func setLive(_ states: [NodeID: FixtureLiveState]) {
        live = states
        push()
    }

    /// Programmer and playback states (sparse).
    func setLooks(programmer: [NodeID: FixtureLookState], playback: [NodeID: FixtureLookState]) {
        self.programmer = programmer
        self.playback = playback
        push()
    }

    /// True while the merged output strobes (someone must keep calling ``push()`` each frame).
    var isAnimated: Bool { output.values.contains(where: \.isAnimated) }

    /// Draws the merged states. The renderers redraw only fixtures whose state changed (or strobe).
    func push() {
        let merged = FixtureOutputMerge.merge(live: live, programmer: programmer, playback: playback)
        output = merged
        let time = Self.now
        for r in renderers { r.renderer?.setLiveStates(merged, time: time) }
    }
}
