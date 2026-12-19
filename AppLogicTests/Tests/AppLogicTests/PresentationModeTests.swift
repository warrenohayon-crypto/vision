import Foundation
import simd
import Testing
import VisionStageCore
@testable import AppLogic

/// P3-02: the presentation state machine, the editing lock, the editor's view and option edits,
/// and the view interpolation maths.
@Suite("Presentation mode")
@MainActor
struct PresentationModeTests {
    /// An editor without an undo manager: `editor.undo()` goes straight to the store.
    func plainEditor() -> (StageEditor, UndoManager?) {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "Layer 1")]
        return (StageEditor(document: doc), nil)
    }

    /// An editor whose document has three views (table, table, full size) and two alternative options.
    func presentable() throws -> (editor: StageEditor, undo: UndoManager?, led: PresentationOptionID, projection: PresentationOptionID, wall: NodeID) {
        let (editor, undo) = plainEditor()
        let layer = try #require(editor.document.layers.first)
        editor.perform(InsertNodeCommand(StageNode(name: "LED wall", kind: .group, layerID: layer.id)))
        let wall = try #require(editor.document.sceneRootIDs.first)
        let a = PresentationPose.table, b = PresentationPose.side
        editor.addViewpoint(pose: a, scale: .tabletop, name: "Overview")
        editor.addViewpoint(pose: b, scale: .overview, name: "Side")
        editor.addViewpoint(pose: PresentationPose.foh, scale: .fullSize, name: "FOH")
        let led = try #require(editor.addOption(name: "LED", group: "Video"))
        let projection = try #require(editor.addOption(name: "Projection", group: "Video"))
        editor.setOptionNode(projection, wall, false)
        return (editor, undo, led, projection, wall)
    }

    enum PresentationPose {
        static let table = ViewpointPose(eye: [0, -20, 10], target: [0, 0, 0])
        static let side = ViewpointPose(eye: [20, 0, 5], target: [0, 0, 1])
        static let foh = ViewpointPose(eye: [0, -25, 1.7], target: [0, 0, 3])
    }

    // MARK: State machine

    @Test func startMovesToTheFirstViewAndLocksEditing() throws {
        let (editor, _, _, _, wall) = try presentable()
        editor.selectedID = wall
        let session = PresentationSession(editor: editor, platform: .window)
        #expect(session.start())
        #expect(session.isPresenting)
        #expect(editor.isEditingLocked)
        #expect(editor.selectedID == nil)
        #expect(session.index == 0)
        #expect(session.positionText == "1 / 3")
        let t = try #require(session.transition)
        #expect(t.from == nil)
        #expect(t.to.name == "Overview")
        #expect(t.style == .cameraTween)
        #expect(!session.start())    // already presenting
    }

    @Test func nextAndPreviousStopAtTheEnds() throws {
        let (editor, _, _, _, _) = try presentable()
        let session = PresentationSession(editor: editor, platform: .headset)
        session.start()
        #expect(!session.canGoPrevious)
        session.previous()
        #expect(session.index == 0)
        session.next()
        #expect(session.index == 1)
        #expect(session.transition?.style == .modelTween)       // table → table
        session.next()
        #expect(session.index == 2)
        #expect(session.transition?.style == .fadeThrough)      // table → full size
        #expect(!session.canGoNext)
        let serial = session.transition?.serial
        session.next()
        #expect(session.index == 2)
        #expect(session.transition?.serial == serial)          // nothing new
        session.go(to: 0)
        #expect(session.transition?.style == .fadeThrough)      // full size → table
        session.go(to: 0)                                       // already there
        #expect(session.index == 0)
    }

    @Test func aMoveDuringATransitionSupersedesIt() throws {
        let (editor, _, _, _, _) = try presentable()
        let session = PresentationSession(editor: editor, platform: .window)
        session.start()
        let first = try #require(session.transition)
        session.next()
        let second = try #require(session.transition)
        #expect(second.serial > first.serial)
        #expect(second.from?.name == "Overview")
        session.finishTransition(first.serial)                  // late: ignored
        #expect(session.transition == second)
        session.finishTransition(second.serial)
        #expect(session.transition == nil)
    }

    @Test func optionsToggleAsAlternativesAndDriveTheOverrides() throws {
        let (editor, _, led, projection, wall) = try presentable()
        let session = PresentationSession(editor: editor, platform: .window)
        #expect(session.overrides == .none)
        session.toggleOption(led)                               // ignored before start
        #expect(session.activeOptions.isEmpty)
        session.start()
        session.toggleOption(projection)
        #expect(session.isOptionActive(projection))
        #expect(session.overrides.nodes[wall] == false)
        session.toggleOption(led)                               // same group: replaces it
        #expect(session.activeOptions == [led])
        #expect(session.overrides.nodes[wall] == nil)
        // The view's layer visibility is part of the overrides.
        let layer = try #require(editor.document.layers.first)
        #expect(session.overrides.layers[layer.id] == true)
        // The document never changed.
        #expect(!editor.canUndo || editor.document.presentationSetup.options.count == 2)
    }

    @Test func aViewCanSwitchOptionsOn() throws {
        let (editor, _, led, projection, _) = try presentable()
        let side = try #require(editor.presentationSetup.viewpoints.first { $0.name == "Side" })
        editor.setViewpointOptions(side.id, [projection])
        let session = PresentationSession(editor: editor, platform: .window)
        session.start()
        session.toggleOption(led)
        session.next()                                          // Side switches Projection on
        #expect(session.activeOptions == [projection])
        session.next()                                          // FOH keeps it
        #expect(session.activeOptions == [projection])
    }

    @Test func darkVenueAndExitResetEverything() throws {
        let (editor, _, led, _, _) = try presentable()
        let session = PresentationSession(editor: editor, platform: .window)
        session.setDarkVenue(true)
        #expect(!session.isDarkVenue)                           // not presenting
        session.start()
        session.setDarkVenue(true)
        session.toggleOption(led)
        session.next()
        session.exit()
        #expect(!session.isPresenting)
        #expect(!editor.isEditingLocked)
        #expect(!session.isDarkVenue)
        #expect(session.activeOptions.isEmpty)
        #expect(session.index == nil)
        #expect(session.transition == nil)
        #expect(session.overrides == .none)
        session.exit()                                          // twice is fine
        // Starting again begins at the first view.
        session.start()
        #expect(session.index == 0)
    }

    @Test func presentingWithoutViewsIsAFreeView() {
        let (editor, _) = plainEditor()
        let session = PresentationSession(editor: editor, platform: .headset)
        session.start()
        #expect(session.isPresenting)
        #expect(session.index == nil)
        #expect(session.transition == nil)
        #expect(session.positionText == nil)
        #expect(!session.canGoNext && !session.canGoPrevious)
        #expect(!session.perform(.next))
        #expect(!session.perform(.first))
    }

    @Test func startSnapshotsTheSetupAndSurvivesAClosedDocument() throws {
        var session: PresentationSession?
        do {
            let (editor, _, _, _, _) = try presentable()
            let s = PresentationSession(editor: editor, platform: .window)
            s.start(at: 2)
            #expect(s.index == 2)
            #expect(s.currentViewpoint?.name == "FOH")
            #expect(s.requestedScale == .walk)
            session = s
        }
        // The editor (its window) is gone: the session still answers and exits cleanly.
        let s = try #require(session)
        #expect(s.editor == nil)
        s.exit()
        #expect(!s.isPresenting)
        #expect(!s.start())
    }

    @Test func oneSessionPerEditor() {
        let (a, _) = plainEditor(), (b, _) = plainEditor()
        #expect(PresentationSession.for(a) === PresentationSession.for(a))
        #expect(PresentationSession.for(a) !== PresentationSession.for(b))
    }

    // MARK: Keys

    @Test func keysAndClickersMapToCommands() {
        #expect(PresentationSession.command(for: .pageDown) == .next)
        #expect(PresentationSession.command(for: .rightArrow) == .next)
        #expect(PresentationSession.command(for: .space) == .next)
        #expect(PresentationSession.command(for: .pageUp) == .previous)
        #expect(PresentationSession.command(for: .leftArrow) == .previous)
        #expect(PresentationSession.command(for: .home) == .first)
        #expect(PresentationSession.command(for: .end) == .last)
        #expect(PresentationSession.command(for: .escape) == .requestExit)
        #expect(PresentationSession.command(for: .character("D")) == .toggleDarkVenue)
        #expect(PresentationSession.command(for: .character("2")) == .toggleOption(1))
        #expect(PresentationSession.command(for: .character("0")) == nil)
        #expect(PresentationSession.command(for: .character("x")) == nil)
    }

    @Test func keysDriveTheSession() throws {
        let (editor, _, led, _, _) = try presentable()
        let session = PresentationSession(editor: editor, platform: .window)
        #expect(!session.handle(.pageDown))                     // not presenting: the key goes elsewhere
        session.start()
        #expect(session.handle(.pageDown))
        #expect(session.index == 1)
        #expect(session.handle(.end))
        #expect(session.index == 2)
        #expect(!session.handle(.pageDown))                     // at the end
        #expect(session.handle(.home))
        #expect(session.index == 0)
        #expect(session.handle(.character("1")))
        #expect(session.activeOptions == [led])
        #expect(!session.handle(.character("9")))               // no ninth option
        #expect(session.handle(.character("d")))
        #expect(session.isDarkVenue)
        #expect(session.handle(.escape))
        #expect(session.isExitRequested)
        #expect(session.isPresenting)                           // Escape only asks
    }

    // MARK: Editing lock

    @Test func lockRefusesCommandsDragsAndTheUndoButtons() throws {
        let (editor, _, _, _, wall) = try presentable()
        let session = PresentationSession(editor: editor, platform: .window)
        session.start()
        let before = editor.document
        #expect(!editor.perform(RemoveSubtreeCommand(wall)))
        #expect(!editor.update(SetTransformsCommand.setTransform(StageTransform(translation: [1, 0, 0]), of: wall), interaction: "drag"))
        editor.undo()
        #expect(editor.document == before)
        #expect(editor.errorMessage == nil)
        // Presentation edits are refused too.
        editor.addViewpoint(pose: PresentationPose.foh, scale: .fullSize)
        #expect(editor.document == before)
        session.exit()
        #expect(editor.perform(RemoveSubtreeCommand(wall)))
        editor.undo()
        #expect(editor.document == before)
    }

    // MARK: Editing views and options

    @Test func viewAndOptionEditsAreUndoable() throws {
        let (editor, _, led, projection, wall) = try presentable()
        let names = { editor.presentationSetup.viewpoints.map(\.name) }
        #expect(names() == ["Overview", "Side", "FOH"])
        let fohID = try #require(editor.presentationSetup.viewpoints.last?.id)

        editor.renameViewpoint(fohID, to: "  VIP seat ")
        #expect(names() == ["Overview", "Side", "VIP seat"])
        editor.renameViewpoint(fohID, to: "   ")               // blank: ignored
        #expect(names() == ["Overview", "Side", "VIP seat"])

        editor.moveViewpoints(fromOffsets: [2], toOffset: 0)
        #expect(names() == ["VIP seat", "Overview", "Side"])
        editor.undo()
        #expect(names() == ["Overview", "Side", "VIP seat"])

        editor.setViewpointScale(fohID, .overview)
        #expect(editor.presentationSetup.viewpoint(fohID)?.scale == .overview)
        editor.updateViewpoint(fohID, pose: PresentationPose.side, scale: .tabletop)
        #expect(editor.presentationSetup.viewpoint(fohID)?.eye == PresentationPose.side.eye)
        #expect(editor.presentationSetup.viewpoint(fohID)?.name == "VIP seat")

        editor.deleteViewpoint(fohID)
        #expect(names() == ["Overview", "Side"])
        editor.undo()
        #expect(names() == ["Overview", "Side", "VIP seat"])

        // Options.
        editor.renameOption(led, to: "LED wall")
        editor.setOptionGroup(projection, to: "Alt")
        let layer = try #require(editor.document.layers.first)
        editor.setOptionLayer(led, layer.id, false)
        #expect(editor.presentationSetup.option(led)?.overrides.layers[layer.id] == false)
        editor.setOptionLayer(led, layer.id, nil)
        #expect(editor.presentationSetup.option(led)?.overrides.layers.isEmpty == true)
        editor.captureOptionVisibility(led)
        #expect(editor.presentationSetup.option(led)?.overrides.layers[layer.id] == true)
        editor.setOptionNode(projection, wall, nil)
        #expect(editor.presentationSetup.option(projection)?.overrides.nodes.isEmpty == true)
        editor.moveOptions(fromOffsets: [1], toOffset: 0)
        #expect(editor.presentationSetup.options.map(\.id) == [projection, led])
        editor.deleteOption(projection)
        #expect(editor.presentationSetup.options.map(\.id) == [led])
        editor.undo()
        #expect(editor.presentationSetup.options.count == 2)
    }

    @Test func defaultNamesCount() throws {
        let (editor, _) = plainEditor()
        #expect(editor.nextViewpointName() == "View 1")
        editor.addViewpoint(pose: PresentationPose.foh, scale: .fullSize)
        #expect(editor.nextViewpointName() == "View 2")
        #expect(editor.nextOptionName() == "Option A")
        editor.addOption()
        #expect(editor.nextOptionName() == "Option B")
        // A new view records the current layer visibility.
        let layer = try #require(editor.document.layers.first)
        #expect(editor.presentationSetup.viewpoints[0].visibility.layers[layer.id] == true)
    }

    // MARK: View maths

    @Test func cameraRoundTripsThroughAView() {
        for pose in [PresentationPose.table, PresentationPose.side, PresentationPose.foh] {
            let camera = ViewpointMath.camera(for: pose)
            let back = ViewpointMath.pose(of: camera)
            #expect(simd_distance(back.eye, pose.eye) < 1e-4)
            #expect(simd_distance(back.target, pose.target) < 1e-4)
        }
        // The default camera (audience, looking upstage) reads as a view from model −Y.
        let audience = ViewpointMath.pose(of: OrbitCamera(target: .zero, yaw: 0, pitch: 0, distance: 10))
        #expect(simd_distance(audience.eye, [0, -10, 0]) < 1e-5)
    }

    @Test func cameraTweenTakesTheShortWayAndZoomsEvenly() {
        let a = OrbitCamera(target: [0, 0, 0], yaw: 3.0, pitch: 0.2, distance: 10)
        let b = OrbitCamera(target: [4, 0, 2], yaw: -3.0, pitch: 0.6, distance: 40)
        let start = ViewpointMath.interpolate(a, b, t: 0), end = ViewpointMath.interpolate(a, b, t: 1)
        #expect(start == a)
        #expect(simd_distance(end.target, b.target) < 1e-5)
        #expect(abs(ViewpointMath.wrapAngle(end.yaw - b.yaw)) < 1e-5)
        #expect(abs(end.distance - 40) < 1e-3)
        let mid = ViewpointMath.interpolate(a, b, t: 0.5)
        // 3.0 → −3.0 the short way passes through π, not through 0.
        #expect(abs(abs(ViewpointMath.wrapAngle(mid.yaw)) - .pi) < 0.05)
        #expect(abs(mid.distance - 20) < 1e-3)                  // geometric middle of 10 and 40
        #expect(simd_distance(mid.target, [2, 0, 1]) < 1e-5)
        // Clamped outside 0…1.
        #expect(ViewpointMath.interpolate(a, b, t: -1) == a)
    }

    @Test func easingAndAngles() {
        #expect(ViewpointMath.ease(0) == 0)
        #expect(ViewpointMath.ease(1) == 1)
        #expect(ViewpointMath.ease(0.5) == 0.5)
        #expect(ViewpointMath.ease(2) == 1)
        #expect(ViewpointMath.ease(0.25) < 0.25)                // slow start
        #expect(abs(ViewpointMath.shortestTurn(from: 0.1, to: 2 * .pi - 0.1) + 0.2) < 1e-5)
        #expect(abs(ViewpointMath.wrapAngle(3 * .pi) - .pi) < 1e-5 || abs(ViewpointMath.wrapAngle(3 * .pi) + .pi) < 1e-5)
        #expect(abs(ViewpointMath.logLerp(1, 100, 0.5) - 10) < 1e-3)
    }

    @Test func fullSizePlacementPutsTheViewerAtTheEye() {
        let viewer = StagePresentation.Pose(position: [1, 0, 2], yaw: 0.7)
        let placement = ViewpointMath.placement(for: PresentationPose.foh, scale: .walk, viewer: viewer)
        #expect(placement.scale == 1)
        // The eye's floor point lands under the viewer.
        let eyeFloor = ViewpointMath.stagePoint([PresentationPose.foh.eye.x, PresentationPose.foh.eye.y, 0])
        let landed = StagePresentation.spacePoint(eyeFloor, placement: placement)
        #expect(simd_distance(landed, viewer.position) < 1e-4)
        // The target is straight ahead of the viewer.
        let target = StagePresentation.spacePoint(ViewpointMath.stagePoint(PresentationPose.foh.target), placement: placement)
        let ahead = StagePresentation.rotation(yaw: viewer.yaw).act([0, 0, -1])
        let toTarget = simd_normalize(SIMD3(target.x - viewer.position.x, 0, target.z - viewer.position.z))
        #expect(simd_dot(toTarget, ahead) > 0.9999)
    }

    @Test func tablePlacementCentresTheTargetAndTurnsTheEyeToTheViewer() {
        let viewer = StagePresentation.Pose(position: [0, 0, 0], yaw: -0.4)
        let placement = ViewpointMath.placement(for: PresentationPose.side, scale: .tabletop, viewer: viewer)
        #expect(abs(placement.scale - 1.0 / 20) < 1e-6)
        let tableSpot = viewer.position + StagePresentation.rotation(yaw: viewer.yaw).act([0, 0, -StagePresentation.tableDistance])
        let target = StagePresentation.spacePoint(ViewpointMath.stagePoint(PresentationPose.side.target) * SIMD3(1, 0, 1), placement: placement)
        #expect(simd_distance(SIMD2(target.x, target.z), SIMD2(tableSpot.x, tableSpot.z)) < 1e-4)
        #expect(abs(target.y - StagePresentation.tableHeight) < 1e-4)
        // The eye's side of the model points back at the viewer.
        let eye = StagePresentation.spacePoint(ViewpointMath.stagePoint(PresentationPose.side.eye), placement: placement)
        let fromModel = simd_normalize(SIMD2(eye.x - target.x, eye.z - target.z))
        let toViewer = simd_normalize(SIMD2(viewer.position.x - tableSpot.x, viewer.position.z - tableSpot.z))
        #expect(simd_dot(fromModel, toViewer) > 0.9999)
        // A view from the audience keeps the usual table orientation.
        let usual = ViewpointMath.placement(for: ViewpointPose(eye: [0, -10, 5], target: .zero), scale: .tabletop, viewer: viewer)
        #expect(abs(ViewpointMath.wrapAngle(usual.yaw - viewer.yaw)) < 1e-5)
    }

    @Test func headsetCaptureRoundTrips() {
        let viewer = StagePresentation.Pose(position: [0.5, 0, -1], yaw: 1.1)
        // Full size: capture where the viewer stands, place again, and they are back at the same spot.
        let walk = ViewpointMath.placement(for: PresentationPose.foh, scale: .walk, viewer: viewer)
        let head = SIMD3<Float>(viewer.position.x, 1.65, viewer.position.z)
        let forward = StagePresentation.rotation(yaw: viewer.yaw).act([0, 0, -1])
        let captured = ViewpointMath.capture(head: head, forward: forward, placement: walk, scale: .walk)
        #expect(abs(captured.eye.x - PresentationPose.foh.eye.x) < 1e-3)
        #expect(abs(captured.eye.y - PresentationPose.foh.eye.y) < 1e-3)
        #expect(abs(captured.eye.z - 1.65) < 1e-3)
        let again = ViewpointMath.placement(for: captured, scale: .walk, viewer: viewer)
        #expect(simd_distance(again.rootOffset, walk.rootOffset) < 1e-3)
        #expect(abs(ViewpointMath.wrapAngle(again.yaw - walk.yaw)) < 1e-4)

        // Table: the target is the model point at the table's centre.
        let table = ViewpointMath.placement(for: PresentationPose.table, scale: .tabletop, viewer: viewer)
        let onTable = ViewpointMath.capture(head: [viewer.position.x, 1.6, viewer.position.z], forward: forward,
                                            placement: table, scale: .tabletop)
        #expect(simd_distance(SIMD2(onTable.target.x, onTable.target.y), SIMD2(PresentationPose.table.target.x, PresentationPose.table.target.y)) < 1e-3)
        let replaced = ViewpointMath.placement(for: onTable, scale: .tabletop, viewer: viewer)
        #expect(abs(ViewpointMath.wrapAngle(replaced.yaw - table.yaw)) < 1e-3)
    }

    @Test func placementTweenTurnsTheShortWay() {
        let viewer = StagePresentation.Pose.origin
        var a = ViewpointMath.placement(for: PresentationPose.table, scale: .tabletop, viewer: viewer)
        var b = ViewpointMath.placement(for: PresentationPose.side, scale: .overview, viewer: viewer)
        a.yaw = 3.0; b.yaw = -3.0
        let mid = ViewpointMath.interpolate(a, b, t: 0.5)
        #expect(abs(abs(ViewpointMath.wrapAngle(mid.yaw)) - .pi) < 0.05)
        #expect(abs(mid.scale - sqrt(a.scale * b.scale)) < 1e-5)
        #expect(ViewpointMath.interpolate(a, b, t: 1).rootOffset == b.rootOffset)
    }

    @Test func transitionStyles() {
        #expect(ViewpointMath.transitionStyle(from: .fullSize, to: .fullSize, on: .window) == .cameraTween)
        #expect(ViewpointMath.transitionStyle(from: .tabletop, to: .overview, on: .headset) == .modelTween)
        #expect(ViewpointMath.transitionStyle(from: .tabletop, to: .fullSize, on: .headset) == .fadeThrough)
        #expect(ViewpointMath.transitionStyle(from: .fullSize, to: .fullSize, on: .headset) == .fadeThrough)
        #expect(ViewpointMath.transitionStyle(from: nil, to: .tabletop, on: .headset) == .modelTween)
        #expect(ViewpointMath.transitionStyle(from: nil, to: .fullSize, on: .headset) == .fadeThrough)
        let near = OrbitCamera(distance: 10), far = OrbitCamera(target: [100, 0, 0], distance: 10)
        #expect(ViewpointMath.duration(for: .cameraTween, from: near, to: far) > ViewpointMath.duration(for: .cameraTween, from: near, to: near))
        #expect(ViewpointMath.duration(for: .cameraTween, from: near, to: far) <= 2.2)
    }

    @Test func audienceViewSeesEverything() {
        let pose = ViewpointMath.audienceView(of: [[-6, 0, 0], [6, 10, 8]])
        #expect(pose.eye.y < 0)
        #expect(abs(pose.eye.z - 1.7) < 1e-9)
        #expect(abs(pose.target.x) < 1e-9)
        let empty = ViewpointMath.audienceView(of: [])
        #expect(empty.eye.y < empty.target.y)
    }
}

