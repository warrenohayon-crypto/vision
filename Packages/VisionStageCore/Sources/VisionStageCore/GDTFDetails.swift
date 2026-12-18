import Foundation

/// The parsed content of a GDTF `description.xml` that previz and paperwork need, held on
/// ``GDTFFixtureType/details`` (added by I-02).
///
/// Units are converted to model conventions on import: lengths in metres, angles in degrees,
/// weight in kg, power in W. Geometry transforms are in the fixture type's own space, which is
/// metres, right-handed, Z up (GDTF Table 1), like model space. Anything not listed here stays in the
/// `.gdtf` file, which the document keeps (F-03 `gdtf/` folder).
public struct GDTFFixtureDetails: Sendable, Equatable, Codable {
    /// `GDTF@DataVersion`, e.g. "1.1" or "1.2".
    public var dataVersion: String?
    public var shortName: String?
    public var longName: String?
    public var typeDescription: String?
    public var physical: GDTFPhysicalData
    public var models: [GDTFModel]
    /// The top-level geometries (`Geometries` children), each a tree.
    public var geometries: [GDTFGeometryNode]
    public var modes: [GDTFModeDetails]
    /// Number of wheels (colour, gobo, animation, prism) and wheel slots.
    public var wheelCount: Int
    public var wheelSlotCount: Int

    public init(dataVersion: String? = nil, shortName: String? = nil, longName: String? = nil, typeDescription: String? = nil,
                physical: GDTFPhysicalData = GDTFPhysicalData(), models: [GDTFModel] = [], geometries: [GDTFGeometryNode] = [],
                modes: [GDTFModeDetails] = [], wheelCount: Int = 0, wheelSlotCount: Int = 0) {
        self.dataVersion = dataVersion; self.shortName = shortName; self.longName = longName
        self.typeDescription = typeDescription; self.physical = physical; self.models = models
        self.geometries = geometries; self.modes = modes; self.wheelCount = wheelCount; self.wheelSlotCount = wheelSlotCount
    }

    /// Every geometry node in pre-order.
    public var allGeometryNodes: [GDTFGeometryNode] {
        var out: [GDTFGeometryNode] = []
        func visit(_ n: GDTFGeometryNode) { out.append(n); n.children.forEach(visit) }
        geometries.forEach(visit)
        return out
    }

    /// Every `Beam` geometry's data, in pre-order.
    public var beams: [GDTFBeam] { allGeometryNodes.compactMap(\.beam) }
}

/// `PhysicalDescriptions/Properties`: planning figures (label them as estimates in the UI).
public struct GDTFPhysicalData: Sendable, Equatable, Codable {
    /// Kilograms.
    public var weight: Double?
    /// Watts (the sum of all `PowerConsumption` entries).
    public var powerConsumption: Double?
    /// Metres (the height of the legs of a standing fixture).
    public var legHeight: Double?
    /// Degrees Celsius.
    public var operatingTemperatureLow: Double?
    public var operatingTemperatureHigh: Double?

    public init(weight: Double? = nil, powerConsumption: Double? = nil, legHeight: Double? = nil,
                operatingTemperatureLow: Double? = nil, operatingTemperatureHigh: Double? = nil) {
        self.weight = weight; self.powerConsumption = powerConsumption; self.legHeight = legHeight
        self.operatingTemperatureLow = operatingTemperatureLow; self.operatingTemperatureHigh = operatingTemperatureHigh
    }
}

/// A GDTF `Model`: one physical part's size and mesh.
public struct GDTFModel: Sendable, Equatable, Codable {
    public var name: String
    /// `Model@File` without folder and extension; nil for a built-in primitive.
    public var file: String?
    /// `PrimitiveType` (Cube, Cylinder, Sphere, Base, Yoke, Head, Scanner, Conventional, Pigtail, Undefined …).
    public var primitiveType: String
    /// Metres (`Length` along X, `Width` along Y, `Height` along Z).
    public var length: Double
    public var width: Double
    public var height: Double
    /// The mesh loaded for this model, if the importer could read its file.
    public var meshID: MeshID?

