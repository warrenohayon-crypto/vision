//
//  PlanSceneModel.swift
//  VisionStage
//
//  Keeps the plan view's display list in step with the document (card D2-01). Full builds run
//  off the main thread, one at a time: while one builds, the view keeps drawing the previous one,
//  and requests that arrive meanwhile collapse into one. UI-free.
//
//  PERF-02: an ordinary edit does not rebuild. The model follows the store's change events and
//  updates the list in place on the main thread (`PlanDisplayList.update`, O(changed)); the
//  renderer then copies only the ranges that changed (`delta(since:)`). Layer, class and symbol
//  edits, a new projection, new object corners and opening a document still rebuild.
//

import Foundation
import Observation
import VisionStageCore

@MainActor
@Observable
final class PlanSceneModel {
    /// What a list was built from.
    struct Key: Equatable, Sendable {
        var revision: Int
        var projection: PlanProjection
        var cornersVersion: Int
    }

    /// Not observed: views watch `version` (so updating the list in place doesn't notify twice).
    @ObservationIgnored private(set) var list = PlanDisplayList()
    /// Bumped whenever `list` changes.
    private(set) var version = 0
    private(set) var builtKey: Key?
    /// How long the last full build took (for the status line and perf notes).
    private(set) var lastBuildDuration: Duration?
    /// How long the last in-place update took.
    @ObservationIgnored private(set) var lastUpdateDuration: Duration?
    /// Full builds and in-place updates so far (tests and perf notes).
    @ObservationIgnored private(set) var buildCount = 0
    @ObservationIgnored private(set) var updateCount = 0

    private struct Job {
        var key: Key
        var document: StageDocument
        var corners: () -> [NodeID: [SIMD3<Double>]]
        var cornersOf: (NodeID) -> [SIMD3<Double>]?
        /// Build even if `key` is built (to clear holes).
        var rebuild = false
    }

    @ObservationIgnored private var isBuilding = false
    @ObservationIgnored private var pending: Job?
    @ObservationIgnored private var requestedKey: Key?
    /// Waiters for `settle()`.
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    // Following a store.
    @ObservationIgnored private weak var store: DocumentStore?
    @ObservationIgnored private var observer: DocumentStore.ObserverToken?
    /// Net change from `builtKey.revision` to the store's revision; nil when unknown (rebuild).
    @ObservationIgnored private var changeSinceList: DocumentChange?
    /// Net change since the running build's snapshot.
    @ObservationIgnored private var changeSinceBuild: DocumentChange?
    /// What each in-place update wrote, by the version it produced (the last few).
    @ObservationIgnored private var deltas: [(version: Int, delta: PlanDisplayList.Delta)] = []

    /// Follows `store`'s changes so later requests can update the list in place.
    func follow(_ store: DocumentStore) {
        guard self.store !== store else { return }
        if let old = self.store, let observer { old.removeChangeObserver(observer) }
        self.store = store
        changeSinceList = nil
        changeSinceBuild = nil
        observer = store.addChangeObserver { [weak self] event in self?.note(event) }
    }

    private func note(_ event: DocumentStore.ChangeEvent) {
        func fold(_ c: inout DocumentChange?) {
            if event.origin == .replace { c = nil } else { c?.formThen(event.change) }
        }
        fold(&changeSinceList)
        fold(&changeSinceBuild)
    }

    /// Asks for a list for `document` at `key`; does nothing if it is already built or building.
    /// `corners` (all object corners) is only evaluated for a full build; `cornersOf` gives one
    /// node's corners for an in-place update.
    func request(_ document: StageDocument, key: Key, corners: @autoclosure @escaping () -> [NodeID: [SIMD3<Double>]],
                 cornersOf: @escaping (NodeID) -> [SIMD3<Double>]? = { _ in nil }) {
        guard key != requestedKey else { return }
        requestedKey = key
        pending = Job(key: key, document: document, corners: corners, cornersOf: cornersOf)
        startNext()
    }

    /// Returns once no build is running or waiting.
    func settle() async {
        guard isBuilding || pending != nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// The ranges written since version `uploaded`, or nil when a full upload is needed.
    func delta(since uploaded: Int) -> PlanDisplayList.Delta? {
        guard uploaded < version else { return PlanDisplayList.Delta() }
        let needed = deltas.filter { $0.version > uploaded }
        guard needed.count == version - uploaded else { return nil }
        var merged = PlanDisplayList.Delta()
        for d in needed { merged.formUnion(d.delta) }
        return merged
    }

    private func startNext() {
        guard !isBuilding, let job = pending else {
            if !isBuilding, pending == nil { waiters.forEach { $0.resume() }; waiters = [] }
            return
        }
        pending = nil
        if (job.key == builtKey && !job.rebuild) || updateInPlace(job) {
            startNext()
            return
        }
        isBuilding = true
        // Changes from here on can be applied to the result only if it is the store's document now.
        let snapshotIsCurrent = store.map { $0.revision == job.key.revision } ?? false
        changeSinceBuild = snapshotIsCurrent ? DocumentChange() : nil
        Task {
            let clock = ContinuousClock()
            let start = clock.now
            let corners = job.corners()
            let built = await Task.detached(priority: .userInitiated) {
                PlanDisplayList.build(job.document, projection: job.key.projection, objectCorners: corners)
            }.value
            lastBuildDuration = clock.now - start
            list = built
            builtKey = job.key
            buildCount += 1
            deltas.removeAll()
            version += 1
            changeSinceList = changeSinceBuild
            changeSinceBuild = nil
            isBuilding = false
            startNext()
        }
    }

    /// Applies the store's changes since the list to the list, on the main thread. False when it
    /// can't (another projection or corners, an unknown change, or one that needs a rebuild).
    private func updateInPlace(_ job: Job) -> Bool {
        guard !job.rebuild, let built = builtKey, built.projection == job.key.projection, built.cornersVersion == job.key.cornersVersion,
              let store, let change = changeSinceList, job.key.revision == store.revision else { return false }
        let clock = ContinuousClock()
        let start = clock.now
        guard let delta = list.update(store.document, change: change, objectCorners: job.cornersOf) else { return false }
        lastUpdateDuration = clock.now - start
        updateCount += 1
        builtKey = job.key
        changeSinceList = DocumentChange()
        version += 1
        deltas.append((version, delta))
        if deltas.count > 32 { deltas.removeFirst(deltas.count - 32) }
        if delta.wantsRebuild {
            // Holes have piled up: rebuild in the background (the list stays right meanwhile).
            changeSinceList = nil
            pending = Job(key: job.key, document: store.document, corners: job.corners, cornersOf: job.cornersOf, rebuild: true)
        }
        return true
    }
}
