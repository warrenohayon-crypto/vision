import Foundation
import VisionStageCore

/// A length unit of a source file, as metres per unit. Unlike the core's display `LengthUnit`
/// it covers every unit files declare (inches, feet, kilometres, DXF `$INSUNITS` values …) and
/// arbitrary factors.
public struct LinearUnit: Sendable, Hashable, Codable, CustomStringConvertible {
    public var metresPerUnit: Double
    /// Short name for reports, e.g. `mm`, `in`.
    public var name: String

    public init(metresPerUnit: Double, name: String) {
        precondition(metresPerUnit > 0 && metresPerUnit.isFinite, "metresPerUnit must be positive")
        self.metresPerUnit = metresPerUnit; self.name = name
    }

    /// The same unit as a core display unit (`feetInches` maps to feet).
    public init(_ unit: LengthUnit) {
        switch unit {
        case .millimeter: self = .millimetre
        case .centimeter: self = .centimetre
        case .meter: self = .metre
        case .feetInches: self = .foot
        }
    }

    public var description: String { name }

    public static let millimetre = LinearUnit(metresPerUnit: 0.001, name: "mm")
    public static let centimetre = LinearUnit(metresPerUnit: 0.01, name: "cm")
    public static let decimetre = LinearUnit(metresPerUnit: 0.1, name: "dm")
    public static let metre = LinearUnit(metresPerUnit: 1, name: "m")
    public static let kilometre = LinearUnit(metresPerUnit: 1000, name: "km")
    public static let inch = LinearUnit(metresPerUnit: 0.0254, name: "in")
    public static let foot = LinearUnit(metresPerUnit: 0.3048, name: "ft")
    public static let yard = LinearUnit(metresPerUnit: 0.9144, name: "yd")

    /// The choices offered in the import dialog (R-03: mm, cm, m, in, ft).
    public static let common: [LinearUnit] = [.millimetre, .centimetre, .metre, .inch, .foot]
}

/// Which source axis points up. Both are right-handed.
///
/// - `z`: CAD, MVR, GDTF, DXF, IFC, 3DS, and the document's own model space.
/// - `y`: glTF, USD (usually), OBJ (by habit), FBX (usually). Converted to Z-up by a +90° rotation
///   about X: source (x, y, z) becomes model (x, −z, y). This is the exact inverse of the
///   renderer's model → RealityKit rotation (F-07: (x, y, z) → (x, z, −y)).
public enum UpAxis: String, Sendable, Hashable, Codable, CaseIterable {
    case y
    case z
}

/// The coordinate space of some source data: its length unit and up-axis.
///
/// Decide this **per asset**, not per file: an MVR scene is Z-up millimetres while the glTF
/// meshes inside it are Y-up metres (R-01 §4.4).
public struct SourceSpace: Sendable, Hashable, Codable {
    public var unit: LinearUnit
    public var upAxis: UpAxis

    public init(unit: LinearUnit, upAxis: UpAxis) {
        self.unit = unit; self.upAxis = upAxis
    }

    /// The document's own space: metres, Z up.
    public static let model = SourceSpace(unit: .metre, upAxis: .z)
    /// glTF 2.0 by definition: metres, Y up.
    public static let gltf = SourceSpace(unit: .metre, upAxis: .y)
    /// MVR scene description: millimetres, Z up.
    public static let mvrScene = SourceSpace(unit: .millimetre, upAxis: .z)
    /// 3DS inside MVR (1 unit = 1 mm per the MVR spec), Z up.
    public static let threeDSInMVR = SourceSpace(unit: .millimetre, upAxis: .z)
    /// GDTF geometry: metres, Z up.
    public static let gdtf = SourceSpace(unit: .metre, upAxis: .z)
}