    public init(name: String, file: String? = nil, primitiveType: String = "Undefined", length: Double = 0, width: Double = 0,
                height: Double = 0, meshID: MeshID? = nil) {
        self.name = name; self.file = file; self.primitiveType = primitiveType
        self.length = length; self.width = width; self.height = height; self.meshID = meshID
    }
}

/// One node of a GDTF geometry tree (`Geometry`, `Axis`, `Beam`, `GeometryReference`, `Display` …).
public struct GDTFGeometryNode: Sendable, Equatable, Codable {
    /// The XML element name, e.g. `Axis`. Kept as a string so newer GDTF node types survive.
    public var type: String
    public var name: String
    public var model: String?
    /// Relative to the parent geometry, metres, Z up.
    public var transform: StageTransform
    /// For `Beam` (and beam-like) nodes.
    public var beam: GDTFBeam?
    /// For `GeometryReference`: the referenced top-level geometry.
    public var referencedGeometry: String?
    public var children: [GDTFGeometryNode]

    public init(type: String, name: String, model: String? = nil, transform: StageTransform = .identity, beam: GDTFBeam? = nil,
                referencedGeometry: String? = nil, children: [GDTFGeometryNode] = []) {
        self.type = type; self.name = name; self.model = model; self.transform = transform; self.beam = beam
        self.referencedGeometry = referencedGeometry; self.children = children
    }
}

/// Beam data of a GDTF `Beam` geometry (GDTF Table 41). The beam leaves along local −Z.
public struct GDTFBeam: Sendable, Equatable, Codable {
    /// Wash, Spot, None, Rectangle, PC, Fresnel, Glow.
    public var beamType: String
    /// Degrees.
    public var beamAngle: Double
    public var fieldAngle: Double
    /// Metres.
    public var beamRadius: Double
    /// Lumens.
    public var luminousFlux: Double
    /// Watts.
    public var powerConsumption: Double
    /// Kelvin.
    public var colorTemperature: Double
    public var lampType: String
    public var throwRatio: Double?
    public var rectangleRatio: Double?

    public init(beamType: String = "Wash", beamAngle: Double = 25, fieldAngle: Double = 25, beamRadius: Double = 0.05,
                luminousFlux: Double = 10_000, powerConsumption: Double = 1000, colorTemperature: Double = 6000,
                lampType: String = "Discharge", throwRatio: Double? = nil, rectangleRatio: Double? = nil) {
        self.beamType = beamType; self.beamAngle = beamAngle; self.fieldAngle = fieldAngle; self.beamRadius = beamRadius
        self.luminousFlux = luminousFlux; self.powerConsumption = powerConsumption; self.colorTemperature = colorTemperature
        self.lampType = lampType; self.throwRatio = throwRatio; self.rectangleRatio = rectangleRatio
    }
}

/// A DMX mode with its footprint per DMX break.
public struct GDTFModeDetails: Sendable, Equatable, Codable {
    public struct BreakFootprint: Sendable, Equatable, Codable {
        /// GDTF break number (`DMXBreak`, from 1).
        public var dmxBreak: Int
        /// DMX slots used in this break (the highest offset).
        public var footprint: Int
        public init(dmxBreak: Int, footprint: Int) { self.dmxBreak = dmxBreak; self.footprint = footprint }
    }

    public var name: String
    public var modeDescription: String?
    /// The mode's root geometry (`DMXMode@Geometry`).
    public var geometry: String
    /// Number of `DMXChannel` elements (a 16-bit channel counts once).
    public var channelCount: Int
    /// Sorted by break.
    public var footprints: [BreakFootprint]

    public init(name: String, modeDescription: String? = nil, geometry: String = "", channelCount: Int = 0,
                footprints: [BreakFootprint] = []) {
        self.name = name; self.modeDescription = modeDescription; self.geometry = geometry
        self.channelCount = channelCount; self.footprints = footprints
    }
}
