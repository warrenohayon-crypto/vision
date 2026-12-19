//
//  DraftingSession.swift
//  VisionStage
//
//  The 2D drafting tools' state machines (card D2-01), UI-free: the plan view feeds them cursor
//  positions (already snapped), clicks, typed lengths, Return and Escape, and they answer with a
//  preview and, when a shape is complete, the command that adds it on the current layer and class
//  (one undo step each). Points are page coordinates of the top view, which are model X/Y.
//
//  Tools
//  - Line: two clicks. Polyline: clicks, Return or double-click to finish open, click the first
//    point to close. Rectangle: two opposite corners. Circle: centre, then a point on it.
//    Arc: centre, start (sets the radius), end (counter-clockwise from the start). Text: one
//    click, then the text. Dimension: two measured points, then where the dimension line goes.
//  - Typed input (Return): a length goes from the last point toward the cursor (`3500`, `3.5m`,
//    `12'6"`); `length<angle` uses an angle in degrees; `dx;dy` is an offset (a rectangle's size).
//  - Ortho keeps segments horizontal or vertical.
//

import Foundation
import simd
import VisionStageCore

nonisolated enum DraftingTool: String, CaseIterable, Identifiable, Sendable {
    case select, line, polyline, rectangle, circle, arc, text, dimension
    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: String(localized: "Select", comment: "Drafting tool: select and move objects.")
        case .line: String(localized: "Line", comment: "Drafting tool.")
        case .polyline: String(localized: "Polyline", comment: "Drafting tool.")
        case .rectangle: String(localized: "Rectangle", comment: "Drafting tool.")
        case .circle: String(localized: "Circle", comment: "Drafting tool.")
        case .arc: String(localized: "Arc", comment: "Drafting tool.")
        case .text: String(localized: "Text", comment: "Drafting tool.")
        case .dimension: String(localized: "Dimension", comment: "Drafting tool.")
        }
    }

    var icon: String {
        switch self {
        case .select: "cursorarrow"
        case .line: "line.diagonal"
        case .polyline: "scribble"
        case .rectangle: "rectangle"
        case .circle: "circle"
        case .arc: "rainbow"
        case .text: "textformat"
        case .dimension: "ruler"
        }
    }

    /// Single-key shortcut on the Mac.
    var key: Character {
        switch self {
        case .select: "v"
        case .line: "l"
        case .polyline: "p"
        case .rectangle: "r"
        case .circle: "c"
        case .arc: "a"
        case .text: "t"
        case .dimension: "d"
        }
    }
}

extension LinearDimension.Orientation {
    var title: String {
        switch self {
        case .horizontal: String(localized: "Horizontal", comment: "Dimension orientation.")
        case .vertical: String(localized: "Vertical", comment: "Dimension orientation.")
        case .aligned: String(localized: "Aligned", comment: "Dimension orientation.")
        }
    }
}

/// Where new drawing goes.
nonisolated struct DraftingTarget: Equatable, Sendable {
    var layerID: LayerID?
    var classID: ClassID = StageClass.noneID
    /// Text and dimension text height, metres.
    var textHeight: Double = 0.2

    /// The first visible, unlocked layer (or none).
    static func defaultTarget(in document: StageDocument) -> DraftingTarget {
        DraftingTarget(layerID: document.layers.first { $0.isVisible && !$0.isLocked }?.id ?? document.layers.first?.id)
    }
}

