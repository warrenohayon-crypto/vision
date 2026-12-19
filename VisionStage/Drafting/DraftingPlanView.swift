//
//  DraftingPlanView.swift
//  VisionStage
//
//  The 2D view of the document window on Mac and iPad (card D2-01, replacing F-09's plan): the
//  plan from above, or the front or side elevation, drawn from a display list (2D curves, text,
//  dimensions, and each 3D object's projected outline) by Metal, with drafting tools in the plan.
//
//  Controls
//  - Pan: trackpad scroll, two fingers, or Shift/Option-drag (any drag with the Select tool that
//    doesn't start on the selected object). Zoom: mouse wheel or pinch.
//  - Select: click or tap. Drag the selected object to move it (snapped, Ortho applies); Delete
//    removes it. Escape cancels.
//  - Drawing tools (plan only): click points, or drag and release; type a length and Return.
//    Return finishes a polyline. Keys: V L P R C A T D pick tools, O toggles Ortho.
//

#if !os(visionOS)
import simd
import SwiftUI
import VisionStageCore
import VisionStageRender
#if os(macOS)
import AppKit
#endif

struct DraftingPlanView: View {
    let editor: StageEditor
    let objects: ViewportObjects
    let frameRequest: Int

    @State private var projection: PlanProjection = .top
    @State private var transform = PlanViewTransform()
    @State private var gestures = GestureComposer<PlanViewTransform>.plan
    @State private var size = CGSize(width: 1, height: 1)
    @State private var scene = PlanSceneModel()
    @State private var renderer = PlanRenderer()
    @State private var cornersVersion = 0
    @State private var hasFitted = false

    @State private var session = DraftingSession()
    @State private var target: DraftingTarget?
    @State private var snapping = true
    @State private var gridSnap = true
    /// The cursor (raw page point) and what it snapped to.
    @State private var cursor: SIMD2<Double>?
    @State private var snap: SnapCandidate?
    @State private var typed = ""
    @State private var inputError: String?
    @State private var textPoint: SIMD2<Double>?
    @State private var newText = ""
    @State private var drag: MoveDrag?
    @State private var dragRole: DragRole?
    @GestureState private var isDragGestureActive = false
    @FocusState private var typedFieldFocused: Bool
    @FocusState private var canvasFocused: Bool

    private enum DragRole { case pan, move, draw }

    /// A move of the selected node with the Select tool.
    private struct MoveDrag {
        var nodeID: NodeID
        var items: [Int]
        /// The snapped point it was picked up at.
        var reference: SIMD2<Double>
        var offset: SIMD2<Double> = .zero
    }

    private var isPlan: Bool { projection == .top }
    private var activeTool: DraftingTool { isPlan ? session.tool : .select }

