//
//  PlanSceneModel.swift
//  VisionStage
//
//  Keeps the plan view's display list in step with the document (card D2-01). Lists are built
//  off the main thread, one at a time: while one builds, the view keeps drawing the previous one,
//  and requests that arrive meanwhile collapse into a single rebuild of the latest state. UI-free.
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

    private(set) var list = PlanDisplayList()
    /// Bumped whenever `list` changes.
    private(set) var version = 0
    private(set) var builtKey: Key?
    /// How long the last build took (for the status line and perf notes).
    private(set) var lastBuildDuration: Duration?

    @ObservationIgnored private var isBuilding = false
    @ObservationIgnored private var pending: (key: Key, document: StageDocument, corners: [NodeID: [SIMD3<Double>]])?
    @ObservationIgnored private var requestedKey: Key?
    /// Waiters for `settle()`.
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Asks for a list for `document` at `key`; does nothing if it is already built or building.
    func request(_ document: StageDocument, key: Key, corners: [NodeID: [SIMD3<Double>]]) {
        guard key != requestedKey else { return }
        requestedKey = key
        pending = (key, document, corners)
        startNext()
    }

    /// Returns once no build is running or waiting.
    func settle() async {
        guard isBuilding || pending != nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func startNext() {
        guard !isBuilding, let job = pending else {
            if !isBuilding, pending == nil { waiters.forEach { $0.resume() }; waiters = [] }
            return
        }
        pending = nil
        isBuilding = true
        Task {
            let clock = ContinuousClock()
            let start = clock.now
            let built = await Task.detached(priority: .userInitiated) {
                PlanDisplayList.build(job.document, projection: job.key.projection, objectCorners: job.corners)
            }.value
            lastBuildDuration = clock.now - start
            list = built
            builtKey = job.key
            version += 1
            isBuilding = false
            startNext()
        }
    }
}
