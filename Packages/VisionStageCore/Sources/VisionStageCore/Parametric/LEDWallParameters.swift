import Foundation

/// The parameters of a parametric LED wall (card D1-02): a grid of cabinets (columns × rows), an
/// angle between neighbouring columns (concave or convex curve), flown on header bars or stacked
/// on the ground, and optional content (an image or video from the document's resources) shown on
/// its face.
///
/// A wall is a `.parametric` node of type ``ParametricTypeID/videoScreen``. Its values live in
/// `parameters` under `ledwall.*` keys, next to the generic `width`, `depth` and `height` keys
/// (overall size, so box fallbacks are the right size) and `quantity` (the cabinet count, so the
/// equipment list and the totals count cabinets). A catalog cabinet is also the node's
/// `catalogProductID`. The `.vstage` format does not change. Older screens (a catalog panel or an
/// assembled screen) have no `ledwall.cabinet` key and keep their simple model.
///
/// The cabinet's figures (size, pitch, weight, power) are stored with the wall, so the wall keeps
/// its numbers when the catalog changes or when it travels through MVR.
///
/// Local frame (model space, metres, Z up): the wall's front face is centred on X at y = 0 (the
/// middle column, or the middle joint for an even number of columns), facing −Y (the audience);
/// its bottom is ``bottomHeight`` above the node's origin.
public struct LEDWallParameters: Sendable, Hashable {

    /// One LED cabinet (panel) type.
    public struct Cabinet: Sendable, Hashable, Identifiable {
        /// Catalog product ID, or ``LEDCabinets/generic500x500ID`` / ``LEDCabinets/generic500x1000ID``.
        public var id: String
        /// Metres.
        public var width: Double
        public var height: Double
        public var depth: Double
        /// Pixel pitch, millimetres.
        public var pitch: Double
        /// Kilograms.
        public var weight: Double
        /// Watts, maximum (full white).
        public var maxPower: Double
        /// Watts, typical (video content); an estimate when the catalog has no figure.
        public var typicalPower: Double

        public init(id: String, width: Double, height: Double, depth: Double, pitch: Double, weight: Double,
                    maxPower: Double, typicalPower: Double? = nil) {
            self.id = id; self.width = width; self.height = height; self.depth = depth; self.pitch = pitch
            self.weight = weight; self.maxPower = maxPower
            self.typicalPower = typicalPower ?? (maxPower * LEDCabinets.typicalPowerRatio).rounded()
        }

        /// True for a catalog product (not one of the generic cabinets).
        public var isCatalogProduct: Bool { !LEDCabinets.genericIDs.contains(id) }

        /// Pixels across one cabinet.
        public var pixelsWide: Int { pitch > 0 ? max(1, Int((width * 1000 / pitch).rounded())) : 0 }
        /// Pixels down one cabinet.
        public var pixelsHigh: Int { pitch > 0 ? max(1, Int((height * 1000 / pitch).rounded())) : 0 }
    }

