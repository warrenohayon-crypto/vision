//
//  LineArrayEditing.swift
//  VisionStage
//
//  The parametric line array's edits and display text (card D1-02, following the D1-01 deck):
//  adding an array from the Library, editing its parameters and per-box splays from the inspector
//  (each edit one undo step), turning an older hang into an array, and the names and lines the
//  views show. Foundation and VisionStageCore only, so it can be checked on a Mac (AppLogicTests).
//

import Foundation
import VisionStageCore

extension StageEditor {
    /// The line array parameters of a node, nil when it is not a parametric array.
    func lineArray(of id: NodeID) -> LineArrayParameters? {
        document.node(id)?.kind.parametric.flatMap { LineArrayParameters($0) }
    }

    /// True for an older hang (a line-array box product) that can become a parametric array.
    func canConvertToLineArray(_ id: NodeID) -> Bool {
        guard let p = document.node(id)?.kind.parametric else { return false }
        return LineArrayParameters.canConvert(p)
    }

    /// Adds an array at the downstage edge, stage left then stage right in turn, on the first
    /// layer, and selects it.
    func addLineArray(_ array: LineArrayParameters, name: String = LineArrayText.defaultName) {
        let count = document.sceneNodeIDs().filter { id in
            document.node(id)?.kind.parametric.map(LineArrayParameters.isParametricArray) ?? false
        }.count
        let position = Self.defaultLineArrayPosition(sameKindCount: count)
        insertOnFirstLayer(actionName: String(localized: "Add \(name)")) { layerID in
            array.makeNode(name: name, position: position, layerID: layerID)
        }
    }

    /// Left and right of the stage front (x = ∓8 m, model space), alternating; each further pair
    /// 3 m further out.
    nonisolated static func defaultLineArrayPosition(sameKindCount: Int) -> SIMD3<Double> {
        let side: Double = sameKindCount.isMultiple(of: 2) ? -1 : 1
        let pair = Double((sameKindCount / 2) % 5)
        return SIMD3(side * (8 + 3 * pair), 0, 0)
    }

    /// Sets an array's parameters as one undo step (an older hang becomes an array). Nothing
    /// happens when they are unchanged.
    func setLineArray(_ id: NodeID, _ array: LineArrayParameters, actionName: String = String(localized: "Edit Line Array")) {
        guard let p = document.node(id)?.kind.parametric, p.typeID == .product else { return }
        if let current = LineArrayParameters(p), current == array.clamped { return }
        perform(SetNodeValuesCommand.setLineArray(array, of: [id], in: document, actionName: actionName))
    }

    /// Edits one value of an array (`body` changes a copy) as one undo step.
    func editLineArray(_ id: NodeID, actionName: String = String(localized: "Edit Line Array"), _ body: (inout LineArrayParameters) -> Void) {
        guard var array = lineArray(of: id) else { return }
        body(&array)
        setLineArray(id, array, actionName: actionName)
    }

    /// Sets the splay between box `index` and the one above it (box 0's is its angle under the
    /// frame), in degrees.
    func setLineArraySplay(_ id: NodeID, box index: Int, degrees: Double) {
        editLineArray(id) { array in
            guard array.splays.indices.contains(index) else { return }
            array.splays[index] = degrees
        }
    }

    /// Changes the box model: the frame follows (the box's own frame, or the generic bumper)
    /// unless the array has none.
    func setLineArrayBox(_ id: NodeID, _ box: LineArrayParameters.Box) {
        editLineArray(id) { $0 = $0.withBox(box) }
    }

    /// Turns an older hang into an array of the same box and count. An older flown hang hangs
    /// from its origin (under its bumper), so the node's height becomes the trim height and the
    /// node drops to its parent's floor: the array stays where it was. A ground stack becomes an
    /// array trimmed 9 m above it. One undo step.
    func convertToLineArray(_ id: NodeID) {
        guard canConvertToLineArray(id), let node = document.node(id), let p = node.kind.parametric else { return }
        let actionName = String(localized: "Make Line Array")
        let hung = p.parameters["hung"]?.boolValue ?? false
        let z = hung ? node.transform.translation.z : 0
        let trim = z >= LineArrayParameters.trimRange.lowerBound ? min(z, LineArrayParameters.trimRange.upperBound) : 9
        let array = LineArrayParameters(converting: p, trimHeight: trim)
        var commands: [any DocumentCommand] = []
        if abs(z) > 0.0005 {
            var t = node.transform
            t.translation.z = 0
            commands.append(SetNodeValuesCommand(.transform, values: [id: t], actionName: actionName))
        }
        var moved = document
        if let first = commands.first { _ = try? first.apply(to: &moved) }
        commands.append(SetNodeValuesCommand.setLineArray(array, of: [id], in: moved, actionName: actionName))
        perform(commands.count == 1 ? commands[0] : CompositeCommand(actionName, commands))
    }
}

extension LineArrayParameters {
    /// This array with another box model: the frame follows (the box's own frame, or the generic
    /// bumper) unless the array has none.
    func withBox(_ box: Box) -> LineArrayParameters {
        var a = self
        a.box = box
        if a.frame != nil { a.frame = LineArrayCatalog.defaultFrame(for: box) }
        return a
    }
}

/// Names and lines the line array views show, in the UI language.
enum LineArrayText {
    static var defaultName: String { String(localized: "Line Array", comment: "Name of a new parametric line array.") }

    /// The box's name: its catalog product, or its ID.
    static func name(_ box: LineArrayParameters.Box, catalog: ProductCatalog = .bundled) -> String {
        catalog.product(id: box.id)?.displayName ?? box.id
    }

    /// The frame's name, or "No Frame".
    static func name(_ frame: LineArrayParameters.Frame?, catalog: ProductCatalog = .bundled) -> String {
        guard let frame else { return String(localized: "No Frame", comment: "Line array hung without a rigging frame.") }
        return catalog.product(id: frame.id)?.displayName ?? frame.id
    }

    /// "Box 3" — 1-based from the top.
    static func boxLabel(_ index: Int) -> String {
        String(localized: "Box \(index + 1)", comment: "Line array box, numbered from the top.")
    }

    /// "−4.5°" — the angle of a box's axis below the horizontal is shown as a downward tilt.
    static func tilt(_ degrees: Double) -> String {
        DeckText.formatAngle(degrees)
    }

    static func parseAngle(_ text: String) -> Double? { DeckText.parseAngle(text) }
    static func formatAngle(_ degrees: Double) -> String { DeckText.formatAngle(degrees) }

    static func kilograms(_ kg: Double) -> String { LEDWallText.kilograms(kg) }

    /// "Covers 6.2 m to 38 m from the array" — where the fans land on the listening plane.
    static func coverage(_ s: LineArraySummary, units: DocumentUnits) -> String {
        String(localized: "From \(units.format(s.coverageStart)) to \(units.format(s.coverageEnd))",
               comment: "Line array coverage preview: nearest and farthest distance where the fans reach the audience plane.")
    }

    /// The note under the coverage preview.
    static var coverageNote: String {
        String(localized: "Visual approximation from each box’s nominal vertical dispersion, not an acoustic prediction. Use the manufacturer’s software to design the array.",
               comment: "Line array coverage preview disclaimer.")
    }
}
