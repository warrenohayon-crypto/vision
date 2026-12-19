import Foundation

/// The parameters of a parametric line array (card D1-02): a hang of catalog line-array boxes
/// under a rigging frame, the splay angle between neighbouring boxes, the frame's trim height and
/// site angle, and a simple coverage preview.
///
/// A line array is a `.parametric` node of type ``ParametricTypeID/product`` whose
/// `catalogProductID` is the box and whose `quantity` is the box count (so the equipment list and
/// the totals count boxes as they did for older hangs). Its other values live in `parameters`
/// under `linearray.*` keys, with the generic `width`, `depth` and `height` keys (overall size) and
/// `hung` (always true). The box's and frame's figures are stored with the array. Older hangs (a
/// line-array box with a `quantity`) have no `linearray.box` key and keep their simple model.
///
/// Local frame (model space, metres, Z up): the array is centred on X, its boxes' fronts face −Y
/// (the audience); the frame's pick points are ``trimHeight`` above the node's origin (the floor
/// under the array). Angles are degrees, positive tilting the front downwards.
///
/// The coverage preview is a **visual approximation**: each box's nominal vertical dispersion
/// drawn as a fan to a listening plane. It is not an acoustic prediction.
public struct LineArrayParameters: Sendable, Hashable {

    public struct Box: Sendable, Hashable, Identifiable {
        /// Catalog product ID.
        public var id: String
        /// Metres (width across, height of one box, depth front to back).
        public var width: Double
        public var height: Double
        public var depth: Double
        /// Kilograms.
        public var weight: Double
        /// Watts (0 for passive boxes powered from amplifier racks).
        public var power: Double
        /// Nominal vertical dispersion of one box, degrees (an editable estimate; the catalog has
        /// no figure).
        public var verticalDispersion: Double

        public init(id: String, width: Double, height: Double, depth: Double, weight: Double, power: Double = 0,
                    verticalDispersion: Double = LineArrayCatalog.defaultVerticalDispersion) {
            self.id = id; self.width = width; self.height = height; self.depth = depth; self.weight = weight
            self.power = power; self.verticalDispersion = verticalDispersion
        }
    }

    /// The rigging frame (bumper) the boxes hang from.
    public struct Frame: Sendable, Hashable, Identifiable {
        /// Catalog product ID.
        public var id: String
        public var width: Double
        public var height: Double
        public var depth: Double
        public var weight: Double

        public init(id: String, width: Double, height: Double, depth: Double, weight: Double) {
            self.id = id; self.width = width; self.height = height; self.depth = depth; self.weight = weight
        }
    }

    // MARK: Limits

    public static let countRange: ClosedRange<Int> = 1...32
    public static let splayRange: ClosedRange<Double> = 0...15
    public static let siteRange: ClosedRange<Double> = -30...30
    public static let trimRange: ClosedRange<Double> = 0.5...40
    public static let listenerRange: ClosedRange<Double> = -10...20
    public static let distanceRange: ClosedRange<Double> = 5...300
    public static let dispersionRange: ClosedRange<Double> = 1...60

    // MARK: Values

    public var box: Box
    public var count: Int
    /// Nil hangs the boxes straight from their own top rigging.
    public var frame: Frame?
    /// One angle per box, degrees: `splays[0]` between the frame and the top box, `splays[i]`
    /// between box `i − 1` and box `i`. Always ``count`` values once clamped.
    public var splays: [Double]
    /// Height of the frame's pick points above the node's origin, metres.
    public var trimHeight: Double
    /// Frame tilt, degrees (positive tilts the front down).
    public var siteAngle: Double
    /// Height of the listening plane (ears) above the node's origin, metres.
    public var listenerHeight: Double
    /// Fans stop at this horizontal distance from the array, metres.
    public var coverageDistance: Double
    public var showsCoverage: Bool

    public init(box: Box = LineArrayCatalog.fallbackBox, count: Int = 8, frame: Frame? = LineArrayCatalog.genericFrame,
                splays: [Double]? = nil, trimHeight: Double = 9, siteAngle: Double = 0, listenerHeight: Double = 1.2,
                coverageDistance: Double = 60, showsCoverage: Bool = true) {
        self.box = box; self.count = count; self.frame = frame
        self.splays = splays ?? LineArrayParameters.defaultSplays(count: count)
        self.trimHeight = trimHeight; self.siteAngle = siteAngle; self.listenerHeight = listenerHeight
        self.coverageDistance = coverageDistance; self.showsCoverage = showsCoverage
    }

