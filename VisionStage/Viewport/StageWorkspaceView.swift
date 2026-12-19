//
//  StageWorkspaceView.swift
//  VisionStage
//
//  The document window's main area on Mac and iPad (card F-09): a 3D view or a top-down plan of
//  the stage, with the inspector beside it. visionOS keeps its control panel and immersive space.
//
//  Controls
//  - 3D, Mac: drag to orbit; Shift- or Option-drag, or scroll on a trackpad, to pan; mouse wheel
//    or pinch to zoom. iPad: one finger orbits, two fingers pan, pinch zooms.
//  - Plan: drag (or scroll on a trackpad, or two fingers) to pan; mouse wheel or pinch to zoom.
//  - Both: click or tap an object to select it (as in the scene list); tap empty space to clear.
//  - 3D: drag the selected object to move it across the floor; a fixture pointed at a truss
//    snaps onto it and is attached to it when released (D5-01).
//

#if !os(visionOS)
import SwiftUI
import RealityKit
import VisionStageCore
import VisionStageRender
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct StageWorkspaceView: View {
    let editor: StageEditor

    enum Mode: String, CaseIterable, Identifiable {
        case model3D, plan
        var id: String { rawValue }
        var title: String { self == .model3D ? String(localized: "3D") : String(localized: "Plan") }
        var icon: String { self == .model3D ? "cube" : "square.grid.3x3" }
    }

    @State private var mode: Mode = .model3D
    @State private var showInspector = true
    /// Asks the visible view to frame the whole document.
    @State private var frameRequest = 0
    @StateObject private var objects = ViewportObjects()

    var body: some View {
        Group {
            switch mode {
            case .model3D: Stage3DView(editor: editor, objects: objects, frameRequest: frameRequest)
            case .plan: StagePlanView(editor: editor, objects: objects, frameRequest: frameRequest)
            }
        }
        .onAppear { objects.attach(editor) }
        .onDisappear { objects.detach() }
        .photorealRender(editor: editor, objects: objects)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases) { m in
                        Label(m.title, systemImage: m.icon).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("3D view or plan")
            }
            ToolbarItem(placement: .stageTrailing) {
                Button {
                    frameRequest += 1
                } label: {
                    Label("Show All", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                }
                .help("Frame the whole scene")
            }
            ToolbarItem(placement: .stageTrailing) {
                Button {
                    showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Show or hide the inspector")
            }
        }
        .inspector(isPresented: $showInspector) {
            DetailView(editor: editor)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
    }
}

// MARK: - 3D view

struct Stage3DView: View {
    let editor: StageEditor
    let objects: ViewportObjects
    let frameRequest: Int

    /// Orbit, pan and pinch, combined (they can run at once on an iPad or a trackpad).
    @State private var gestures = GestureComposer<OrbitCamera>.camera
    @State private var size = CGSize(width: 1, height: 1)
    /// What the current one-finger or mouse drag does, decided when it starts (D5-01).
    @State private var dragRole: DragRole?
    /// True while a drag gesture is in progress; SwiftUI resets it when the gesture ends or is
    /// cancelled, so a cancelled object drag can be reverted.
    @GestureState private var isDragGestureActive = false

    private enum DragRole { case camera, object }

    private var aspect: Float { Float(size.width / max(size.height, 1)) }

    var body: some View {
        RealityView { content in
            content.camera = .virtual
            content.add(objects.scene)
        }
        .background(Color(white: 0.09))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .gesture(SpatialTapGesture().onEnded { value in
            editor.selectedID = objects.nodeID(at: value.location, viewSize: size)
        })
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .updating($isDragGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                if dragRole == nil {
                    // A drag that starts on the selected object moves it; any other drag moves the camera.
                    dragRole = !Self.panModifierHeld && !gestures.isActive
                        && objects.beginObjectDrag(at: value.startLocation, viewSize: size, selected: editor.selectedID)
                        ? .object : .camera
                }
                if dragRole == .object {
                    objects.updateObjectDrag(at: value.location, viewSize: size)
                } else {
                    // Shift or Option turns a mouse drag into a pan (Mac).
                    update(Self.panModifierHeld ? .dragPan : .orbit, total: value.translation)
                }
            }
            .onEnded { _ in
                if dragRole == .object {
                    objects.rig.endDrag()
                } else {
                    end(.orbit)
                    end(.dragPan)
                }
                dragRole = nil
            })
        .onChange(of: isDragGestureActive) { _, active in
            // A cancelled gesture never reaches onEnded: revert an object drag still in progress.
            guard !active, dragRole != nil else { return }
            Task { @MainActor in
                guard dragRole != nil else { return }
                if dragRole == .object { objects.rig.cancelDrag() } else { end(.orbit); end(.dragPan) }
                dragRole = nil
            }
        }
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                // A pinch cancels a one-finger orbit begun by its first finger (see GestureComposer),
                // and an object drag begun by it.
                dropObjectDrag()
                update(.zoom, total: CGSize(width: log(max(value.magnification, 0.001)), height: 0))
            }
            .onEnded { _ in end(.zoom) })
        #if os(iOS)
        .gesture(TwoFingerPanGesture { translation in
            // The first finger may have started an orbit (the composer drops it) or an object drag.
            dropObjectDrag()
            update(.pan, total: translation)
        } onEnded: {
            end(.pan)
        })
        #endif
        #if os(macOS)
        .onScrollWheel { delta, isTrackpad in
            guard !gestures.isActive else { return }
            var camera = objects.camera
            if isTrackpad {
                // Two fingers on a trackpad: the stage follows the fingers, like the plan.
                camera.pan(by: SIMD2(Float(delta.width), Float(delta.height)), viewHeight: Float(size.height))
            } else {
                camera.zoom(by: exp(Float(delta.height) * 0.08))
            }
            objects.camera = camera
        }
        #endif
        .task {
            await objects.rig.renderer.waitForPendingWork()
            objects.invalidateFootprints()
            if !objects.hasFramedCamera { objects.frameAll(aspect: aspect) }
        }
        .onChange(of: frameRequest) { objects.frameAll(aspect: aspect) }
        .accessibilityLabel("3D view of the scene")
    }

    /// A second finger turns an object drag into a camera gesture: the object goes back.
    private func dropObjectDrag() {
        guard dragRole == .object else { return }
        objects.rig.cancelDrag()
        dragRole = .camera
    }

    private func update(_ slot: GestureComposer<OrbitCamera>.Slot, total: CGSize) {
        gestures.viewSize = size
        if let camera = gestures.update(slot, total: SIMD2(total.width, total.height), now: objects.camera) {
            objects.camera = camera
        }
    }

    private func end(_ slot: GestureComposer<OrbitCamera>.Slot) {
        if let camera = gestures.end(slot) { objects.camera = camera }
    }

    private static var panModifierHeld: Bool {
        #if os(macOS)
        !NSEvent.modifierFlags.intersection([.shift, .option]).isEmpty
        #else
        false
        #endif
    }
}