    /// How the wall is held up.
    public enum Mounting: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        /// Hung from a header bar (one flybar per column) above the top row.
        case flown
        /// Stacked on a ground-support base with rear braces.
        case groundStacked
        public var id: String { rawValue }
    }

    // MARK: Limits

    public static let gridRange: ClosedRange<Int> = 1...200
    /// Degrees between neighbouring columns; positive curves the ends towards the audience (concave).
    public static let curveRange: ClosedRange<Double> = -15...15
    public static let bottomRange: ClosedRange<Double> = 0...30
    public static let pitchRange: ClosedRange<Double> = 0.5...100
    /// Header bar (flybar) height above the top row, metres.
    public static let headerHeight = 0.1
    /// Ground-stack base height, metres.
    public static let baseHeight = 0.1

    // MARK: Values

    public var cabinet: Cabinet
    public var columns: Int
    public var rows: Int
    /// Degrees between neighbouring columns (``curveRange``): positive concave, negative convex.
    public var curveAngle: Double
    public var mounting: Mounting
    /// Height of the bottom of the cabinets above the node's origin, metres.
    public var bottomHeight: Double
    /// Name of the content file in the document's resources (the package's `textures/`), or nil.
    public var content: String?

    public init(cabinet: Cabinet = LEDCabinets.generic500x500, columns: Int = 8, rows: Int = 5, curveAngle: Double = 0,
                mounting: Mounting = .flown, bottomHeight: Double = 1, content: String? = nil) {
        self.cabinet = cabinet; self.columns = columns; self.rows = rows; self.curveAngle = curveAngle
        self.mounting = mounting; self.bottomHeight = bottomHeight; self.content = content
    }

    /// The same values brought into range.
    public var clamped: LEDWallParameters {
        var c = self
        c.columns = min(max(columns, Self.gridRange.lowerBound), Self.gridRange.upperBound)
        c.rows = min(max(rows, Self.gridRange.lowerBound), Self.gridRange.upperBound)
        c.curveAngle = ParameterReading.clamp(curveAngle, Self.curveRange, 0)
        c.bottomHeight = ParameterReading.clamp(bottomHeight, Self.bottomRange, 1)
        c.cabinet.width = ParameterReading.clamp(cabinet.width, 0.05...3, 0.5)
        c.cabinet.height = ParameterReading.clamp(cabinet.height, 0.05...3, 0.5)
        c.cabinet.depth = ParameterReading.clamp(cabinet.depth, 0.01...1, 0.08)
        c.cabinet.pitch = ParameterReading.clamp(cabinet.pitch, Self.pitchRange, 3.9)
        c.cabinet.weight = ParameterReading.clamp(cabinet.weight, 0...500, 0)
        c.cabinet.maxPower = ParameterReading.clamp(cabinet.maxPower, 0...10_000, 0)
        c.cabinet.typicalPower = ParameterReading.clamp(cabinet.typicalPower, 0...c.cabinet.maxPower, 0)
        if let content = c.content, content.isEmpty { c.content = nil }
        return c
    }

    public var cabinetCount: Int { columns * rows }

    /// True when the columns are angled (``curveAngle`` not 0).
    public var isCurved: Bool { abs(curveAngle) > 1e-9 }

    /// The kind of content, from the file's extension; nil without content.
    public var contentKind: LEDContentKind? { content.map(LEDContentKind.init(fileName:)) }
}

/// What an LED wall shows.
public enum LEDContentKind: String, Sendable, Hashable {
    case image, video

    /// Video for common movie extensions (mov, mp4, m4v), image otherwise.
    public init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        self = ["mov", "mp4", "m4v", "avi", "mkv", "hevc"].contains(ext) ? .video : .image
    }
}

// MARK: - Cabinets

/// The cabinets an LED wall can be built from: catalog LED panels (single cabinets, not the
/// assembled screens) and two generic cabinets.
public enum LEDCabinets {
    public static let generic500x500ID = "generic-led-cabinet-500x500"
    public static let generic500x1000ID = "generic-led-cabinet-500x1000"
    public static let genericIDs: Set<String> = [generic500x500ID, generic500x1000ID]

    /// Typical power as a share of maximum when the catalog gives only one figure (an estimate:
    /// video content averages about a third of full white).
    public static let typicalPowerRatio = 1.0 / 3.0
    /// Pitch used when a catalog panel's specs do not state one, millimetres.
    public static let defaultPitch = 3.9

    public static let generic500x500 = LEDWallParameters.Cabinet(id: generic500x500ID, width: 0.5, height: 0.5, depth: 0.08,
                                                                 pitch: 3.9, weight: 8, maxPower: 200)
    public static let generic500x1000 = LEDWallParameters.Cabinet(id: generic500x1000ID, width: 0.5, height: 1, depth: 0.08,
                                                                  pitch: 3.9, weight: 13, maxPower: 400)
    public static let generics = [generic500x500, generic500x1000]

    /// Catalog LED panels that are single cabinets (no side over 1.5 m; the "Generic" assembled
    /// screens are whole walls).
    public static func catalogPanels(in catalog: ProductCatalog = .bundled) -> [CatalogProduct] {
        catalog.products.filter { $0.shape == .ledPanel && $0.width <= 1.5 && $0.height <= 1.5 && $0.brand != "Generic" }
    }

    /// The pixel pitch written in a product's specs ("Pitch 2.84 mm"), millimetres.
    public static func pitch(of product: CatalogProduct) -> Double? {
        guard product.specs.localizedCaseInsensitiveContains("pitch") else { return nil }
        return ParameterReading.number(in: product.specs, before: "mm")
    }

    /// A catalog panel as a cabinet (pitch from its specs, else ``defaultPitch``).
    public static func cabinet(_ product: CatalogProduct) -> LEDWallParameters.Cabinet {
        LEDWallParameters.Cabinet(id: product.id, width: product.width, height: product.height, depth: product.depth,
                                  pitch: pitch(of: product) ?? defaultPitch, weight: product.weight, maxPower: Double(product.power))
    }