    /// A J-shaped default: 0° under the frame, then opening up towards the bottom (1° … 6°).
    public static func defaultSplays(count: Int) -> [Double] {
        (0..<max(count, 0)).map { i in i == 0 ? 0 : min(6, (Double(i) * 6 / Double(max(count - 1, 1))).rounded()) }
    }

    /// The same values brought into range; ``splays`` gets exactly ``count`` values (missing ones
    /// repeat the last angle).
    public var clamped: LineArrayParameters {
        var c = self
        c.count = min(max(count, Self.countRange.lowerBound), Self.countRange.upperBound)
        var s = splays.prefix(c.count).map { ParameterReading.clamp($0, Self.splayRange, 0) }
        while s.count < c.count { s.append(s.last ?? 0) }
        c.splays = s
        c.trimHeight = ParameterReading.clamp(trimHeight, Self.trimRange, 9)
        c.siteAngle = ParameterReading.clamp(siteAngle, Self.siteRange, 0)
        c.listenerHeight = ParameterReading.clamp(listenerHeight, Self.listenerRange, 1.2)
        c.coverageDistance = ParameterReading.clamp(coverageDistance, Self.distanceRange, 60)
        c.box.width = ParameterReading.clamp(box.width, 0.1...3, 1)
        c.box.height = ParameterReading.clamp(box.height, 0.05...2, 0.35)
        c.box.depth = ParameterReading.clamp(box.depth, 0.1...2, 0.5)
        c.box.weight = ParameterReading.clamp(box.weight, 0...1000, 0)
        c.box.power = ParameterReading.clamp(box.power, 0...20_000, 0)
        c.box.verticalDispersion = ParameterReading.clamp(box.verticalDispersion, Self.dispersionRange, 10)
        if var f = c.frame {
            f.width = ParameterReading.clamp(f.width, 0.1...3, 1.2)
            f.height = ParameterReading.clamp(f.height, 0.02...1, 0.15)
            f.depth = ParameterReading.clamp(f.depth, 0.1...3, 0.6)
            f.weight = ParameterReading.clamp(f.weight, 0...1000, 0)
            c.frame = f
        }
        return c
    }

    /// The tilt of box `i` (degrees, positive front down): the site angle plus the splays down to it.
    public func tilt(ofBox i: Int) -> Double {
        siteAngle + splays.prefix(i + 1).reduce(0, +)
    }

    /// Sum of the splays (the angle between the top and the bottom box's fronts plus the top splay).
    public var totalSplay: Double { splays.reduce(0, +) }
}

// MARK: - Catalog

/// The catalog's line-array boxes and rigging frames.
public enum LineArrayCatalog {
    /// Nominal vertical dispersion used for every box (degrees): an estimate, editable per array.
    public static let defaultVerticalDispersion = 10.0
    public static let genericFrameID = "generique-bumper-line-array"

    /// Used when the catalog has no boxes at all (tests with a custom catalog).
    public static let fallbackBox = LineArrayParameters.Box(id: "l-acoustics-k2", width: 1.34, height: 0.35, depth: 0.5, weight: 56)
    public static let genericFrame = LineArrayParameters.Frame(id: genericFrameID, width: 1.2, height: 0.15, depth: 0.6, weight: 35)

    /// Line-array boxes (shape `lineArrayBox`), in catalog order.
    public static func boxes(in catalog: ProductCatalog = .bundled) -> [CatalogProduct] {
        catalog.products.filter { $0.shape == .lineArrayBox }
    }

    /// Rigging frames (shape `bumper`).
    public static func frames(in catalog: ProductCatalog = .bundled) -> [CatalogProduct] {
        catalog.products.filter { $0.shape == .bumper }
    }

    public static func box(_ product: CatalogProduct) -> LineArrayParameters.Box {
        LineArrayParameters.Box(id: product.id, width: product.width, height: product.height, depth: product.depth,
                                weight: product.weight, power: Double(product.power))
    }

    public static func frame(_ product: CatalogProduct) -> LineArrayParameters.Frame {
        LineArrayParameters.Frame(id: product.id, width: product.width, height: product.height, depth: product.depth,
                                  weight: product.weight)
    }

    public static func box(id: String, catalog: ProductCatalog = .bundled) -> LineArrayParameters.Box? {
        catalog.product(id: id).flatMap { $0.shape == .lineArrayBox ? box($0) : nil }
    }

    public static func frame(id: String, catalog: ProductCatalog = .bundled) -> LineArrayParameters.Frame? {
        catalog.product(id: id).flatMap { $0.shape == .bumper ? frame($0) : nil }
    }

