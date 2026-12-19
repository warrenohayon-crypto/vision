import Foundation

/// What a node is. Every kind can have child nodes (MVR allows `ChildList` on fixtures, truss,
/// supports and video screens, not only on groups).
///
/// Encoded as `{"type": "<tag>", "value": {...}}` (no `value` for `group`).
public enum NodeKind: Sendable, Equatable, Codable {
    /// A plain container (MVR `GroupObject`).
    case group
    /// An instance of a ``SymbolDefinition`` (MVR `Symbol`); placed by the node transform.
    case symbolInstance(SymbolInstance)
    /// A parametric object: a type ID plus parameters (deck, truss, roof, support, screen …).
    case parametric(ParametricObject)
    /// Free geometry: meshes and/or 2D curves (MVR `SceneObject` without a GDTF spec).
    case geometry(FreeGeometry)
    /// A lighting (or other DMX) device (MVR `Fixture`).
    case fixture(FixtureData)
    /// A plain light (no GDTF): work lights, house lights, render lights.
    case lightSource(LightSource)
    /// A saved camera view.
    case camera(CameraSettings)
    /// Text and leaders in 3D or on a plan.
    case annotation(Annotation)
    /// A focus target fixtures aim at (MVR `FocusPoint`). Not one of the F-02 card's eight kinds;
    /// added because fixtures reference it by UUID and it must survive an MVR round trip.
    case focusPoint(FocusPoint)

    public enum Tag: String, Sendable, Codable, CaseIterable {
        case group, symbolInstance, parametric, geometry, fixture, lightSource, camera, annotation, focusPoint
    }

    public var tag: Tag {
        switch self {
        case .group: .group
        case .symbolInstance: .symbolInstance
        case .parametric: .parametric
        case .geometry: .geometry
        case .fixture: .fixture
        case .lightSource: .lightSource
        case .camera: .camera
        case .annotation: .annotation
        case .focusPoint: .focusPoint
        }
    }

    public var fixture: FixtureData? { if case .fixture(let f) = self { f } else { nil } }
    public var parametric: ParametricObject? { if case .parametric(let p) = self { p } else { nil } }
    public var symbolInstance: SymbolInstance? { if case .symbolInstance(let s) = self { s } else { nil } }
    public var geometry: FreeGeometry? { if case .geometry(let g) = self { g } else { nil } }

    /// Inline geometry items carried by this kind (empty for kinds without any).
    public var geometryItems: [GeometryItem] {
        switch self {
        case .geometry(let g): g.items
        case .parametric(let p): p.importedGeometry
        case .focusPoint(let f): f.geometry
        case .fixture(let f): f.geometry
        default: []
        }
    }

    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Tag.self, forKey: .type) {
        case .group: self = .group
        case .symbolInstance: self = .symbolInstance(try c.decode(SymbolInstance.self, forKey: .value))
        case .parametric: self = .parametric(try c.decode(ParametricObject.self, forKey: .value))
        case .geometry: self = .geometry(try c.decode(FreeGeometry.self, forKey: .value))
        case .fixture: self = .fixture(try c.decode(FixtureData.self, forKey: .value))
        case .lightSource: self = .lightSource(try c.decode(LightSource.self, forKey: .value))
        case .camera: self = .camera(try c.decode(CameraSettings.self, forKey: .value))
        case .annotation: self = .annotation(try c.decode(Annotation.self, forKey: .value))
        case .focusPoint: self = .focusPoint(try c.decode(FocusPoint.self, forKey: .value))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tag, forKey: .type)
        switch self {
        case .group: break
        case .symbolInstance(let v): try c.encode(v, forKey: .value)
        case .parametric(let v): try c.encode(v, forKey: .value)
        case .geometry(let v): try c.encode(v, forKey: .value)
        case .fixture(let v): try c.encode(v, forKey: .value)
        case .lightSource(let v): try c.encode(v, forKey: .value)
        case .camera(let v): try c.encode(v, forKey: .value)
        case .annotation(let v): try c.encode(v, forKey: .value)
        case .focusPoint(let v): try c.encode(v, forKey: .value)
        }
    }
}

public struct SymbolInstance: Sendable, Equatable, Codable {
    public var symbolID: SymbolID
    public init(symbolID: SymbolID) { self.symbolID = symbolID }
}

/// Stable string ID of a parametric object type. Open-ended (F-06 maps catalog products onto
/// these), with well-known constants.
public struct ParametricTypeID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }

    public static let deck: ParametricTypeID = "deck"
    public static let stairs: ParametricTypeID = "stairs"
    public static let truss: ParametricTypeID = "truss"
    public static let roof: ParametricTypeID = "roof"
    public static let tent: ParametricTypeID = "tent"
    /// Hoist, rope or ground support (MVR `Support`).
    public static let support: ParametricTypeID = "support"
    /// LED wall or projection screen (MVR `VideoScreen`).
    public static let videoScreen: ParametricTypeID = "videoScreen"
    /// MVR `Projector`.
    public static let projector: ParametricTypeID = "projector"
    /// A catalog product drawn as a box or simple shape (speakers, tables, consoles …).
    public static let product: ParametricTypeID = "product"
}