extension PresentationModeTests {
    @Test func windowCapturesSuggestAScale() {
        #expect(ViewpointMath.suggestedScale(for: PresentationPose.foh) == .fullSize)
        #expect(ViewpointMath.suggestedScale(for: PresentationPose.table) == .tabletop)
    }
}

extension PresentationModeTests {
    @Test func headsetTweensOnlyAVisibleTableModel() {
        // Table to table, model fully shown: tween.
        #expect(ViewpointMath.headsetStyle(requested: .modelTween, shownScale: 1.0 / 20, opacity: 1) == .modelTween)
        // Presenting from a full-size space (first view on the table): fade, never shrink the world.
        #expect(ViewpointMath.headsetStyle(requested: .modelTween, shownScale: 1, opacity: 1) == .fadeThrough)
        // A move that interrupted a fade (model half visible, maybe still life size): fade.
        #expect(ViewpointMath.headsetStyle(requested: .modelTween, shownScale: 1.0 / 20, opacity: 0.4) == .fadeThrough)
        #expect(ViewpointMath.headsetStyle(requested: .modelTween, shownScale: nil, opacity: 1) == .fadeThrough)
        #expect(ViewpointMath.headsetStyle(requested: .fadeThrough, shownScale: 1.0 / 20, opacity: 1) == .fadeThrough)
        #expect(ViewpointMath.headsetStyle(requested: .cameraTween, shownScale: 1.0 / 20, opacity: 1) == .fadeThrough)
    }

