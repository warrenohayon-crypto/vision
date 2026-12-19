import Foundation

/// Plays a document's cue list (card L3-01): GO, BACK, jump to a cue, release, with delays,
/// crossfades and auto-follows.
///
/// A pure value: every call takes the time (seconds on any monotonic clock), so tests drive it
/// with a fake clock and the app calls ``update(_:at:designed:)`` and ``output(at:designed:)``
/// once per displayed frame. Its output is a sparse map of fixture states for the renderer's
/// live-state path (`DocumentRenderer.setLiveStates`), never a document edit.
///
/// - **GO** fires the next cue (the first one when nothing is playing). The fade starts from what
///   is on stage at that moment, so GO during a running fade continues smoothly from there.
/// - **BACK** fades to the previous cue in the current cue's fade time, without its delay or
///   follow; BACK from the first cue fades out of the list (designed state).
/// - **Jump** (``play(_:in:at:designed:)``) fires any cue with its own delay, fade and follow.
/// - **Follow:** a cue with `followTime` fires the next cue that many seconds after its own GO.
///   Follows fire at their exact scheduled time even when frames come late, so chains are exact.
/// - Fixtures a look names that the document no longer has are passed through; the renderer
///   ignores unknown IDs and undoing the delete brings them back on stage.
public struct CuePlayer: Sendable, Equatable {
    public typealias States = [NodeID: FixtureLookState]

    struct Fade: Sendable, Equatable {
        var from: States
        var to: States
        /// When the fade itself starts (GO time + delay).
        var start: Double
        var duration: Double
        var goTime: Double
    }

    /// The cue last fired (nil before the first GO or after a release).
    public private(set) var currentCueID: CueID?
    /// Where the current cue was in the list when it fired, so GO still advances if the current
    /// cue is deleted while playing.
    private var currentIndexHint: Int?
    private var fade: Fade?
    /// What is on stage when no fade runs.
    private var settled: States = [:]
    /// When the pending auto-follow fires.
    public private(set) var followTime: Double?

    public init() {}

    // MARK: Output

    /// The playback output at `time`: sparse fixture states (unset = designed).
    public func output(at time: Double, designed: States = [:]) -> States {
        guard let f = fade else { return settled }
        if time < f.start { return f.from }
        let t = f.duration > 0 ? (time - f.start) / f.duration : 1
        return LookInterpolation.mix(f.from, f.to, t: t, designed: designed)
    }

    /// The running fade's position (0...1), or nil when no fade runs at `time`. During a delay
    /// it is 0.
    public func progress(at time: Double) -> Double? {
        guard let f = fade, time < f.start + f.duration else { return nil }
        guard time >= f.start, f.duration > 0 else { return 0 }
        return min(max((time - f.start) / f.duration, 0), 1)
    }

    /// True while the output can still change on its own (a delay or fade running, or a follow
    /// pending): the app keeps a display-rate loop going only then.
    public func isRunning(at time: Double) -> Bool {
        if followTime != nil { return true }
        guard let f = fade else { return false }
        return time < f.start + f.duration
    }

    /// The index of the current cue in `program` (nil if none, or if it was deleted).
    public func currentIndex(in program: LightingProgram) -> Int? {
        currentCueID.flatMap { program.cueIndex($0) }
    }

    /// The cue GO would fire.
    public func nextCue(in program: LightingProgram) -> Cue? {
        let i = nextIndex(in: program)
        return program.cues.indices.contains(i) ? program.cues[i] : nil
    }

    private func nextIndex(in program: LightingProgram) -> Int {
        if let i = currentIndex(in: program) { return i + 1 }
        if currentCueID != nil, let hint = currentIndexHint { return hint }  // current cue was deleted
        return 0
    }

    // MARK: Transport

    /// Fires the next cue. Returns false at the end of the list.
    @discardableResult
    public mutating func go(_ program: LightingProgram, at time: Double, designed: States = [:]) -> Bool {
        update(program, at: time, designed: designed)
        guard let cue = nextCue(in: program) else { return false }
        fire(cue, in: program, at: time, designed: designed)
        return true
    }

    /// Fires `cueID` with its own timing (the `playCue` API for presentation mode).
    @discardableResult
    public mutating func play(_ cueID: CueID, in program: LightingProgram, at time: Double, designed: States = [:]) -> Bool {
        update(program, at: time, designed: designed)
        guard let i = program.cueIndex(cueID) else { return false }
        fire(program.cues[i], in: program, at: time, designed: designed)
        return true
    }

    /// Fades back to the previous cue (or out of the list from the first cue).
    public mutating func back(_ program: LightingProgram, at time: Double, designed: States = [:]) {
        update(program, at: time, designed: designed)
        guard let i = currentIndex(in: program) else { return }
        let fadeTime = max(program.cues[i].fadeTime, 0)
        let target: States
        if i > 0 {
            let previous = program.cues[i - 1]
            target = program.states(of: previous)
            currentCueID = previous.id; currentIndexHint = i - 1
        } else {
            target = [:]
            currentCueID = nil; currentIndexHint = nil
        }
        startFade(to: target, at: time, delay: 0, duration: fadeTime, designed: designed)
        followTime = nil
    }

    /// Leaves the cue list: fades every fixture back to its designed state.
    public mutating func release(at time: Double, fadeTime: Double = 0, designed: States = [:]) {
        startFade(to: [:], at: time, delay: 0, duration: max(fadeTime, 0), designed: designed)
        currentCueID = nil; currentIndexHint = nil
        followTime = nil
        if fadeTime <= 0 { fade = nil; settled = [:] }
    }

    /// Advances to `time`: fires due follows (at their scheduled times) and settles a finished
    /// fade. Call once per frame before ``output(at:designed:)``.
    public mutating func update(_ program: LightingProgram, at time: Double, designed: States = [:]) {
        var guardCount = program.cues.count + 1
        while let due = followTime, due <= time, guardCount > 0 {
            guardCount -= 1
            followTime = nil
            if let cue = nextCue(in: program) { fire(cue, in: program, at: due, designed: designed) }
        }
        if let f = fade, time >= f.start + f.duration {
            settled = f.to
            fade = nil
        }
    }

    /// Re-reads the current cue's look after an edit (Update Look, undo …), so what is on stage
    /// follows the document. A running fade keeps its timing and heads for the new values.
    public mutating func refresh(_ program: LightingProgram) {
        guard let id = currentCueID, let i = program.cueIndex(id) else { return }
        let target = program.states(of: program.cues[i])
        currentIndexHint = i
        if fade != nil { fade!.to = target } else { settled = target }
    }

    // MARK: Internals

    private mutating func fire(_ cue: Cue, in program: LightingProgram, at time: Double, designed: States) {
        let index = program.cueIndex(cue.id)
        startFade(to: program.states(of: cue), at: time, delay: max(cue.delay, 0), duration: max(cue.fadeTime, 0), designed: designed)
        currentCueID = cue.id
        currentIndexHint = index
        if let follow = cue.followTime, let index, index + 1 < program.cues.count {
            followTime = time + max(follow, 0)
        } else {
            followTime = nil
        }
    }

    private mutating func startFade(to target: States, at time: Double, delay: Double, duration: Double, designed: States) {
        let from = output(at: time, designed: designed)
        fade = Fade(from: from, to: target, start: time + delay, duration: duration, goTime: time)
        if delay <= 0 && duration <= 0 { settled = target; fade = nil }
    }
}