    /// The frame that goes with a box: the box brand's frame whose spec names the box's model
    /// family (K2 → "K2 flying frame"), else any frame of the brand, else the generic frame.
    public static func defaultFrame(for box: LineArrayParameters.Box, catalog: ProductCatalog = .bundled) -> LineArrayParameters.Frame {
        let frames = frames(in: catalog)
        guard let product = catalog.product(id: box.id) else { return frames.first { $0.id == genericFrameID }.map(frame) ?? genericFrame }
        let family = product.model.split(separator: " ").first.map(String.init) ?? product.model
        let brand = frames.filter { $0.brand == product.brand }
        if let match = brand.first(where: { $0.specs.localizedCaseInsensitiveContains(family) || $0.model.localizedCaseInsensitiveContains(family) }) {
            return frame(match)
        }
        if let any = brand.first { return frame(any) }
        return frames.first { $0.id == genericFrameID }.map(frame) ?? genericFrame
    }

    /// The default box: L-Acoustics K2 when the catalog has it, else the first box.
    public static func defaultBox(catalog: ProductCatalog = .bundled) -> LineArrayParameters.Box {
        box(id: "l-acoustics-k2", catalog: catalog) ?? boxes(in: catalog).first.map(box) ?? fallbackBox
    }
}

// MARK: - Storage in a parametric object

extension LineArrayParameters {
    public enum Key {
        public static let box = "linearray.box"
        public static let boxWidth = "linearray.boxWidth"
        public static let boxHeight = "linearray.boxHeight"
        public static let boxDepth = "linearray.boxDepth"
        public static let boxWeight = "linearray.boxWeight"
        public static let boxPower = "linearray.boxPower"
        public static let dispersion = "linearray.dispersion"
        public static let frame = "linearray.frame"
        public static let frameWidth = "linearray.frameWidth"
        public static let frameHeight = "linearray.frameHeight"
        public static let frameDepth = "linearray.frameDepth"
        public static let frameWeight = "linearray.frameWeight"
        public static let splays = "linearray.splays"
        public static let trim = "linearray.trim"
        public static let site = "linearray.site"
        public static let listener = "linearray.listener"
        public static let distance = "linearray.distance"
        public static let coverage = "linearray.coverage"
        public static let all: [String] = [box, boxWidth, boxHeight, boxDepth, boxWeight, boxPower, dispersion, frame, frameWidth,
                                           frameHeight, frameDepth, frameWeight, splays, trim, site, listener, distance, coverage]
    }

    /// True for an array made by this card's tool (a product with a `linearray.box` parameter).
    public static func isParametricArray(_ p: ParametricObject) -> Bool {
        p.typeID == .product && p.parameters[Key.box]?.stringValue != nil
    }

    /// Reads a parametric array's parameters; nil when `p` is not one.
    public init?(_ p: ParametricObject, catalog: ProductCatalog = .bundled) {
        guard Self.isParametricArray(p), let boxID = p.parameters[Key.box]?.stringValue else { return nil }
        let v = p.parameters
        func n(_ key: String) -> Double? { ParameterReading.number(v, key) }
        let known = LineArrayCatalog.box(id: boxID, catalog: catalog) ?? LineArrayCatalog.fallbackBox
        let box = Box(id: boxID, width: n(Key.boxWidth) ?? known.width, height: n(Key.boxHeight) ?? known.height,
                      depth: n(Key.boxDepth) ?? known.depth, weight: n(Key.boxWeight) ?? known.weight,
                      power: n(Key.boxPower) ?? known.power, verticalDispersion: n(Key.dispersion) ?? known.verticalDispersion)
        var frame: Frame?
        if let frameID = v[Key.frame]?.stringValue, !frameID.isEmpty {
            let k = LineArrayCatalog.frame(id: frameID, catalog: catalog) ?? LineArrayCatalog.genericFrame
            frame = Frame(id: frameID, width: n(Key.frameWidth) ?? k.width, height: n(Key.frameHeight) ?? k.height,
                          depth: n(Key.frameDepth) ?? k.depth, weight: n(Key.frameWeight) ?? k.weight)
        }
        let count = p.parameters["quantity"]?.intValue ?? 8
        var splays: [Double]?
        if case .array(let a)? = v[Key.splays] { splays = a.map { $0.doubleValue ?? 0 } }
        let d = LineArrayParameters()
        self.init(box: box, count: count, frame: frame, splays: splays ?? Self.defaultSplays(count: count),
                  trimHeight: n(Key.trim) ?? d.trimHeight, siteAngle: n(Key.site) ?? 0,
                  listenerHeight: n(Key.listener) ?? d.listenerHeight, coverageDistance: n(Key.distance) ?? d.coverageDistance,
                  showsCoverage: v[Key.coverage]?.boolValue ?? true)
        self = clamped
    }