// MARK: - Plan view

/// The stage from above: each visible object's outline, coloured by class, on a 1 m grid.
struct StagePlanView: View {
    let editor: StageEditor
    let objects: ViewportObjects
    let frameRequest: Int

    @State private var transform = PlanViewTransform()
    /// Pan and pinch, combined (they can run at once on an iPad or a trackpad).
    @State private var gestures = GestureComposer<PlanViewTransform>.plan
    @State private var size = CGSize(width: 1, height: 1)
    /// Bumped when the renderer finished pending work, so the outlines are redrawn.
    @State private var geometryVersion = 0

    var body: some View {
        // Reading the panel's document and selection redraws the plan when they change.
        let doc = editor.document
        let selected = editor.selectedID
        let _ = geometryVersion
        let footprints = objects.planFootprints()
        Canvas { context, size in
            PlanDrawing(transform: transform, size: size, document: doc, footprints: footprints, selected: selected)
                .draw(in: &context)
        }
        .background(Color(white: 0.09))
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .gesture(SpatialTapGesture().onEnded { value in
            let p = transform.modelPoint(value.location, in: size)
            editor.selectedID = PlanGeometry.pick(footprints, at: p, tolerance: 12 / transform.scale)
        })
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .onChanged { value in update(.dragPan, total: SIMD2(value.translation.width, value.translation.height)) }
            .onEnded { _ in end(.dragPan) })
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                update(.zoom, total: SIMD2(log(max(value.magnification, 0.001)), 0), anchor: value.startLocation)
            }
            .onEnded { _ in end(.zoom) })
        #if os(macOS)
        .onScrollWheel { delta, isTrackpad in
            guard !gestures.isActive else { return }
            var t = transform
            if isTrackpad {
                t.pan(by: delta)
            } else {
                t.zoom(by: exp(delta.height * 0.08), around: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
            }
            transform = t
            objects.plan = t
        }
        #endif
        .task {
            await objects.rig.renderer.waitForPendingWork()
            objects.invalidateFootprints()
            geometryVersion += 1
            if let saved = objects.plan { transform = saved } else { fit() }
        }
        .onChange(of: frameRequest) { fit() }
        .accessibilityLabel("Plan of the scene")
    }

    private func update(_ slot: GestureComposer<PlanViewTransform>.Slot, total: SIMD2<Double>, anchor: CGPoint = .zero) {
        gestures.viewSize = size
        if let t = gestures.update(slot, total: total, anchor: anchor, now: transform) { transform = t }
    }

    private func end(_ slot: GestureComposer<PlanViewTransform>.Slot) {
        if let t = gestures.end(slot) { transform = t }
        objects.plan = transform
    }

    private func fit() {
        guard size.width > 1, let b = PlanGeometry.bounds(of: objects.planFootprints()) else { return }
        transform = PlanViewTransform.fitting(min: b.min, max: b.max, in: size)
        objects.plan = transform
    }
}

