import Foundation

/// A design layer (Vectorworks design layer, MVR `Layer`). Sheet layers and viewports for 2D
/// plots are a separate, later collection; they are not design layers.
public struct DesignLayer: Identifiable, Sendable, Equatable, Codable {
    public var id: LayerID
    public var name: String
    /// Vertical offset of the layer in metres, applied to its root objects (MVR layer matrix:
    /// Z translation only).
    public var elevation: Double
    public var isVisible: Bool
    public var isLocked: Bool
    public var color: StageColor?

    public init(id: LayerID = LayerID(), name: String, elevation: Double = 0, isVisible: Bool = true, isLocked: Bool = false, color: StageColor? = nil) {
        self.id = id; self.name = name; self.elevation = elevation
        self.isVisible = isVisible; self.isLocked = isLocked; self.color = color
    }
}

/// A class: a cross-layer visibility and styling category (Vectorworks class, MVR `Class`).
/// Every node has exactly one class; nodes without one use ``StageClass/noneID``.
public struct StageClass: Identifiable, Sendable, Equatable, Codable {
    public var id: ClassID
    /// Vectorworks-style hierarchical names use `-` as separator (e.g. `Lighting-Spots`).
    public var name: String
    public var isVisible: Bool
    public var color: StageColor?
    /// Default material for objects in this class.
    public var materialID: MaterialID?
    /// Default pen width (millimetres) for 2D curves in this class; nil = thinnest (D2-01).
    public var lineWeight: Double?

    public init(id: ClassID = ClassID(), name: String, isVisible: Bool = true, color: StageColor? = nil, materialID: MaterialID? = nil,
                lineWeight: Double? = nil) {
        self.id = id; self.name = name; self.isVisible = isVisible; self.color = color; self.materialID = materialID
        self.lineWeight = lineWeight
    }

    /// The built-in "None" class, present in every document. Fixed UUID so it is the same in every file.
    public static let noneID = ClassID(UUID(uuidString: "00000000-0000-0000-0000-00000000C1A5")!)
    public static let none = StageClass(id: noneID, name: "None")
}

/// A named hanging position (truss, pipe, boom; MVR `Position`). Fixtures and truss reference it.
public struct HangingPosition: Identifiable, Sendable, Equatable, Codable {
    public var id: HangingPositionID
    public var name: String

    public init(id: HangingPositionID = HangingPositionID(), name: String) {
        self.id = id; self.name = name
    }
}

/// A material. Textures are referenced by name; the files live in the `.vstage` package (F-03).
public struct StageMaterial: Identifiable, Sendable, Equatable, Codable {
    public var id: MaterialID
    public var name: String
    public var baseColor: StageColor
    public var metallic: Double
    public var roughness: Double
    public var emissiveColor: StageColor?
    public var baseColorTexture: String?
    public var normalTexture: String?

    public init(id: MaterialID = MaterialID(), name: String, baseColor: StageColor = .gray, metallic: Double = 0, roughness: Double = 0.5,
                emissiveColor: StageColor? = nil, baseColorTexture: String? = nil, normalTexture: String? = nil) {
        self.id = id; self.name = name; self.baseColor = baseColor; self.metallic = metallic; self.roughness = roughness
        self.emissiveColor = emissiveColor; self.baseColorTexture = baseColorTexture; self.normalTexture = normalTexture
    }
}
