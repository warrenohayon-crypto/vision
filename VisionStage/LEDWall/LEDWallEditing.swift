//
//  LEDWallEditing.swift
//  VisionStage
//
//  The parametric LED wall's edits and display text (card D1-02, following the D1-01 deck): adding
//  a wall from the Library, editing its parameters from the inspector (each edit one undo step),
//  turning an older screen into a wall, the image or video it shows (kept in the package's
//  resources), and the names and lines the views show. Foundation and VisionStageCore only, so it
//  can be checked on a Mac (AppLogicTests).
//

import Foundation
import VisionStageCore

extension StageEditor {
    /// The LED wall parameters of a node, nil when it is not a parametric wall.
    func ledWall(of id: NodeID) -> LEDWallParameters? {
        document.node(id)?.kind.parametric.flatMap { LEDWallParameters($0) }
    }

    /// True for an older LED screen (a catalog panel or an assembled screen) that can become a wall.
    func canConvertToLEDWall(_ id: NodeID) -> Bool {
        guard let p = document.node(id)?.kind.parametric else { return false }
        return LEDWallParameters.canConvert(p)
    }

    /// Adds a wall upstage centre, on the first layer, and selects it.
    func addLEDWall(_ wall: LEDWallParameters, name: String = LEDWallText.defaultName) {
        let count = document.sceneNodeIDs().filter { id in
            document.node(id)?.kind.parametric.map(LEDWallParameters.isParametricWall) ?? false
        }.count
        let position = Self.defaultLEDWallPosition(sameKindCount: count)
        insertOnFirstLayer(actionName: String(localized: "Add \(name)")) { layerID in
            wall.makeNode(name: name, position: position, layerID: layerID)
        }
    }

    /// Upstage of the decks' spot (10 m from the origin, model space), each further wall 1 m
    /// further upstage so new walls don't overlap exactly.
    nonisolated static func defaultLEDWallPosition(sameKindCount: Int) -> SIMD3<Double> {
        SIMD3(0, 10 + Double(sameKindCount % 7), 0)
    }

    /// Sets a wall's parameters as one undo step (an older screen becomes a wall). Nothing happens
    /// when they are unchanged.
    func setLEDWall(_ id: NodeID, _ wall: LEDWallParameters, actionName: String = String(localized: "Edit LED Wall")) {
        guard let p = document.node(id)?.kind.parametric, p.typeID == .videoScreen else { return }
        if let current = LEDWallParameters(p), current == wall.clamped { return }
        perform(SetNodeValuesCommand.setLEDWall(wall, of: [id], in: document, actionName: actionName))
    }

    /// Edits one value of a wall (`body` changes a copy) as one undo step.
    func editLEDWall(_ id: NodeID, actionName: String = String(localized: "Edit LED Wall"), _ body: (inout LEDWallParameters) -> Void) {
        guard var wall = ledWall(of: id) else { return }
        body(&wall)
        setLEDWall(id, wall, actionName: actionName)
    }

    /// Turns an older screen into a wall of about the same size. A flown screen's height above its
    /// parent becomes the wall's bottom height (the node drops to the floor), so it stays where it
    /// was; one undo step.
    func convertToLEDWall(_ id: NodeID) {
        guard canConvertToLEDWall(id), let node = document.node(id), let p = node.kind.parametric else { return }
        var wall = LEDWallParameters(converting: p)
        let actionName = String(localized: "Make LED Wall")
        var commands: [any DocumentCommand] = []
        let z = node.transform.translation.z
        if z > 0.0005 {
            wall.bottomHeight = min(z, LEDWallParameters.bottomRange.upperBound)
            var t = node.transform
            t.translation.z = 0
            commands.append(SetNodeValuesCommand(.transform, values: [id: t], actionName: actionName))
        }
        // `setLEDWall` reads the node as it is now; built on a copy where the move already happened.
        var moved = document
        if let first = commands.first { _ = try? first.apply(to: &moved) }
        commands.append(SetNodeValuesCommand.setLEDWall(wall, of: [id], in: moved, actionName: actionName))
        perform(commands.count == 1 ? commands[0] : CompositeCommand(actionName, commands))
    }

    // MARK: Content

    /// Shows an image or video on a wall: keeps the file's bytes in the package's resources under
    /// a name no other resource has, then stores that name on the wall (one undo step). Returns
    /// the stored name, nil when `id` is not a wall or the file is empty.
    @discardableResult
    func setLEDWallContent(_ id: NodeID, data: Data, fileName: String) -> String? {
        guard ledWall(of: id) != nil, !data.isEmpty else { return nil }
        let name = uniqueResourceName(for: fileName, data: data)
        if resourceLibrary[name] == nil { storeResource(data, as: name) }
        editLEDWall(id, actionName: String(localized: "Set LED Content")) { $0.content = name }
        return name
    }

    /// Takes the content off a wall (the file stays in the library for undo).
    func clearLEDWallContent(_ id: NodeID) {
        editLEDWall(id, actionName: String(localized: "Remove LED Content")) { $0.content = nil }
    }