/// Draws the plan into a Canvas context.
struct PlanDrawing {
    let transform: PlanViewTransform
    let size: CGSize
    let document: StageDocument
    let footprints: [PlanFootprint]
    let selected: NodeID?

    func draw(in context: inout GraphicsContext) {
        drawGrid(in: &context)
        // Low objects first, so flown truss and fixtures are drawn over the deck.
        for f in footprints.sorted(by: { ($0.top, -$0.area) < ($1.top, -$1.area) }) where f.id != selected {
            drawFootprint(f, selected: false, in: &context)
        }
        if let selected, let f = footprints.first(where: { $0.id == selected }) {
            drawFootprint(f, selected: true, in: &context)
            if let node = document.node(selected) {
                let name = node.name.isEmpty ? node.kind.tag.displayName : node.name
                let top = f.outline.map { transform.viewPoint($0, in: size) }.min { $0.y < $1.y } ?? .zero
                context.draw(Text(name).font(.caption.bold()).foregroundStyle(.white),
                             at: CGPoint(x: transform.viewPoint(f.center, in: size).x, y: top.y - 10))
            }
        }
    }

    private func drawGrid(in context: inout GraphicsContext) {
        let lo = transform.modelPoint(CGPoint(x: 0, y: size.height), in: size)
        let hi = transform.modelPoint(CGPoint(x: size.width, y: 0), in: size)
        // 1 m lines, or 5 m / 10 m when zoomed out far.
        let step: Double = transform.scale >= 8 ? 1 : (transform.scale >= 2.5 ? 5 : 10)
        var minor = Path()
        var x = (lo.x / step).rounded(.down) * step
        while x <= hi.x {
            minor.move(to: transform.viewPoint([x, lo.y], in: size))
            minor.addLine(to: transform.viewPoint([x, hi.y], in: size))
            x += step
        }
        var y = (lo.y / step).rounded(.down) * step
        while y <= hi.y {
            minor.move(to: transform.viewPoint([lo.x, y], in: size))
            minor.addLine(to: transform.viewPoint([hi.x, y], in: size))
            y += step
        }
        context.stroke(minor, with: .color(.white.opacity(0.08)), lineWidth: 1)
        var axes = Path()
        axes.move(to: transform.viewPoint([lo.x, 0], in: size))
        axes.addLine(to: transform.viewPoint([hi.x, 0], in: size))
        axes.move(to: transform.viewPoint([0, lo.y], in: size))
        axes.addLine(to: transform.viewPoint([0, hi.y], in: size))
        context.stroke(axes, with: .color(.white.opacity(0.25)), lineWidth: 1)
    }