    var body: some View {
        let doc = editor.document
        let selected = editor.selectedID
        // The list is read through the model (not captured), so edits update it in place without
        // copying it (PERF-02); `version` is what makes this body run again.
        let _ = scene.version
        let scene = scene
        let selectedItems = selected.map { scene.list.items(of: $0) } ?? []
        let overlay = PlanOverlay(transform: transform, size: size)
        ZStack {
            Canvas { context, _ in
                overlay.drawGrid(in: &context, projection: projection)
                if renderer == nil { overlay.drawStrokesFallback(scene.list, in: &context) }
            }
            if let renderer {
                PlanMetalView(renderer: renderer, scene: scene, listVersion: scene.version, center: transform.center,
                              scale: transform.scale, selectedItems: selectedItems, draggedItems: drag?.items ?? [],
                              dragOffset: drag?.offset ?? .zero)
                    .allowsHitTesting(false)
            }
            Canvas { context, _ in
                overlay.drawAnnotations(scene.list, in: &context, selected: Set(selectedItems), dragged: Set(drag?.items ?? []),
                                        dragOffset: drag?.offset ?? .zero)
                overlay.drawPreview(session.preview(textHeight: currentTarget(doc).textHeight), in: &context)
                if let snap { overlay.drawSnap(snap, in: &context) }
            }
            .allowsHitTesting(false)
        }
        .background(Color(white: 0.09))
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; if !hasFitted { fit() } }
        .gesture(SpatialTapGesture().onEnded { value in tap(at: value.location) })
        .simultaneousGesture(dragGesture)
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                dropDrag()
                update(.zoom, total: SIMD2(log(max(value.magnification, 0.001)), 0), anchor: value.startLocation)
            }
            .onEnded { _ in end(.zoom) })
        #if os(iOS)
        .gesture(TwoFingerPanGesture { translation in
            dropDrag()
            update(.pan, total: SIMD2(translation.width, translation.height))
        } onEnded: {
            end(.pan)
        })
        #endif
        #if os(macOS)
        .onScrollWheel { delta, isTrackpad in
            guard !gestures.isActive else { return }
            var t = transform
            if isTrackpad {
                t.pan(by: delta)
            } else {
                t.zoom(by: exp(delta.height * 0.08), around: hoverPoint ?? CGPoint(x: size.width / 2, y: size.height / 2), in: size)
            }
            transform = t
            objects.plan[projection] = t
        }
        #endif
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hoverPoint = location
                if dragRole == nil { pointerMoved(to: location) }
            case .ended:
                hoverPoint = nil
                if !session.isDrawing { snap = nil }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($canvasFocused)
        .onKeyPress(.escape) { escape(); return .handled }
        .onKeyPress(.return) { finish(); return .handled }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in deleteSelection(); return .handled }
        .onKeyPress(characters: .alphanumerics.union(CharacterSet(charactersIn: ".-'\"<;")), phases: .down) { press in
            keyPressed(press) ? .handled : .ignored
        }
        .overlay(alignment: .topLeading) { palette }
        .overlay(alignment: .top) { viewPicker }
        .overlay(alignment: .bottom) { statusBar(doc) }
        .alert(String(localized: "Text", comment: "Drafting tool."), isPresented: Binding(get: { textPoint != nil }, set: { if !$0 { textPoint = nil } })) {
            TextField(String(localized: "Text", comment: "Drafting tool."), text: $newText)
            Button(String(localized: "Add")) { addText() }
            Button(String(localized: "Cancel"), role: .cancel) { textPoint = nil }
        }
        .onChange(of: editor.store.revision, initial: true) { requestScene() }
        .onChange(of: projection) {
            session.cancel()
            snap = nil
            requestScene()
            if let saved = objects.plan[projection] { transform = saved } else { hasFitted = false }
        }
        .onChange(of: scene.version) { if !hasFitted { fit() } }
        .onChange(of: frameRequest) { fit() }
        .onChange(of: isDragGestureActive) { _, active in
            // A cancelled gesture never reaches onEnded: drop a move or rubber band in progress.
            guard !active, dragRole != nil else { return }
            Task { @MainActor in
                guard dragRole != nil else { return }
                dropDrag()
                end(.dragPan)
                dragRole = nil
            }
        }
        .task {
            canvasFocused = true
            await objects.rig.renderer.waitForPendingWork()
            objects.invalidateFootprints()
            cornersVersion += 1
            requestScene()
        }
        .accessibilityLabel(String(localized: "Plan of the scene"))
    }

    @State private var hoverPoint: CGPoint?

    // MARK: Scene

    private func requestScene() {
        let key = PlanSceneModel.Key(revision: editor.store.revision, projection: projection, cornersVersion: cornersVersion)
        scene.follow(editor.store)
        let objects = objects
        scene.request(editor.store.document, key: key, corners: objects.objectCorners(), cornersOf: { objects.objectCorners(of: $0) })
    }

    private func fit() {
        guard size.width > 1, let b = scene.list.bounds, scene.builtKey?.projection == projection else { return }
        transform = PlanViewTransform.fitting(min: b.min, max: b.max, in: size)
        objects.plan[projection] = transform
        hasFitted = true
    }

    private func currentTarget(_ doc: StageDocument) -> DraftingTarget {
        var t = target ?? DraftingTarget.defaultTarget(in: doc)
        // A layer or class deleted since it was chosen falls back to the default.
        if let l = t.layerID, doc.layer(l) == nil { t.layerID = DraftingTarget.defaultTarget(in: doc).layerID }
        if doc.classes[t.classID] == nil { t.classID = StageClass.noneID }
        return t
    }

    // MARK: Snapping

    private func snapSettings() -> SnapSettings {
        var kinds: Set<SnapKind> = snapping ? [.endpoint, .intersection, .midpoint, .center] : []
        if gridSnap { kinds.insert(.grid) }
        let step = PlanOverlay.gridStep(scale: transform.scale)
        return SnapSettings(enabledKinds: kinds, tolerance: 10 / transform.scale, grid: SnapGrid(spacing: step),
                            ranking: .priorityThenDistance)
    }

    /// The snapped page point for a view point (or the raw point when nothing is near).
    private func snapped(_ location: CGPoint, excluding: Set<NodeID> = []) -> (point: SIMD2<Double>, candidate: SnapCandidate?) {
        let p = transform.modelPoint(location, in: size)
        let s = snapSettings()
        guard !s.enabledKinds.isEmpty,
              let c = scene.list.snap(p, document: editor.store.document, settings: s, excluding: excluding) else { return (p, nil) }
        return (SIMD2(c.point.x, c.point.y), c)
    }

    private func pointerMoved(to location: CGPoint) {
        guard activeTool != .select || drag != nil else {
            cursor = transform.modelPoint(location, in: size)
            snap = nil
            return
        }
        let s = snapped(location)
        cursor = s.point
        snap = s.candidate
        session.move(to: s.point)
    }

    private func anchor(for candidate: SnapCandidate?, at p: SIMD2<Double>) -> LinearDimension.Anchor? {
        guard let candidate, [.endpoint, .midpoint, .center].contains(candidate.kind) else { return nil }
        let list = scene.list
        let prims = list.snapPrimitives(near: p, radius: 1e-6, document: editor.store.document)
        for owner in Set(prims.compactMap(\.owner)) {
            if let a = list.anchor(at: p, owner: owner, document: editor.store.document, tolerance: 1e-6) { return a }
        }
        return nil
    }

    // MARK: Input

    private func tap(at location: CGPoint) {
        canvasFocused = true
        if activeTool == .select {
            let p = transform.modelPoint(location, in: size)
            editor.selectedID = scene.list.pick(at: p, tolerance: 8 / transform.scale)
            return
        }
        click(at: location)
    }

    private func click(at location: CGPoint) {
        let s = snapped(location)
        let doc = editor.store.document
        let outcome = session.click(at: s.point, anchor: anchor(for: s.candidate, at: s.point), target: currentTarget(doc),
                                    units: doc.units, closeTolerance: 8 / transform.scale)
        handle(outcome)
        snap = s.candidate
    }

    private func handle(_ outcome: DraftingSession.Outcome) {
        inputError = nil
        switch outcome {
        case .none: break
        case let .add(node, actionName):
            if editor.perform(InsertNodeCommand(node, actionName: actionName)) { editor.selectedID = node.id }
        case let .needsText(p):
            newText = ""
            textPoint = p
        }
    }

    private func addText() {
        defer { textPoint = nil }
        guard let p = textPoint, let node = DraftingSession.textNode(newText, at: p, target: currentTarget(editor.store.document)) else { return }
        handle(.add(node, actionName: String(localized: "Add Text", comment: "Undo action name.")))
    }

    private func finish() {
        if !typed.isEmpty { submitTyped(); return }
        handle(session.finish(target: currentTarget(editor.store.document)))
    }

    private func escape() {
        if drag != nil { dropDrag(); return }
        if session.isDrawing { session.cancel(); typed = ""; return }
        if session.tool != .select { session.setTool(.select); return }
        editor.selectedID = nil
    }

    private func deleteSelection() {
        guard activeTool == .select || !session.isDrawing, let id = editor.selectedID else { return }
        editor.delete(id)
    }

    private func submitTyped() {
        let doc = editor.store.document
        do {
            handle(try session.typed(typed, target: currentTarget(doc), units: doc.units))
            typed = ""
        } catch .nothingToMeasureFrom {
            inputError = String(localized: "Click a first point, then type a length.", comment: "Drafting typed-input error.")
        } catch {
            inputError = String(localized: "Not a length: \(typed)", comment: "Drafting typed-input error; the argument is what was typed.")
        }
        canvasFocused = true
    }

    /// Tool keys, and digits starting a typed length.
    private func keyPressed(_ press: KeyPress) -> Bool {
        guard press.modifiers.subtracting(.shift).isEmpty, let ch = press.characters.first else { return false }
        if session.isDrawing, ch.isNumber || ".-'\"<;".contains(ch) {
            typed.append(ch)
            typedFieldFocused = true
            return true
        }
        let lower = Character(ch.lowercased())
        if lower == "o" { session.ortho.toggle(); return true }
        if let tool = DraftingTool.allCases.first(where: { $0.key == lower }), isPlan || tool == .select {
            session.setTool(tool)
            snap = nil
            return true
        }
        return false
    }

    // MARK: Drag

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($isDragGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                if dragRole == nil { dragRole = beginDrag(at: value.startLocation) }
                switch dragRole {
                case .move:
                    guard var d = drag else { return }
                    var p = snapped(value.location, excluding: [d.nodeID])
                    if session.ortho { p.point = Drafting.ortho(from: d.reference, to: p.point) }
                    d.offset = p.point - d.reference
                    snap = p.candidate
                    drag = d
                case .draw:
                    pointerMoved(to: value.location)
                default:
                    update(.dragPan, total: SIMD2(value.translation.width, value.translation.height))
                }
            }
            .onEnded { value in
                switch dragRole {
                case .move: commitMove()
                case .draw: click(at: value.location)
                default: end(.dragPan)
                }
                dragRole = nil
            }
    }

    private func beginDrag(at location: CGPoint) -> DragRole {
        if Self.panModifierHeld || gestures.isActive { return .pan }
        if activeTool != .select { return .draw }
        let p = transform.modelPoint(location, in: size)
        guard let id = editor.selectedID, scene.list.pick(at: p, tolerance: 8 / transform.scale) == id,
              editor.store.document.node(id)?.isLocked == false else { return .pan }
        let reference = snapped(location).point
        drag = MoveDrag(nodeID: id, items: scene.list.items(of: id), reference: reference)
        return .move
    }

    private func commitMove() {
        defer { drag = nil; snap = nil }
        guard let d = drag, simd_length(d.offset) > 1e-9 else { return }
        let delta = projection.unproject(d.offset)
        if let command = Drafting.translateCommand([d.nodeID], by: delta, in: editor.store.document,
                                                   actionName: String(localized: "Move")) {
            editor.perform(command)
        }
    }

    /// A second finger or a pinch drops a move or a rubber band in progress.
    private func dropDrag() {
        if dragRole == .move { drag = nil; snap = nil; dragRole = .pan }
        if dragRole == .draw { dragRole = .pan }
    }

    private func update(_ slot: GestureComposer<PlanViewTransform>.Slot, total: SIMD2<Double>, anchor: CGPoint = .zero) {
        gestures.viewSize = size
        if let t = gestures.update(slot, total: total, anchor: anchor, now: transform) { transform = t }
    }

    private func end(_ slot: GestureComposer<PlanViewTransform>.Slot) {
        if let t = gestures.end(slot) { transform = t }
        objects.plan[projection] = transform
    }

    private static var panModifierHeld: Bool {
        #if os(macOS)
        !NSEvent.modifierFlags.intersection([.shift, .option]).isEmpty
        #else
        false
        #endif
    }

    // MARK: Chrome

    private var viewPicker: some View {
        Picker(String(localized: "View", comment: "Plan or elevation picker."), selection: $projection) {
            ForEach(PlanProjection.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .padding(8)
        .help(String(localized: "Plan from above, or the front or side elevation"))
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(DraftingTool.allCases) { tool in
                Button {
                    session.setTool(tool)
                    snap = nil
                    canvasFocused = true
                } label: {
                    Image(systemName: tool.icon)
                        .frame(width: 28, height: 28)
                        .background(activeTool == tool ? Color.accentColor.opacity(0.35) : .clear, in: .rect(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(!isPlan && tool != .select)
                .help(tool.title + " (" + String(tool.key).uppercased() + ")")
                .accessibilityLabel(tool.title)
            }
            Divider().frame(width: 28)
            Toggle(isOn: $session.ortho) { Image(systemName: "angle") }
                .toggleStyle(.button)
                .help(String(localized: "Ortho: horizontal and vertical only (O)"))
                .accessibilityLabel(String(localized: "Ortho"))
            Toggle(isOn: $snapping) { Image(systemName: "scope") }
                .toggleStyle(.button)
                .help(String(localized: "Snap to ends, midpoints, centres and crossings"))
                .accessibilityLabel(String(localized: "Snap to Objects"))
            Toggle(isOn: $gridSnap) { Image(systemName: "grid") }
                .toggleStyle(.button)
                .help(String(localized: "Snap to the grid"))
                .accessibilityLabel(String(localized: "Snap to Grid"))
            if isPlan, session.tool == .dimension {
                Divider().frame(width: 28)
                Picker(String(localized: "Dimension"), selection: $session.dimensionOrientation) {
                    ForEach(LinearDimension.Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if isPlan, session.tool != .select {
                Divider().frame(width: 28)
                targetMenu
            }
        }
        .padding(6)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .padding(8)
    }

    /// The layer and class new drawing goes on.
    private var targetMenu: some View {
        let doc = editor.document
        let t = currentTarget(doc)
        return Menu {
            Picker(String(localized: "Layer"), selection: Binding(get: { t.layerID }, set: { var n = t; n.layerID = $0; target = n })) {
                ForEach(doc.layers.filter { !$0.isLocked }) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker(String(localized: "Class"), selection: Binding(get: { t.classID }, set: { var n = t; n.classID = $0; target = n })) {
                ForEach(doc.classes.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { Text($0.name).tag($0.id) }
            }
            Picker(String(localized: "Text Size"), selection: Binding(get: { t.textHeight }, set: { var n = t; n.textHeight = $0; target = n })) {
                ForEach([0.05, 0.1, 0.15, 0.2, 0.3, 0.5, 1.0], id: \.self) { Text(doc.units.format($0)).tag($0) }
            }
        } label: {
            Image(systemName: "square.3.layers.3d")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Layer, class and text size for new drawing"))
    }

    private func statusBar(_ doc: StageDocument) -> some View {
        HStack(spacing: 12) {
            Text(prompt).lineLimit(1)
            if let m = session.measurement() {
                Text(doc.units.format(m)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let snap { Text(snap.kind.title).foregroundStyle(.yellow) }
            if let inputError { Text(inputError).foregroundStyle(.red).lineLimit(1) }
            if session.isDrawing {
                TextField(String(localized: "Length"), text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .focused($typedFieldFocused)
                    .onSubmit { submitTyped() }
                    .help(String(localized: "A length toward the cursor (3500, 3.5m, 12'6\"), length<angle, or dx;dy"))
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: .capsule)
        .padding(8)
    }

    private var prompt: String {
        guard isPlan else { return String(localized: "Elevations show the model; draw in the Top view.") }
        let n = session.points.count
        switch session.tool {
        case .select: return String(localized: "Click to select; drag the selection to move it.")
        case .line: return n == 0 ? String(localized: "Line: click the start.") : String(localized: "Line: click the end, or type a length.")
        case .polyline:
            return n == 0 ? String(localized: "Polyline: click the first point.")
                : String(localized: "Polyline: click the next point; Return finishes, the first point closes.")
        case .rectangle: return n == 0 ? String(localized: "Rectangle: click a corner.") : String(localized: "Rectangle: click the opposite corner, or type width;height.")
        case .circle: return n == 0 ? String(localized: "Circle: click the centre.") : String(localized: "Circle: click a point on it, or type the radius.")
        case .arc:
            switch n {
            case 0: return String(localized: "Arc: click the centre.")
            case 1: return String(localized: "Arc: click the start, or type the radius.")
            default: return String(localized: "Arc: click the end (counter-clockwise).")
            }
        case .text: return String(localized: "Text: click where the text goes.")
        case .dimension:
            switch n {
            case 0: return String(localized: "Dimension: click the first point.")
            case 1: return String(localized: "Dimension: click the second point.")
            default: return String(localized: "Dimension: click where the dimension line goes.")
            }
        }
    }
}
#endif