/// Where a unit or axis decision came from, for the import report.
public enum DecisionOrigin: String, Sendable, Hashable, Codable {
    /// Read from the file, or fixed by the format's specification (glTF is metres, Y up).
    case file
    /// Chosen by the user in the import options.
    case override
    /// Guessed: the file says nothing and the user chose nothing. The report warns.
    case assumed
}

/// The source space an importer settled on, with where each half came from.
public struct ResolvedSourceSpace: Sendable, Hashable, Codable {
    public var space: SourceSpace
    public var unitOrigin: DecisionOrigin
    public var upAxisOrigin: DecisionOrigin
    /// The user's extra uniform scale (1 = none).
    public var additionalScale: Double
    /// A unit or scale that could not be used (out of range or not a number), replaced by the fallback.
    public var rejectedUnit: String?

    public init(space: SourceSpace, unitOrigin: DecisionOrigin, upAxisOrigin: DecisionOrigin, additionalScale: Double = 1) {
        self.space = space; self.unitOrigin = unitOrigin; self.upAxisOrigin = upAxisOrigin
        self.additionalScale = additionalScale
    }

    /// The conversion from this space into model space.
    public var conversion: CoordinateConversion { CoordinateConversion(from: space, additionalScale: additionalScale) }

    /// Report notes describing the decision (a warning for each assumed half).
    public var notes: [InterchangeReport.Note] {
        var notes: [InterchangeReport.Note] = []
        if let rejectedUnit {
            notes.append(.init(.warning, "The unit \(rejectedUnit) is not usable; the import uses \(space.unit.name) instead."))
        }
        func describe(_ origin: DecisionOrigin) -> String {
            switch origin {
            case .file: "from the file"
            case .override: "chosen in the import options"
            case .assumed: "assumed; the file does not say"
            }
        }
        notes.append(.init(unitOrigin == .assumed ? .warning : .info, "Units: \(space.unit.name) (\(describe(unitOrigin)))."))
        notes.append(.init(upAxisOrigin == .assumed ? .warning : .info,
                           "Up axis: \(space.upAxis.rawValue.uppercased()) (\(describe(upAxisOrigin)))."))
        if additionalScale != 1 { notes.append(.init(.info, "Extra scale ×\(additionalScale) applied.")) }
        return notes
    }
}

/// Where imported nodes go in the document.
public enum LayerPlacement: Sendable, Hashable {
    /// Keep the file's layers: merged by ID (then by name, see ``ImportOptions/matchByName``);
    /// nodes without a usable layer go to a new layer named after the file. Use for MVR and DXF.
    case sourceLayers
    /// Put new nodes on a new layer with this name. Re-imported nodes keep the layer they are on.
    case newLayer(name: String)
    /// Put new nodes on an existing layer. Re-imported nodes keep the layer they are on.
    case existingLayer(LayerID)
}

/// Moving the whole import before it is placed.
public enum OriginAlignment: Sendable, Hashable {
    /// Keep the file's coordinates.
    case keep
    /// Add an offset (metres, model space) to everything.
    case translate(SIMD3<Double>)
    /// Move the centre of the import's bounds to the origin in X and Y; keep heights.
    case centreOnOrigin
    /// Move the centre of the bounds to the origin in X and Y and the bottom to Z = 0.
    case centreOnFloor
}

/// Options for one import, shown in the import dialog (I-08). Importers read the unit and axis
/// overrides; ``FormatRegistry/importFile(at:format:options:progress:)`` applies the recentring;
/// ``ImportMergeCommand`` applies the placement fields.
public struct ImportOptions: Sendable, Hashable {
    // Interpretation (read by importers)

    /// Overrides the file's (or the assumed) length unit.
    public var unitOverride: LinearUnit?
    /// Overrides the file's (or the assumed) up-axis.
    public var upAxisOverride: UpAxis?
    /// Extra uniform scale on top of the unit (for files exported at the wrong scale).
    public var additionalScale: Double
    /// Format-specific settings, keyed `<format id>.<name>` (e.g. `mvr.loadGDTFGeometry`).
    /// Each importer documents and parses its own keys.
    public var formatSettings: [String: String]