    /// A resource name for a new file: `led-<name>` with a safe file name (resource names have no
    /// folders), numbered when a different file already has that name. The same bytes under the
    /// same name reuse it.
    func uniqueResourceName(for fileName: String, data: Data) -> String {
        let safe = LEDWallText.safeFileName(fileName)
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var n = 1
        while true {
            let candidate = "led-" + (n == 1 ? safe : "\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            guard let existing = resourceLibrary[candidate] else { return candidate }
            if existing == data { return candidate }
            n += 1
        }
    }

    /// The resource files that belong in `document`'s package: every file of the opened package,
    /// plus each held file a wall of `document` (or of one of its symbols) shows. Content only an
    /// undone edit referenced is left out.
    func resourceFiles(for document: StageDocument) -> [String: Data] {
        var names = openedResourceNames
        names.formUnion(Self.ledContentNames(in: document))
        var files: [String: Data] = [:]
        for name in names { if let data = resourceLibrary[name] { files[name] = data } }
        return files
    }

    /// The content names walls of `document` show, scene and symbol nodes alike.
    nonisolated static func ledContentNames(in document: StageDocument) -> Set<String> {
        var names = Set<String>()
        for node in document.nodes {
            if let p = node.kind.parametric, LEDWallParameters.isParametricWall(p),
               let name = p.parameters[LEDWallParameters.Key.content]?.stringValue {
                names.insert(name)
            }
        }
        return names
    }

    /// A file URL for the renderer to read a resource from (a copy in the caches folder, written
    /// on first use), nil when the library has no such file.
    func resourceURL(_ name: String) -> URL? {
        guard let data = resourceLibrary[name] else { return nil }
        let folder: URL
        if let resourceCacheFolder {
            folder = resourceCacheFolder
        } else {
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("VisionStageResources", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            resourceCacheFolder = folder
        }
        let url = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                return nil
            }
        }
        return url
    }
}

/// Names and lines the LED wall views show, in the UI language.
enum LEDWallText {
    static var defaultName: String { String(localized: "LED Wall", comment: "Name of a new parametric LED wall.") }

    static func name(_ m: LEDWallParameters.Mounting) -> String {
        switch m {
        case .flown: String(localized: "ledwall.mounting.flown", defaultValue: "Flown", comment: "LED wall hung from a header bar.")
        case .groundStacked: String(localized: "Ground Stacked", comment: "LED wall standing on a ground support.")
        }
    }

    /// The cabinet's name: the catalog product, or "Generic 500 × 500".
    static func name(_ cabinet: LEDWallParameters.Cabinet, catalog: ProductCatalog = .bundled) -> String {
        if cabinet.isCatalogProduct, let product = catalog.product(id: cabinet.id) { return product.displayName }
        let w = Int((cabinet.width * 1000).rounded()), h = Int((cabinet.height * 1000).rounded())
        return String(localized: "Generic \(w) × \(h)", comment: "Generic LED cabinet: width × height in millimetres.")
    }

    /// "3.9 mm" — the pixel pitch.
    static func pitch(_ millimetres: Double) -> String {
        millimetres.formatted(.number.precision(.fractionLength(0...2))) + " mm"
    }

    /// "1 536 × 640 px".
    static func resolution(_ s: LEDWallSummary) -> String {
        String(localized: "\(s.pixelWidth.formatted()) × \(s.pixelHeight.formatted()) px", comment: "LED wall resolution in pixels: width × height.")
    }

    /// "12:5" or "16:9".
    static func aspect(_ s: LEDWallSummary) -> String {
        s.aspectLabel ?? s.aspectRatio.formatted(.number.precision(.fractionLength(2))) + ":1"
    }

    static func watts(_ w: Double) -> String {
        if w >= 1000 { return (w / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kW" }
        return w.formatted(.number.precision(.fractionLength(0))) + " W"
    }

    static func kilograms(_ kg: Double) -> String {
        kg.formatted(.number.precision(.fractionLength(0))) + " kg"
    }

    static func name(_ kind: LEDWallLayout.RiggingPiece.Kind) -> String {
        switch kind {
        case .headerBar: String(localized: "Header Bar", comment: "LED wall rigging: the bar the wall hangs from.")
        case .groundBar: String(localized: "Ground Support Bar", comment: "LED wall rigging: the floor bar a ground stack stands on.")
        case .groundBrace: String(localized: "Rear Brace", comment: "LED wall rigging: a brace behind a ground stack.")
        }
    }

    /// "8 × Header Bar 500 mm, 32 kg" — one rigging row (weights are estimates).
    static func riggingLine(_ piece: LEDWallLayout.RiggingPiece) -> String {
        let name = name(piece.kind)
        let weight = kilograms(piece.unitWeight * Double(piece.count))
        if piece.lengthMillimetres == 0 {
            return String(localized: "\(piece.count) × \(name), \(weight)", comment: "LED wall rigging: count, piece name and total weight.")
        }
        return String(localized: "\(piece.count) × \(name) \(piece.lengthMillimetres) mm, \(weight)",
                      comment: "LED wall rigging: count, piece name, length in millimetres and total weight.")
    }

    /// "Concave, radius 12.4 m" / "Flat".
    static func curve(_ s: LEDWallSummary, units: DocumentUnits) -> String {
        guard let radius = s.radius else { return String(localized: "ledwall.curve.flat", defaultValue: "Flat", comment: "LED wall with no curve.") }
        let r = units.format(radius)
        return s.curveAngle > 0
            ? String(localized: "Concave, radius \(r)", comment: "LED wall curving towards the audience, with its radius.")
            : String(localized: "Convex, radius \(r)", comment: "LED wall curving away from the audience, with its radius.")
    }

    /// The content's file name as picked (`led-show.mp4` → `show.mp4`).
    static func contentName(_ name: String) -> String {
        name.hasPrefix("led-") ? String(name.dropFirst(4)) : name
    }

    /// A file name safe inside the package: the last path component, without control or path
    /// characters, never empty.
    static func safeFileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = String(last.unicodeScalars.filter { !banned.contains($0) }).trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned.hasPrefix(".") { return "content" + cleaned }
        return cleaned
    }

    /// An angle typed in degrees (see ``DeckText/parseAngle(_:)``).
    static func parseAngle(_ text: String) -> Double? { DeckText.parseAngle(text) }
    static func formatAngle(_ degrees: Double) -> String { DeckText.formatAngle(degrees) }
}
