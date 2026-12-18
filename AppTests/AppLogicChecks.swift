//
//  AppLogicChecks.swift
//  VisionStage app-logic checks (card F-09). Built and run on the Mac by
//  `scripts/test-app-logic.sh`, together with the app's UI-free files and VisionStageCore.
//  Not part of the app target (it lives outside the synchronized `VisionStage/` folder).
//

import Foundation
import simd
import UniformTypeIdentifiers
import VisionStageCore

@main
struct AppLogicChecks {
    static var failures = 0

    static func check(_ condition: @autoclosure () -> Bool, _ name: String) {
        if condition() {
            print("ok    \(name)")
        } else {
            failures += 1
            print("FAIL  \(name)")
        }
    }

    static func main() throws {
        let args = CommandLine.arguments
        func value(after flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.index(after: $0) < args.endIndex ? args[args.index(after: $0)] : nil }
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "visionstage-applogic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try documentRoundTrip(in: work, keep: value(after: "--keep").map { URL(filePath: $0) })
        if let fixture = value(after: "--fixture") { try fixtureRoundTrip(URL(filePath: fixture), in: work) }
        orbitCamera()
        planGeometry()
        gestures()

        print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: .vstage through StageFileDocument

    /// The demo document, saved the way `DocumentGroup` saves it (snapshot, then the folder
    /// wrapper, written to disk), then opened the way `DocumentGroup` opens it (a wrapper read from
    /// the URL). This is the code path of every platform: only SwiftUI's file plumbing differs.
    static func documentRoundTrip(in work: URL, keep: URL?) throws {
        let original = try StageFileDocument.demo()
        let snapshot = try original.snapshot(contentType: .visionStageDocument)
        check(snapshot.package.document.info.modifiedAt != nil, "snapshot stamps the save time")
        let url = work.appending(path: "Demo.vstage")
        try StageFileDocument.wrapper(for: snapshot.package).write(to: url, options: .atomic, originalContentsURL: nil)

        let manifest = url.appending(path: "manifest.json")
        check(FileManager.default.fileExists(atPath: manifest.path()), "saved .vstage is a folder with manifest.json")

        let reopened = try StageFileDocument.read(FileWrapper(url: url))
        check(reopened.problems.isEmpty, "reopened demo has no read problems")
        check(reopened.package.document == snapshot.package.document, "reopened demo document equals the saved one")
        let nodes = reopened.package.document.sceneNodeIDs().count
        check(nodes > 10, "reopened demo has its scene nodes (\(nodes))")

        // A second save of the reopened document gives the same bytes (stable format).
        let again = work.appending(path: "Again.vstage")
        try StageFileDocument.wrapper(for: reopened.package).write(to: again, options: .atomic, originalContentsURL: nil)
        let first = try VStageFileWrapper.contents(of: FileWrapper(url: url))
        let second = try VStageFileWrapper.contents(of: FileWrapper(url: again))
        check(first == second, "re-saving the reopened demo gives identical files")

        // The editor sees what was opened.
        let document = StageFileDocument(package: reopened.package, readProblems: reopened.problems)
        check(document.editor.document == reopened.package.document, "editor of the reopened document shows it")

        if let keep {
            try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            let target = keep.appending(path: "Demo.vstage")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
            print("kept  \(target.path())")
        }
    }

    /// The core's committed v1 fixture opens through the app's path and survives a save.
    static func fixtureRoundTrip(_ fixture: URL, in work: URL) throws {
        let opened = try StageFileDocument.read(FileWrapper(url: fixture))
        check(opened.problems.isEmpty, "core fixture v1/demo-rig.vstage opens without problems")
        let copy = work.appending(path: "Fixture.vstage")
        try StageFileDocument.wrapper(for: opened.package).write(to: copy, options: .atomic, originalContentsURL: nil)
        let reopened = try StageFileDocument.read(FileWrapper(url: copy))
        check(reopened.package == opened.package, "core fixture survives a save and reopen")
    }

    // MARK: Orbit camera

    static func orbitCamera() {
        let target = SIMD3<Float>(1, 2, -6)
        var camera = OrbitCamera(target: target, yaw: 0.3, pitch: 0.5, distance: 12)
        check(abs(simd_distance(camera.position, target) - 12) < 1e-4, "camera sits at its distance")
        check(simd_distance(camera.forward, simd_normalize(target - camera.position)) < 1e-4, "camera looks at its target")
        check(abs(camera.right.y) < 1e-5, "camera stays level (no roll)")

        let size = CGSize(width: 800, height: 600)
        if let ray = camera.ray(through: CGPoint(x: 400, y: 300), viewSize: size) {
            check(simd_distance(ray.direction, camera.forward) < 1e-4, "ray through the view centre is the view direction")
        } else {
            check(false, "ray through the view centre")
        }
        if let top = camera.ray(through: CGPoint(x: 400, y: 0), viewSize: size) {
            let angle = acos(simd_dot(top.direction, camera.forward)) * 180 / .pi
            check(abs(angle - OrbitCamera.fieldOfView / 2) < 0.01, "ray through the top edge is half the field of view up")
            check(simd_dot(top.direction, camera.up) > 0, "the top of the view is up")
        }

        let before = camera
        camera.orbit(by: [0, 10_000])
        check(camera.pitch == OrbitCamera.pitchRange.upperBound, "orbit clamps the pitch")
        camera = before
        camera.zoom(by: 2)
        check(abs(camera.distance - 6) < 1e-4, "zoom by 2 halves the distance")
        camera = before
        camera.pan(by: [100, 0], viewHeight: 600)
        let moved = camera.target - before.target
        check(simd_dot(moved, before.right) < 0 && abs(simd_dot(moved, before.forward)) < 1e-4,
              "dragging right pans the target left, in the view plane")
        let expected = 100 * before.metresPerPoint(viewHeight: 600)
        check(abs(simd_length(moved) - expected) < 1e-3, "a pan keeps the target plane under the pointer")

        // Framing: every corner of the box projects inside the view.
        let lo = SIMD3<Float>(-8, 0, -14), hi = SIMD3<Float>(8, 9, -2)
        let framed = OrbitCamera.framing(min: lo, max: hi, aspect: 4 / 3)
        var inside = true
        let tanHalf = tan(OrbitCamera.fieldOfView * .pi / 360)
        for x in [lo.x, hi.x] { for y in [lo.y, hi.y] { for z in [lo.z, hi.z] {
            let local = framed.orientation.inverse.act(SIMD3(x, y, z) - framed.position)
            guard local.z < 0 else { inside = false; continue }
            let ndc = SIMD2(local.x / (-local.z * tanHalf * 4 / 3), local.y / (-local.z * tanHalf))
            if abs(ndc.x) > 1 || abs(ndc.y) > 1 { inside = false }
        } } }
        check(inside, "framing shows the whole box")
    }

    // MARK: Plan geometry

    static func planGeometry() {
        // A 2 × 1 box turned 90° about Z, centred at (3, 4): its outline is 1 wide, 2 deep.
        var corners: [SIMD3<Double>] = []
        for x in [-1.0, 1] { for y in [-0.5, 0.5] { for z in [0.0, 2] { corners.append([3 - y, 4 + x, z]) } } }
        let deck = NodeID()
        guard let f = PlanGeometry.footprint(id: deck, corners: corners) else { return check(false, "footprint") }
        check(f.outline.count == 4, "a box's outline has four corners")
        check(abs(f.area - 2) < 1e-9, "outline area is the box's plan area")
        check(f.bottom == 0 && f.top == 2, "footprint keeps the height range")
        check(PlanGeometry.contains(f.outline, [3.4, 4.9]) && !PlanGeometry.contains(f.outline, [3.6, 4]),
              "outline follows the rotation")

        // A small fixture on the deck wins the pick; a lone point is picked within the tolerance.
        let fixture = NodeID()
        let small = PlanFootprint(id: fixture, outline: [[2.9, 3.9], [3.1, 3.9], [3.1, 4.1], [2.9, 4.1]], bottom: 6, top: 6.5)
        let focus = NodeID()
        let point = PlanFootprint(id: focus, outline: [[10, 10]], bottom: 0, top: 0)
        let all = [f, small, point]
        check(PlanGeometry.pick(all, at: [3, 4], tolerance: 0.2) == fixture, "pick prefers the smaller object")
        check(PlanGeometry.pick(all, at: [3.3, 4.8], tolerance: 0.2) == deck, "pick finds the deck around it")
        check(PlanGeometry.pick(all, at: [10.1, 10], tolerance: 0.2) == focus, "pick finds a point within the tolerance")
        check(PlanGeometry.pick(all, at: [20, 20], tolerance: 0.2) == nil, "pick in empty space selects nothing")

        let hull = PlanGeometry.convexHull([[0, 0], [1, 0], [2, 0], [2, 2], [0, 2], [1, 1]])
        check(hull.count == 4, "convex hull drops inner and collinear points")

        let size = CGSize(width: 1000, height: 600)
        var view = PlanViewTransform(center: [2, 3], scale: 50)
        let p = SIMD2<Double>(5, -1)
        check(simd_distance(view.modelPoint(view.viewPoint(p, in: size), in: size), p) < 1e-9, "plan view maps back and forth")
        check(view.viewPoint([2, 4], in: size).y < 300, "model +Y is up on the plan")
        let anchor = CGPoint(x: 700, y: 120)
        let under = view.modelPoint(anchor, in: size)
        view.zoom(by: 3, around: anchor, in: size)
        check(simd_distance(view.modelPoint(anchor, in: size), under) < 1e-9, "plan zoom keeps the point under the pointer")
        let fit = PlanViewTransform.fitting(min: [-10, -5], max: [10, 5], in: size, margin: 40)
        let a = fit.viewPoint([-10, -5], in: size), b = fit.viewPoint([10, 5], in: size)
        check(a.x >= 39.9 && b.x <= 960.1 && b.y >= 39.9 && a.y <= 560.1, "plan fit shows the whole box")
    }

    // MARK: Simultaneous gestures

    static func gestures() {
        let size = CGSize(width: 1000, height: 600)
        let start = OrbitCamera(target: [0, 1, -6], yaw: 0.2, pitch: 0.4, distance: 20)

        // iPad: one finger starts an orbit, a second finger lands and pinches. The orbit is
        // dropped (not mixed into the pinch) and ignored until that finger lifts.
        var g = GestureComposer<OrbitCamera>.camera
        g.viewSize = size
        var shown = g.update(.orbit, total: [80, 0], now: start)
        check(shown.map { abs($0.yaw - start.yaw) > 0.1 } == true, "a one-finger drag orbits")
        shown = g.update(.zoom, total: [log(2), 0], now: shown ?? start)
        check(shown.map { abs($0.yaw - start.yaw) < 1e-6 && abs($0.distance - 10) < 1e-4 } == true,
              "a pinch after a one-finger drag zooms from where the drag began, without its orbit")
        check(g.update(.orbit, total: [200, 0], now: shown ?? start) == nil, "the first finger no longer orbits during the pinch")
        let afterPinch = g.end(.zoom)
        check(g.update(.orbit, total: [300, 0], now: afterPinch ?? start) == nil, "nor after the pinch, until it lifts")
        g.end(.orbit)
        check(!g.isActive, "all gestures ended")
        let next = g.update(.orbit, total: [10, 0], now: afterPinch ?? start)
        check(next.map { abs($0.distance - 10) < 1e-4 } == true, "the next drag starts from the zoomed camera")
        g.end(.orbit)

        // Mac: a trackpad pinch on its own doesn't stop the next mouse drag from orbiting.
        var m = GestureComposer<OrbitCamera>.camera
        m.viewSize = size
        _ = m.update(.zoom, total: [log(1.5), 0], now: start)
        let zoomed = m.end(.zoom) ?? start
        check(m.update(.orbit, total: [50, 0], now: zoomed).map { abs($0.yaw - zoomed.yaw) > 0.1 } == true,
              "a drag after a lone pinch orbits")
        m.end(.orbit)

        // iPad: a pinch whose first finger hadn't moved far enough to start the orbit: its late
        // drag samples are ignored.
        var late = GestureComposer<OrbitCamera>.camera
        late.viewSize = size
        let pinched = late.update(.zoom, total: [log(2), 0], now: start)
        check(late.update(.orbit, total: [40, 0], now: pinched ?? start) == nil, "a drag that starts during a pinch doesn't orbit")
        late.end(.zoom)
        late.end(.orbit)
        check(!late.isActive, "late gestures ended")

        // iPad: a two-finger pan ends while one finger stays down: the pan is kept and the
        // remaining finger doesn't turn the whole gesture into an orbit.
        var h = GestureComposer<OrbitCamera>.camera
        h.viewSize = size
        _ = h.update(.orbit, total: [5, 0], now: start)
        _ = h.update(.pan, total: [120, 0], now: start)
        let panned = h.end(.pan)
        var expected = start
        expected.pan(by: [120, 0], viewHeight: 600)
        check(panned.map { simd_distance($0.target, expected.target) < 1e-4 && abs($0.yaw - start.yaw) < 1e-6 } == true,
              "a two-finger pan keeps its result when the fingers lift")
        check(h.update(.orbit, total: [125, 0], now: panned ?? start) == nil, "the remaining finger doesn't orbit")
        h.end(.orbit)

        // Plan: pan and pinch at once compose instead of overwriting each other; when the pan
        // ends, the pinch carries on from there.
        var plan = GestureComposer<PlanViewTransform>.plan
        plan.viewSize = size
        let t0 = PlanViewTransform(center: [0, 0], scale: 20)
        let anchor = CGPoint(x: 600, y: 200)
        _ = plan.update(.dragPan, total: [100, 0], now: t0)
        let both = plan.update(.zoom, total: [log(2), 0], anchor: anchor, now: t0)
        var want = t0
        want.pan(by: CGSize(width: 100, height: 0))
        want.zoom(by: 2, around: anchor, in: size)
        check(both == want, "plan pan and pinch at once both apply")
        let afterPan = plan.end(.dragPan)
        check(afterPan == want, "ending the pan keeps both")
        let more = plan.update(.zoom, total: [log(3), 0], anchor: anchor, now: afterPan ?? t0)
        want.zoom(by: 1.5, around: anchor, in: size)
        check(more.map { abs($0.scale - want.scale) < 1e-9 && simd_distance($0.center, want.center) < 1e-9 } == true,
              "the pinch carries on after the pan ends")
        plan.end(.zoom)
        check(!plan.isActive, "plan gestures ended")
    }
}