    private func drawFootprint(_ f: PlanFootprint, selected: Bool, in context: inout GraphicsContext) {
        let color = document.node(f.id)
            .flatMap { document.classes[$0.classID]?.color }
            .map(Color.init(linear:)) ?? Color(red: 0.55, green: 0.65, blue: 0.8)
        if f.isPoint {
            let c = transform.viewPoint(f.outline.first ?? .zero, in: size)
            let r: CGFloat = selected ? 6 : 4
            let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            context.fill(dot, with: .color(selected ? .accentColor : color))
            return
        }
        var path = Path()
        path.addLines(f.outline.map { transform.viewPoint($0, in: size) })
        path.closeSubpath()
        context.fill(path, with: .color(color.opacity(selected ? 0.45 : 0.22)))
        context.stroke(path, with: .color(selected ? .accentColor : color.opacity(0.9)), lineWidth: selected ? 2.5 : 1)
    }
}

// MARK: - Platform input

#if os(macOS)
extension View {
    /// Calls `action` for scroll-wheel and trackpad scroll events over this view, with the
    /// scrolling delta in points and whether it came from a trackpad (precise deltas). The
    /// events are consumed.
    func onScrollWheel(_ action: @escaping (CGSize, Bool) -> Void) -> some View {
        modifier(ScrollWheelModifier(action: action))
    }
}

private struct ScrollWheelModifier: ViewModifier {
    let action: (CGSize, Bool) -> Void

    /// The event monitor and whether the pointer is over the view (a reference, so the monitor's
    /// closure sees the current value).
    @MainActor private final class Monitor {
        var token: Any?
        var isHovering = false
        var action: ((CGSize, Bool) -> Void)?
    }
    @State private var monitor = Monitor()

    func body(content: Content) -> some View {
        content
            .onHover { monitor.isHovering = $0 }
            .onAppear {
                monitor.action = action
                guard monitor.token == nil else { return }
                let m = monitor
                m.token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    guard m.isHovering, let action = m.action else { return event }
                    let delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
                    action(delta, event.hasPreciseScrollingDeltas)
                    return nil
                }
            }
            .onDisappear {
                if let token = monitor.token { NSEvent.removeMonitor(token) }
                monitor.token = nil
            }
    }
}
#endif

#if os(iOS)
/// A two-finger pan (UIKit), which SwiftUI's drag gesture can't tell from a one-finger drag.
/// Reports the translation since the gesture began.
struct TwoFingerPanGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGSize) -> Void
    let onEnded: () -> Void

    init(onChanged: @escaping (CGSize) -> Void, onEnded: @escaping () -> Void) {
        self.onChanged = onChanged
        self.onEnded = onEnded
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Pans while pinching.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.minimumNumberOfTouches = 2
        recognizer.maximumNumberOfTouches = 2
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            let t = recognizer.translation(in: recognizer.view)
            onChanged(CGSize(width: t.x, height: t.y))
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }
}
#endif
#endif