nonisolated struct DraftingSession: Sendable {
    /// What a click, typed value or Return produced.
    enum Outcome: Sendable {
        case none
        /// Add this node (undoable); select it afterwards.
        case add(StageNode, actionName: String)
        /// The text tool needs the text for a label at this point.
        case needsText(SIMD2<Double>)
    }

    enum InputError: Error, Equatable {
        case notALength
        case nothingToMeasureFrom
    }

    private(set) var tool: DraftingTool
    var ortho = false
    var dimensionOrientation: LinearDimension.Orientation = .aligned
    /// Points clicked so far for the current shape.
    private(set) var points: [SIMD2<Double>] = []
    /// Anchors of the clicked points (dimension tool).
    private(set) var anchors: [LinearDimension.Anchor?] = []
    /// The cursor, after ortho.
    private(set) var cursor: SIMD2<Double>?

    init(tool: DraftingTool = .select) { self.tool = tool }

    var isDrawing: Bool { !points.isEmpty }

    mutating func setTool(_ tool: DraftingTool) {
        self.tool = tool
        cancel()
    }

    /// Drops the shape in progress.
    mutating func cancel() {
        points = []
        anchors = []
    }

    /// The point the cursor stands for: ortho from the last point, when on.
    func constrained(_ p: SIMD2<Double>) -> SIMD2<Double> {
        guard ortho, let last = points.last, tool != .circle, tool != .text else { return p }
        // The dimension's third point places the line; it is never constrained.
        if tool == .dimension, points.count == 2 { return p }
        return Drafting.ortho(from: last, to: p)
    }

    mutating func move(to p: SIMD2<Double>) { cursor = constrained(p) }

    /// A click (or tap) at `p`, already snapped; `anchor` is the curve handle the snap found, if any.
    mutating func click(at raw: SIMD2<Double>, anchor: LinearDimension.Anchor? = nil, target: DraftingTarget,
                        units: DocumentUnits, closeTolerance: Double = 1e-6) -> Outcome {
        let p = constrained(raw)
        cursor = p
        switch tool {
        case .select:
            return .none
        case .text:
            return .needsText(p)
        case .polyline:
            if points.count >= 3, let first = points.first, simd_distance(first, raw) <= closeTolerance {
                return finishPolyline(closed: true, target: target)
            }
            if let last = points.last, simd_distance(last, p) < 1e-9 { return .none }
            points.append(p)
            return .none
        default:
            points.append(p)
            anchors.append(anchor)
            return completeIfReady(target: target, units: units)
        }
    }

    /// Return: finishes an open polyline.
    mutating func finish(target: DraftingTarget) -> Outcome {
        guard tool == .polyline, points.count >= 2 else { return .none }
        return finishPolyline(closed: false, target: target)
    }

    /// Typed input: a length toward the cursor (or `length<angle`, or `dx;dy`), placed as a click.
    mutating func typed(_ text: String, target: DraftingTarget, units: DocumentUnits) throws(InputError) -> Outcome {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard let last = points.last else { throw .nothingToMeasureFrom }
        func length(_ t: String) throws(InputError) -> Double {
            do { return try units.parseLength(t.trimmingCharacters(in: .whitespaces)) } catch { throw .notALength }
        }
        let p: SIMD2<Double>
        if let sep = s.firstIndex(where: { $0 == ";" || $0 == "×" }) {
            p = last + SIMD2(try length(String(s[..<sep])), try length(String(s[s.index(after: sep)...])))
        } else if let lt = s.firstIndex(of: "<") {
            let d = try length(String(s[..<lt]))
            guard let degrees = Double(s[s.index(after: lt)...].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) else {
                throw .notALength
            }
            let a = degrees * .pi / 180
            p = last + d * SIMD2(cos(a), sin(a))
        } else {
            let d = try length(s)
            let toward = cursor.map(constrained) ?? last + SIMD2(1, 0)
            // Rectangles take a typed size as a square unless given as dx;dy.
            if tool == .rectangle {
                let dir = toward - last
                p = last + SIMD2(dir.x < 0 ? -d : d, dir.y < 0 ? -d : d)
            } else {
                p = Drafting.point(from: last, toward: toward, length: d)
            }
        }
        if tool == .polyline {
            points.append(p)
            cursor = p
            return .none
        }
        // A typed point is exact: no ortho, no snapping, no anchor.
        let wasOrtho = ortho
        ortho = false
        defer { ortho = wasOrtho }
        return click(at: p, target: target, units: units)
    }

    // MARK: Shapes

    /// The shape in progress, drawn to the cursor, in page (model X/Y) coordinates.
    func preview(textHeight: Double) -> [Curve2D] {
        guard let c = cursor, let first = points.first else { return [] }
        switch tool {
        case .select, .text: return []
        case .line: return [.line(start: first, end: c)]
        case .polyline: return [.polyline(points: points + [c], isClosed: false)]
        case .rectangle: return [Self.rectangle(first, c)]
        case .circle: return [.circle(center: first, radius: simd_distance(first, c)), .line(start: first, end: c)]
        case .arc:
            if points.count == 1 { return [.line(start: first, end: c), .circle(center: first, radius: simd_distance(first, c))] }
            return Self.arc(center: first, start: points[1], end: c).map { [$0, .line(start: first, end: points[1])] } ?? []
        case .dimension:
            if points.count == 1 { return [.line(start: first, end: c)] }
            let dim = LinearDimension(orientation: dimensionOrientation, start: first, end: points[1],
                                      offset: LinearDimension.offset(dimensionOrientation, start: first, end: points[1], through: c))
            return dim.geometry(textHeight: textHeight).segments.map { .line(start: $0.0, end: $0.1) }
        }
    }

    /// The first point and the shape so far, for status text ("Length 3500 mm").
    func measurement() -> Double? {
        guard let c = cursor, let last = points.last else { return nil }
        return simd_distance(last, c)
    }

    static func rectangle(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Curve2D {
        .polyline(points: [a, SIMD2(b.x, a.y), b, SIMD2(a.x, b.y)], isClosed: true)
    }

    static func arc(center: SIMD2<Double>, start: SIMD2<Double>, end: SIMD2<Double>) -> Curve2D? {
        let r = simd_distance(center, start)
        guard r > 1e-9, simd_distance(center, end) > 1e-9 else { return nil }
        func deg(_ p: SIMD2<Double>) -> Double { atan2(p.y - center.y, p.x - center.x) * 180 / .pi }
        return .arc(center: center, radius: r, startAngle: deg(start), endAngle: deg(end))
    }

    private mutating func completeIfReady(target: DraftingTarget, units: DocumentUnits) -> Outcome {
        let needed = [DraftingTool.line: 2, .rectangle: 2, .circle: 2, .arc: 3, .dimension: 3][tool] ?? 2
        guard points.count >= needed else { return .none }
        defer { cancel() }
        let a = points[0], b = points[1]
        switch tool {
        case .line:
            guard simd_distance(a, b) > 1e-9 else { return .none }
            return .add(Self.curveNode([.line(start: .zero, end: b - a)], at: a, name: String(localized: "Line", comment: "Drafting tool."), target: target),
                        actionName: String(localized: "Draw Line", comment: "Undo action name."))
        case .rectangle:
            guard abs(a.x - b.x) > 1e-9, abs(a.y - b.y) > 1e-9 else { return .none }
            return .add(Self.curveNode([Self.rectangle(.zero, b - a)], at: a, name: String(localized: "Rectangle", comment: "Drafting tool."), target: target),
                        actionName: String(localized: "Draw Rectangle", comment: "Undo action name."))
        case .circle:
            let r = simd_distance(a, b)
            guard r > 1e-9 else { return .none }
            return .add(Self.curveNode([.circle(center: .zero, radius: r)], at: a, name: String(localized: "Circle", comment: "Drafting tool."), target: target),
                        actionName: String(localized: "Draw Circle", comment: "Undo action name."))
        case .arc:
            guard let arc = Self.arc(center: .zero, start: b - a, end: points[2] - a) else { return .none }
            return .add(Self.curveNode([arc], at: a, name: String(localized: "Arc", comment: "Drafting tool."), target: target),
                        actionName: String(localized: "Draw Arc", comment: "Undo action name."))
        case .dimension:
            let c = points[2]
            guard simd_distance(a, b) > 1e-9 else { return .none }
            let dim = LinearDimension(orientation: dimensionOrientation, start: .zero, end: b - a,
                                      offset: LinearDimension.offset(dimensionOrientation, start: a, end: b, through: c),
                                      startAnchor: anchors[0], endAnchor: anchors[1])
            let value = dim.geometry(textHeight: target.textHeight).value
            let node = StageNode(name: String(localized: "Dimension", comment: "Drafting tool."),
                                 kind: .annotation(Annotation(text: dim.label(for: value, units: units), textHeight: target.textHeight, dimension: dim)),
                                 transform: StageTransform(translation: SIMD3(a.x, a.y, 0)), layerID: target.layerID, classID: target.classID)
            return .add(node, actionName: String(localized: "Add Dimension", comment: "Undo action name."))
        default:
            return .none
        }
    }

    private mutating func finishPolyline(closed: Bool, target: DraftingTarget) -> Outcome {
        defer { cancel() }
        guard let first = points.first, points.count >= 2 else { return .none }
        let curve = Curve2D.polyline(points: points.map { $0 - first }, isClosed: closed && points.count >= 3)
        return .add(Self.curveNode([curve], at: first, name: String(localized: "Polyline", comment: "Drafting tool."), target: target),
                    actionName: String(localized: "Draw Polyline", comment: "Undo action name."))
    }

    /// A text label at `p`.
    static func textNode(_ text: String, at p: SIMD2<Double>, target: DraftingTarget) -> StageNode? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return StageNode(name: String(t.prefix(40)), kind: .annotation(Annotation(text: t, textHeight: target.textHeight)),
                         transform: StageTransform(translation: SIMD3(p.x, p.y, 0)), layerID: target.layerID, classID: target.classID)
    }

    /// New free geometry with its origin at `origin` (curves relative to it), on the target layer and class.
    static func curveNode(_ curves: [Curve2D], at origin: SIMD2<Double>, name: String, target: DraftingTarget) -> StageNode {
        StageNode(name: name, kind: .geometry(FreeGeometry(curves: CurveSet(curves: curves))),
                  transform: StageTransform(translation: SIMD3(origin.x, origin.y, 0)), layerID: target.layerID, classID: target.classID)
    }
}