/// A parametric object: type ID plus parameters. Geometry is generated from the parameters by
/// the geometry code; `importedGeometry` keeps the source geometry of imported objects (MVR
/// `Truss`, `Support`, `VideoScreen`, `Projector`) until parameters can regenerate it.
public struct ParametricObject: Sendable, Equatable, Codable {
    public var typeID: ParametricTypeID
    public var parameters: [String: PropertyValue]
    /// The app catalog product this object was made from (F-06), if any.
    public var catalogProductID: String?
    public var hangingPositionID: HangingPositionID?
    /// Free-text purpose (MVR `Function`).
    public var function: String?
    /// Optional GDTF type and mode: MVR `Truss`, `Support`, `VideoScreen` and `Projector` may carry a
    /// `GDTFSpec`/`GDTFMode` (truss `Structure` geometry, support capacities, display geometry).
    public var gdtf: GDTFReference?
    public var modeName: String?
    public var importedGeometry: [GeometryItem]

    public init(typeID: ParametricTypeID, parameters: [String: PropertyValue] = [:], catalogProductID: String? = nil,
                hangingPositionID: HangingPositionID? = nil, function: String? = nil, gdtf: GDTFReference? = nil,
                modeName: String? = nil, importedGeometry: [GeometryItem] = []) {
        self.typeID = typeID; self.parameters = parameters; self.catalogProductID = catalogProductID
        self.hangingPositionID = hangingPositionID; self.function = function; self.gdtf = gdtf; self.modeName = modeName
        self.importedGeometry = importedGeometry
    }

    public subscript(parameter name: String) -> PropertyValue? {
        get { parameters[name] }
        set { parameters[name] = newValue }
    }
}

/// Free geometry: inline mesh/symbol items and an optional 2D curve set.
public struct FreeGeometry: Sendable, Equatable, Codable {
    public var items: [GeometryItem]
    public var curves: CurveSet?
    /// For a modeled solid (D4-01): its editable recipe; `items` then holds the evaluated mesh.
    /// Optional, so documents without solids encode as before.
    public var solid: SolidDefinition?

    public init(items: [GeometryItem] = [], curves: CurveSet? = nil, solid: SolidDefinition? = nil) {
        self.items = items; self.curves = curves; self.solid = solid
    }

    public static func mesh(_ ref: MeshReference) -> FreeGeometry { FreeGeometry(items: [.mesh(ref)]) }
}

public struct LightSource: Sendable, Equatable, Codable {
    public enum LightType: String, Sendable, Codable, CaseIterable { case point, spot, directional, area }

    public var type: LightType
    public var color: StageColor
    /// Luminous flux in lumens.
    public var intensity: Double
    /// Degrees, for spots.
    public var beamAngle: Double?
    public var fieldAngle: Double?
    /// Metres; nil = unlimited.
    public var range: Double?
    public var castsShadows: Bool

    public init(type: LightType = .point, color: StageColor = .white, intensity: Double = 1000, beamAngle: Double? = nil,
                fieldAngle: Double? = nil, range: Double? = nil, castsShadows: Bool = false) {
        self.type = type; self.color = color; self.intensity = intensity; self.beamAngle = beamAngle
        self.fieldAngle = fieldAngle; self.range = range; self.castsShadows = castsShadows
    }
}

/// A camera. Looks along its local −Z with +Y up in its own frame (glTF/RealityKit camera convention);
/// the node transform places it in Z-up model space.
public struct CameraSettings: Sendable, Equatable, Codable {
    public enum Projection: String, Sendable, Codable { case perspective, orthographic }

    public var projection: Projection
    /// Vertical field of view, degrees (perspective).
    public var fieldOfView: Double
    /// Visible height in metres (orthographic).
    public var orthographicHeight: Double
    public var nearClip: Double
    public var farClip: Double

    public init(projection: Projection = .perspective, fieldOfView: Double = 60, orthographicHeight: Double = 10,
                nearClip: Double = 0.05, farClip: Double = 1000) {
        self.projection = projection; self.fieldOfView = fieldOfView; self.orthographicHeight = orthographicHeight
        self.nearClip = nearClip; self.farClip = farClip
    }
}

public struct Annotation: Sendable, Equatable, Codable {
    public var text: String
    /// Text height in metres (model space).
    public var textHeight: Double
    /// Leader points in the node's local frame, from the text to the target.
    public var leader: [SIMD3<Double>]
    /// True if the annotation faces the viewer in 3D instead of lying in the local XY plane.
    public var isBillboard: Bool
    /// Set when the annotation is a linear dimension (D2-01). `text` then holds the measured value
    /// as last written, so code that doesn't know dimensions still shows a sensible label.
    public var dimension: LinearDimension?

    public init(text: String, textHeight: Double = 0.1, leader: [SIMD3<Double>] = [], isBillboard: Bool = false,
                dimension: LinearDimension? = nil) {
        self.text = text; self.textHeight = textHeight; self.leader = leader; self.isBillboard = isBillboard
        self.dimension = dimension
    }
}

public struct FocusPoint: Sendable, Equatable, Codable {
    public var geometry: [GeometryItem]
    public init(geometry: [GeometryItem] = []) { self.geometry = geometry }
}