    public var parameterValues: [String: PropertyValue] {
        let c = clamped
        let layout = LineArrayLayout(c)
        let b = c.box
        var v: [String: PropertyValue] = [
            "width": .length(layout.overallWidth), "depth": .length(layout.overallDepth), "height": .length(c.trimHeight),
            "quantity": .int(c.count), "hung": .bool(true),
            Key.box: .string(b.id), Key.boxWidth: .length(b.width), Key.boxHeight: .length(b.height), Key.boxDepth: .length(b.depth),
            Key.boxWeight: .double(b.weight), Key.boxPower: .double(b.power), Key.dispersion: .angle(b.verticalDispersion),
            Key.frame: .string(c.frame?.id ?? ""), Key.splays: .array(c.splays.map { .angle($0) }),
            Key.trim: .length(c.trimHeight), Key.site: .angle(c.siteAngle), Key.listener: .length(c.listenerHeight),
            Key.distance: .length(c.coverageDistance), Key.coverage: .bool(c.showsCoverage),
        ]
        if let f = c.frame {
            v[Key.frameWidth] = .length(f.width); v[Key.frameHeight] = .length(f.height)
            v[Key.frameDepth] = .length(f.depth); v[Key.frameWeight] = .double(f.weight)
        }
        return v
    }

    public func applied(to parameters: [String: PropertyValue]) -> [String: PropertyValue] {
        var out = parameters
        for key in Key.all + ["width", "depth", "height", "quantity", "hung"] { out[key] = nil }
        out.merge(parameterValues) { _, new in new }
        return out
    }

    /// The parametric object for this array (the box is its catalog product).
    public var parametricObject: ParametricObject {
        ParametricObject(typeID: .product, parameters: parameterValues, catalogProductID: box.id)
    }

    public func makeNode(name: String, position: SIMD3<Double> = .zero, layerID: LayerID? = nil,
                         classID: ClassID = StageClass.noneID) -> StageNode {
        StageNode(name: name, kind: .parametric(parametricObject), transform: StageTransform(translation: position),
                  layerID: layerID, classID: classID)
    }

    /// True for an older hang (a line-array box product, with or without a `quantity`) that can
    /// become a parametric array.
    public static func canConvert(_ p: ParametricObject, catalog: ProductCatalog = .bundled) -> Bool {
        guard p.importedGeometry.isEmpty, !isParametricArray(p), let id = p.catalogProductID else { return false }
        return LineArrayCatalog.box(id: id, catalog: catalog) != nil
    }

    /// Parameters for turning an older hang into an array of the same box and count, with the
    /// box's default frame. Its trim height is `trimHeight` (the node's height above the floor
    /// is kept by the caller as a transform).
    public init(converting p: ParametricObject, trimHeight: Double = 9, catalog: ProductCatalog = .bundled) {
        let box = p.catalogProductID.flatMap { LineArrayCatalog.box(id: $0, catalog: catalog) } ?? LineArrayCatalog.defaultBox(catalog: catalog)
        let count = max(1, p.parameters["quantity"]?.intValue ?? 1)
        self.init(box: box, count: count, frame: LineArrayCatalog.defaultFrame(for: box, catalog: catalog), trimHeight: trimHeight)
        self = clamped
    }
}

// MARK: - Command

extension SetNodeValuesCommand where Value == ParametricObject {
    /// Sets the line array parameters of product nodes (an older hang becomes a parametric array;
    /// the box becomes the node's catalog product). One undo step that coalesces with the next
    /// array edit, like ``setDeck(_:of:in:actionName:)``.
    public static func setLineArray(_ array: LineArrayParameters, of ids: some Sequence<NodeID>, in document: StageDocument,
                                    actionName: String = "Edit Line Array") -> Self {
        var values: [NodeID: ParametricObject] = [:]
        for id in ids {
            guard var p = document.node(id)?.kind.parametric, p.typeID == .product, p.importedGeometry.isEmpty else { continue }
            p.parameters = array.applied(to: p.parameters)
            p.catalogProductID = array.box.id
            values[id] = p
        }
        return Self(.parametricObject, values: values, actionName: actionName)
    }
}