    /// The cabinet with this ID: a generic one, else a catalog panel.
    public static func cabinet(id: String, catalog: ProductCatalog = .bundled) -> LEDWallParameters.Cabinet? {
        if let g = generics.first(where: { $0.id == id }) { return g }
        return catalog.product(id: id).map(cabinet)
    }

    /// Every cabinet on offer: the generic ones, then the catalog panels.
    public static func all(in catalog: ProductCatalog = .bundled) -> [LEDWallParameters.Cabinet] {
        generics + catalogPanels(in: catalog).map(cabinet)
    }
}

// MARK: - Storage in a parametric object

extension LEDWallParameters {
    public enum Key {
        public static let cabinet = "ledwall.cabinet"
        public static let cabinetWidth = "ledwall.cabinetWidth"
        public static let cabinetHeight = "ledwall.cabinetHeight"
        public static let cabinetDepth = "ledwall.cabinetDepth"
        public static let pitch = "ledwall.pitch"
        public static let cabinetWeight = "ledwall.cabinetWeight"
        public static let maxPower = "ledwall.maxPower"
        public static let typicalPower = "ledwall.typicalPower"
        public static let columns = "ledwall.columns"
        public static let rows = "ledwall.rows"
        public static let curve = "ledwall.curve"
        public static let mounting = "ledwall.mounting"
        public static let bottom = "ledwall.bottom"
        public static let content = "ledwall.content"
        public static let all: [String] = [cabinet, cabinetWidth, cabinetHeight, cabinetDepth, pitch, cabinetWeight, maxPower,
                                           typicalPower, columns, rows, curve, mounting, bottom, content]
    }

    /// True for a wall made by this card's tool (a video screen with a `ledwall.cabinet` parameter).
    public static func isParametricWall(_ p: ParametricObject) -> Bool {
        p.typeID == .videoScreen && p.parameters[Key.cabinet]?.stringValue != nil
    }

    /// Reads a parametric wall's parameters; nil when `p` is not one. Missing cabinet figures come
    /// from the catalog (or the generic cabinets); everything is brought into range.
    public init?(_ p: ParametricObject, catalog: ProductCatalog = .bundled) {
        guard Self.isParametricWall(p), let id = p.parameters[Key.cabinet]?.stringValue else { return nil }
        let v = p.parameters
        let known = LEDCabinets.cabinet(id: id, catalog: catalog) ?? LEDCabinets.generic500x500
        func n(_ key: String) -> Double? { ParameterReading.number(v, key) }
        let maxPower = n(Key.maxPower) ?? known.maxPower
        let cabinet = Cabinet(id: id, width: n(Key.cabinetWidth) ?? known.width, height: n(Key.cabinetHeight) ?? known.height,
                              depth: n(Key.cabinetDepth) ?? known.depth, pitch: n(Key.pitch) ?? known.pitch,
                              weight: n(Key.cabinetWeight) ?? known.weight, maxPower: maxPower,
                              typicalPower: n(Key.typicalPower) ?? (n(Key.maxPower) == nil ? known.typicalPower : nil))
        let d = LEDWallParameters()
        self.init(cabinet: cabinet, columns: v[Key.columns]?.intValue ?? d.columns, rows: v[Key.rows]?.intValue ?? d.rows,
                  curveAngle: n(Key.curve) ?? 0, mounting: v[Key.mounting]?.stringValue.flatMap(Mounting.init) ?? d.mounting,
                  bottomHeight: n(Key.bottom) ?? d.bottomHeight, content: v[Key.content]?.stringValue)
        self = clamped
    }

    /// The parameters to store, keyed as ``init(_:catalog:)`` reads them.
    public var parameterValues: [String: PropertyValue] {
        let c = clamped
        let layout = LEDWallLayout(c)
        let c0 = c.cabinet
        var v: [String: PropertyValue] = [
            "width": .length(layout.overallWidth), "depth": .length(layout.overallDepth), "height": .length(layout.topHeight),
            "quantity": .int(c.cabinetCount), "hung": .bool(c.mounting == .flown),
            Key.cabinet: .string(c0.id), Key.cabinetWidth: .length(c0.width), Key.cabinetHeight: .length(c0.height),
            Key.cabinetDepth: .length(c0.depth), Key.pitch: .double(c0.pitch), Key.cabinetWeight: .double(c0.weight),
            Key.maxPower: .double(c0.maxPower), Key.typicalPower: .double(c0.typicalPower),
            Key.columns: .int(c.columns), Key.rows: .int(c.rows), Key.curve: .angle(c.curveAngle),
            Key.mounting: .string(c.mounting.rawValue), Key.bottom: .length(c.bottomHeight),
        ]
        if let content = c.content { v[Key.content] = .string(content) }
        return v
    }