    // Precision (applied after the importer)

    /// Meshes whose vertex centre is farther than this (metres) from their local origin are
    /// recentred, and the offset moves into the referencing transforms (single-precision vertices
    /// lose detail far from the origin). nil = never.
    public var meshRecentringThreshold: Double?

    // Placement (applied by the merge)

    public var layerPlacement: LayerPlacement
    public var originAlignment: OriginAlignment
    /// When a layer or class in the import has an ID the document does not know but a name it
    /// does, use the document's (DXF and OBJ layers have no IDs).
    public var matchByName: Bool
    /// When re-importing, keep each existing node's visibility and lock flags and each existing
    /// layer's and class's visibility and lock flags instead of the file's.
    public var preserveUserState: Bool

    public init(unitOverride: LinearUnit? = nil, upAxisOverride: UpAxis? = nil, additionalScale: Double = 1,
                formatSettings: [String: String] = [:], meshRecentringThreshold: Double? = 100,
                layerPlacement: LayerPlacement = .sourceLayers, originAlignment: OriginAlignment = .keep,
                matchByName: Bool = true, preserveUserState: Bool = true) {
        self.unitOverride = unitOverride; self.upAxisOverride = upAxisOverride; self.additionalScale = additionalScale
        self.formatSettings = formatSettings; self.meshRecentringThreshold = meshRecentringThreshold
        self.layerPlacement = layerPlacement; self.originAlignment = originAlignment
        self.matchByName = matchByName; self.preserveUserState = preserveUserState
    }

    /// Decides the source space: an override wins, then what the file says, then `fallback`
    /// (marked ``DecisionOrigin/assumed``). Importers call this once per asset.
    ///
    /// - Parameters:
    ///   - fileUnit: the unit stated by the file or fixed by the format spec, if any.
    ///   - fileUpAxis: the up-axis stated by the file or fixed by the format spec, if any.
    ///   - fallback: what to assume when the file says nothing.
    public func resolveSourceSpace(fileUnit: LinearUnit?, fileUpAxis: UpAxis?, fallback: SourceSpace) -> ResolvedSourceSpace {
        var unit: (LinearUnit, DecisionOrigin) =
            if let u = unitOverride { (u, .override) } else if let u = fileUnit { (u, .file) } else { (fallback.unit, .assumed) }
        // A unit from a damaged file (0, NaN, 1e-320 metres per unit) can't be converted: use the
        // fallback and say so, instead of trapping later (review-01).
        var rejectedUnit: String?
        if !CoordinateConversion.isUsableScale(unit.0.metresPerUnit) {
            rejectedUnit = "\(unit.0.name) (\(unit.0.metresPerUnit) m)"
            unit = (fallback.unit, .assumed)
        }
        let axis: (UpAxis, DecisionOrigin) =
            if let a = upAxisOverride { (a, .override) } else if let a = fileUpAxis { (a, .file) } else { (fallback.upAxis, .assumed) }
        var scale = additionalScale
        if !(scale.isFinite && scale > 0 && CoordinateConversion.isUsableScale(unit.0.metresPerUnit * scale)) {
            rejectedUnit = rejectedUnit ?? "extra scale ×\(scale)"
            scale = 1
        }
        var resolved = ResolvedSourceSpace(space: SourceSpace(unit: unit.0, upAxis: axis.0), unitOrigin: unit.1, upAxisOrigin: axis.1,
                                           additionalScale: scale)
        resolved.rejectedUnit = rejectedUnit
        return resolved
    }

    /// A format setting as a Boolean (`true`/`false`/`1`/`0`/`yes`/`no`), or nil if absent or unparsable.
    public func boolSetting(_ key: String) -> Bool? {
        switch formatSettings[key]?.lowercased() {
        case "true", "1", "yes": true
        case "false", "0", "no": false
        default: nil
        }
    }
}