    @Test func aRaisedSeatLowersTheModel() {
        let viewer = StagePresentation.Pose.origin
        // Standing and seated eyes keep the model on the floor.
        #expect(ViewpointMath.placement(for: PresentationPose.foh, scale: .walk, viewer: viewer).rootOffset.y == 0)
        // A balcony at 6 m: the view's eye lands at the viewer's real eye height.
        let balcony = ViewpointPose(eye: [0, -30, 6], target: [0, 0, 2])
        let placement = ViewpointMath.placement(for: balcony, scale: .walk, viewer: viewer)
        let eye = StagePresentation.spacePoint(ViewpointMath.stagePoint(balcony.eye), placement: placement)
        #expect(abs(Double(eye.y) - ViewpointMath.standingEyeHeight) < 1e-4)
        // Capturing there gives the balcony eye back.
        let captured = ViewpointMath.capture(head: eye, forward: [0, 0, -1], placement: placement, scale: .walk)
        #expect(abs(captured.eye.z - 6) < 1e-3)
    }

    /// The window's undo manager (Edit menu, ⌘Z, iPad gestures) can't change the design while
    /// presenting, and its history matches the store's again afterwards.
    @Test func undoManagerIsLockedWhilePresentingAndStaysInStep() throws {
        let (editor, undo) = makeEditor()
        let layer = try #require(editor.document.layers.first)
        grouped(undo) { _ = editor.perform(InsertNodeCommand(StageNode(name: "A", kind: .group, layerID: layer.id))) }
        grouped(undo) { _ = editor.perform(InsertNodeCommand(StageNode(name: "B", kind: .group, layerID: layer.id))) }
        grouped(undo) { _ = editor.perform(InsertNodeCommand(StageNode(name: "C", kind: .group, layerID: layer.id))) }
        undo.undo()                                             // C undone before presenting: redo has C
        let names = { editor.document.sceneRootIDs.compactMap { editor.document.node($0)?.name } }
        #expect(names() == ["A", "B"])

        let session = PresentationSession(editor: editor, platform: .window)
        session.start()
        let before = editor.document
        undo.undo()                                             // skipped
        undo.undo()                                             // skipped
        #expect(editor.document == before)
        undo.redo()                                             // puts back the second skipped undo
        #expect(editor.document == before)
        undo.redo()                                             // puts back the first
        undo.redo()                                             // a real redo of C, skipped
        #expect(editor.document == before)
        undo.undo()                                             // the skipped redo's twin
        undo.undo()                                             // skipped again (B), left for the unlock
        #expect(editor.document == before)
        session.exit()
        #expect(names() == ["A", "B"])                          // unlocking changes nothing...

        // ...and the history walks the store in order again.
        undo.undo()
        #expect(names() == ["A"])
        undo.redo()
        #expect(names() == ["A", "B"])
        undo.redo()
        #expect(names() == ["A", "B", "C"])
        undo.undo(); undo.undo(); undo.undo()
        #expect(names().isEmpty)
        #expect(!undo.canUndo)
    }
}