    /// `parameters` with this wall's values written in: every `ledwall.*` key and the generic size,
    /// `quantity` and `hung` keys are replaced; other keys are kept.
    public func applied(to parameters: [String: PropertyValue]) -> [String: PropertyValue] {
        var out = parameters
        for key in Key.all + ["width", "depth", "height", "quantity", "hung"] { out[key] = nil }
        out.merge(parameterValues) { _, new in new }
        return out
    }

    /// The parametric object for this wall (a catalog cabinet is its catalog product).
    public var parametricObject: ParametricObject {
        ParametricObject(typeID: .videoScreen, parameters: parameterValues,
                         catalogProductID: cabinet.isCatalogProduct ? cabinet.id : nil)
    }

    /// A wall node at `position` (model space).
    public func makeNode(name: String, position: SIMD3<Double> = .zero, layerID: LayerID? = nil,
                         classID: ClassID = StageClass.noneID) -> StageNode {
        StageNode(name: name, kind: .parametric(parametricObject), transform: StageTransform(translation: position),
                  layerID: layerID, classID: classID)
    }

    /// Parameters for turning an older screen (a catalog panel or an assembled screen) into a wall
    /// of about the same size: a single panel product becomes a 1 × 1 wall of that cabinet (times
    /// its `quantity` across); an assembled screen becomes a grid of generic 500 × 500 cabinets.
    public init(converting p: ParametricObject, catalog: ProductCatalog = .bundled) {
        let product = p.catalogProductID.flatMap { catalog.product(id: $0) }
        func length(_ key: String) -> Double? { p.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        let hung = p.parameters["hung"]?.boolValue ?? false
        if let product, LEDCabinets.catalogPanels(in: catalog).contains(where: { $0.id == product.id }) {
            let quantity = max(1, p.parameters["quantity"]?.intValue ?? 1)
            self.init(cabinet: LEDCabinets.cabinet(product), columns: quantity, rows: 1, mounting: hung ? .flown : .groundStacked,
                      bottomHeight: hung ? 3 : 0)
        } else {
            let width = length("width") ?? product?.width ?? 3
            let height = length("height") ?? product?.height ?? 2
            let cabinet = LEDCabinets.generic500x500
            self.init(cabinet: cabinet, columns: max(1, Int((width / cabinet.width).rounded())),
                      rows: max(1, Int((height / cabinet.height).rounded())), mounting: hung ? .flown : .groundStacked,
                      bottomHeight: 0)
        }
        self = clamped
    }

    /// True for an older screen that can become a parametric wall (an LED panel or an assembled
    /// LED screen; projection screens stay as they are).
    public static func canConvert(_ p: ParametricObject, catalog: ProductCatalog = .bundled) -> Bool {
        guard p.typeID == .videoScreen, p.importedGeometry.isEmpty, !isParametricWall(p) else { return false }
        guard let id = p.catalogProductID else { return true }
        return catalog.product(id: id)?.shape != .projectionScreen
    }
}

// MARK: - Command

extension SetNodeValuesCommand where Value == ParametricObject {
    /// Sets the LED wall parameters of video-screen nodes. An older screen becomes a parametric
    /// wall; the node's catalog product becomes the wall's cabinet (nil for a generic cabinet).
    /// One undo step that coalesces with the next wall edit, like ``setDeck(_:of:in:actionName:)``.
    /// Nodes that are not video screens are left out.
    public static func setLEDWall(_ wall: LEDWallParameters, of ids: some Sequence<NodeID>, in document: StageDocument,
                                  actionName: String = "Edit LED Wall") -> Self {
        var values: [NodeID: ParametricObject] = [:]
        for id in ids {
            guard var p = document.node(id)?.kind.parametric, p.typeID == .videoScreen, p.importedGeometry.isEmpty else { continue }
            p.parameters = wall.applied(to: p.parameters)
            p.catalogProductID = wall.cabinet.isCatalogProduct ? wall.cabinet.id : nil
            values[id] = p
        }
        return Self(.parametricObject, values: values, actionName: actionName)
    }
}
