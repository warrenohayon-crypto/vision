//
//  ImportSettings.swift
//  VisionStage
//
//  The choices of the import options sheet (card I-08) and how they map to the interchange
//  package's `ImportOptions`. UI-free; checked on the Mac by AppLogicTests.
//

import Foundation
import VisionStageCore
import VisionStageInterchange

/// What the user chose in the import options sheet.
nonisolated struct ImportSettings: Sendable, Equatable {
    /// Where the imported objects go.
    enum Layer: Sendable, Hashable {
        /// The file's own layers (MVR, DXF); objects without one go to a layer named after the file.
        case fileLayers
        /// A new layer with this name.
        case newLayer
        /// An existing layer of the document.
        case existing(LayerID)
    }

    /// How the import is moved before it is placed.
    enum Origin: String, Sendable, Hashable, CaseIterable {
        /// Keep the file's coordinates.
        case keep
        /// Centre the import on the origin in X and Y; keep heights.
        case centre
        /// Centre it on the origin and put its bottom on the floor.
        case centreOnFloor
    }

    /// nil = what the file says (or the format's convention).
    var unit: LinearUnit?
    /// nil = what the file says (or the format's convention).
    var upAxis: UpAxis?
    var origin: Origin = .keep
    /// With a centring ``origin``: reuse the offset the previous import of the same file with the
    /// same option stored in the document, so a changed file lands in the same place (I-08b).
    /// Off, the import is centred on its own bounds again.
    var reuseStoredOrigin = true
    var layer: Layer = .fileLayers
    /// The name for ``Layer/newLayer``.
    var newLayerName: String = ""

    /// The defaults for a file: scene formats (MVR, GDTF, DXF) keep their layers and coordinates;
    /// a single model (OBJ, USDZ …) goes on a new layer named after the file.
    static func defaults(for format: InterchangeFormat, fileName: String) -> ImportSettings {
        var settings = ImportSettings()
        settings.newLayerName = (fileName as NSString).deletingPathExtension
        if settings.newLayerName.isEmpty { settings.newLayerName = fileName }
        settings.layer = keepsSourceLayers(format) ? .fileLayers : .newLayer
        return settings
    }

    /// Formats whose files have their own layers.
    static func keepsSourceLayers(_ format: InterchangeFormat) -> Bool {
        ["mvr", "gdtf", "dxf", "dwg", "ifc"].contains(format.id)
    }

    /// The options for `FormatRegistry.importFile` and `ImportMergeCommand`.
    func importOptions() -> ImportOptions {
        var options = ImportOptions()
        options.unitOverride = unit
        options.upAxisOverride = upAxis
        switch origin {
        case .keep: options.originAlignment = .keep
        case .centre: options.originAlignment = .centreOnOrigin
        case .centreOnFloor: options.originAlignment = .centreOnFloor
        }
        switch layer {
        case .fileLayers:
            options.layerPlacement = .sourceLayers
        case .newLayer:
            let name = newLayerName.trimmingCharacters(in: .whitespacesAndNewlines)
            options.layerPlacement = .newLayer(name: name.isEmpty ? "Import" : name)
        case .existing(let id):
            options.layerPlacement = .existingLayer(id)
        }
        return options
    }

    /// An existing-layer choice that no longer exists (the layer was deleted while the sheet was
    /// open) falls back to a new layer.
    func validated(against document: StageDocument) -> ImportSettings {
        guard case .existing(let id) = layer, !document.layers.contains(where: { $0.id == id }) else { return self }
        var copy = self
        copy.layer = .newLayer
        return copy
    }
}

// MARK: - Labels (French UI)

nonisolated extension ImportSettings.Origin {
    var label: String {
        switch self {
        case .keep: "Conserver les coordonnées du fichier"
        case .centre: "Centrer sur l’origine"
        case .centreOnFloor: "Centrer sur l’origine, posé au sol"
        }
    }
}

nonisolated enum ImportLabels {
    static func unit(_ unit: LinearUnit) -> String {
        switch unit.name {
        case "mm": "Millimètres"
        case "cm": "Centimètres"
        case "dm": "Décimètres"
        case "m": "Mètres"
        case "km": "Kilomètres"
        case "in": "Pouces"
        case "ft": "Pieds"
        case "yd": "Yards"
        default: unit.name
        }
    }

    static func upAxis(_ axis: UpAxis) -> String {
        switch axis {
        case .y: "Y vers le haut"
        case .z: "Z vers le haut"
        }
    }

    static func origin(_ origin: DecisionOrigin) -> String {
        switch origin {
        case .file: "lu dans le fichier"
        case .override: "choisi à l’import"
        case .assumed: "supposé, le fichier ne le précise pas"
        }
    }
}
