import Foundation

/// The parameters of a parametric stage deck (card D1-01): an overall size built from standard
/// platforms, a height (level, raked, or one height per corner), legs, skirts, handrails, stair
/// attachment points and a top surface.
///
/// A deck is a `.parametric` node of type ``ParametricTypeID/deck``. These values live in its
/// open-ended `parameters` dictionary under `deck.*` keys, next to the generic `width`, `depth`
/// and `height` keys (overall size and highest top, so box fallbacks are the right size), so the
/// `.vstage` format does not change. Older decks (a single catalog platform, an assembled stage,
/// the demo rig's deck) have no `deck.platform` key and keep their simple model:
/// ``isParametricDeck(_:)`` tells them apart.
///
/// Local frame (model space, metres, Z up): the deck is centred on X and Y with its base on
/// z = 0. The front edge (audience side) is at −Y, the back edge at +Y; left is −X and right +X
/// as seen from the audience.
public struct DeckParameters: Sendable, Hashable {

    // MARK: Types

    /// A standard platform size. The raw value is the persisted key.
    public enum PlatformSize: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        case m2x1 = "2x1"
        case m2x05 = "2x0.5"
        case m1x1 = "1x1"
        case m1x05 = "1x0.5"
        case ft8x4 = "8x4ft"
        case ft8x2 = "8x2ft"
        case ft4x4 = "4x4ft"

        public var id: String { rawValue }

        /// Long side, metres.
        public var long: Double {
            switch self {
            case .m2x1, .m2x05: 2
            case .m1x1, .m1x05: 1
            case .ft8x4, .ft8x2: 2.44
            case .ft4x4: 1.22
            }
        }

        /// Short side, metres.
        public var short: Double {
            switch self {
            case .m2x1, .m1x1: 1
            case .m2x05, .m1x05: 0.5
            case .ft8x4, .ft4x4: 1.22
            case .ft8x2: 0.61
            }
        }

        public var isImperial: Bool { self == .ft8x4 || self == .ft8x2 || self == .ft4x4 }

        /// The sizes of the same family (metric or imperial).
        public var family: [PlatformSize] { Self.allCases.filter { $0.isImperial == isImperial } }

        /// Display label, e.g. "2 × 1 m" or "8′ × 4′" (language-neutral).
        public var label: String {
            switch self {
            case .m2x1: "2 × 1 m"
            case .m2x05: "2 × 0.5 m"
            case .m1x1: "1 × 1 m"
            case .m1x05: "1 × 0.5 m"
            case .ft8x4: "8′ × 4′"
            case .ft8x2: "8′ × 2′"
            case .ft4x4: "4′ × 4′"
            }
        }

        /// The standard size with these sides (either way round), within 5 mm.
        public static func matching(_ a: Double, _ b: Double, imperial: Bool) -> PlatformSize? {
            let (l, s) = (max(a, b), min(a, b))
            return allCases.first { $0.isImperial == imperial && abs($0.long - l) < 0.005 && abs($0.short - s) < 0.005 }
        }
    }

    /// Which way the platforms' long side runs.
    public enum Orientation: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        /// Long side along X (the deck's width).
        case alongWidth
        /// Long side along Y (the deck's depth).
        case alongDepth
        public var id: String { rawValue }
    }

    /// An edge of the deck, seen from the audience.
    public enum Edge: String, Sendable, Hashable, Codable, CaseIterable, Identifiable, Comparable {
        case front, back, left, right
        public var id: String { rawValue }
        public static func < (a: Edge, b: Edge) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
        /// The edge on the other side.
        public var opposite: Edge {
            switch self { case .front: .back; case .back: .front; case .left: .right; case .right: .left }
        }
    }

    /// How the top's height is given.
    public enum HeightMode: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        /// Flat at ``DeckParameters/height``.
        case level
        /// ``DeckParameters/height`` at the low edge, rising by ``DeckParameters/rakeAngle`` towards
        /// ``DeckParameters/rakeHighEdge``.
        case rake
        /// One height per corner (``DeckParameters/cornerHeights``), interpolated in between.
        case corners
        public var id: String { rawValue }
    }

    public enum LegType: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        /// Fixed round tube legs (Ø 48 mm).
        case round
        /// Fixed square legs (60 mm).
        case square
        /// Telescopic legs with a screw jack, for raked or uneven floors.
        case telescopic
        /// Scaffold tube on a base plate.
        case scaffold
        public var id: String { rawValue }
    }

    public enum TopMaterial: String, Sendable, Hashable, Codable, CaseIterable, Identifiable {
        case blackMatte, greyAntiSlip, birchPlywood, blackDance, whiteDance
        public var id: String { rawValue }

        /// Linear colour.
        public var color: StageColor {
            switch self {
            case .blackMatte: StageColor(red: 0.008, green: 0.008, blue: 0.008)
            case .greyAntiSlip: StageColor(red: 0.06, green: 0.06, blue: 0.065)
            case .birchPlywood: StageColor(red: 0.42, green: 0.27, blue: 0.13)
            case .blackDance: StageColor(red: 0.004, green: 0.004, blue: 0.004)
            case .whiteDance: StageColor(red: 0.75, green: 0.75, blue: 0.75)
            }
        }

        public var roughness: Double {
            switch self {
            case .blackMatte: 0.9
            case .greyAntiSlip: 0.95
            case .birchPlywood: 0.6
            case .blackDance, .whiteDance: 0.35
            }
        }
    }

    /// Heights of the four corners, metres (top surface above the floor).
    public struct CornerHeights: Sendable, Hashable {
        public var frontLeft: Double
        public var frontRight: Double
        public var backLeft: Double
        public var backRight: Double

        public init(frontLeft: Double, frontRight: Double, backLeft: Double, backRight: Double) {
            self.frontLeft = frontLeft; self.frontRight = frontRight; self.backLeft = backLeft; self.backRight = backRight
        }

        public init(all h: Double) { self.init(frontLeft: h, frontRight: h, backLeft: h, backRight: h) }

        /// Front left, front right, back left, back right.
        public var values: [Double] { [frontLeft, frontRight, backLeft, backRight] }
    }

    /// Where a stair meets the deck: on an edge, its centre `offset` metres from the edge's middle
    /// (towards +X on the front and back edges, towards +Y on the left and right edges).
    public struct StairAttachment: Sendable, Hashable {
        public var edge: Edge
        public var offset: Double
        public var width: Double

        public init(edge: Edge = .front, offset: Double = 0, width: Double = 1) {
            self.edge = edge; self.offset = offset; self.width = width
        }
    }

    // MARK: Limits

    public static let sizeRange: ClosedRange<Double> = 0.25...60
    public static let heightRange: ClosedRange<Double> = 0...6
    public static let rakeRange: ClosedRange<Double> = 0...15
    public static let railHeightRange: ClosedRange<Double> = 0.5...1.5
    /// Thickness of a platform (frame and top), metres.
    public static let platformThickness = 0.1
    /// Thickness of the top sheet inside ``platformThickness``.
    public static let topSheetThickness = 0.02

    // MARK: Values

    /// Overall width (X) and depth (Y), metres.
    public var width: Double
    public var depth: Double
    public var platform: PlatformSize
    public var orientation: Orientation
    public var heightMode: HeightMode
    /// Level: the top's height. Rake: the height at the low edge. Metres.
    public var height: Double
    /// Degrees, rising towards ``rakeHighEdge``.
    public var rakeAngle: Double
    public var rakeHighEdge: Edge
    public var cornerHeights: CornerHeights
    public var legType: LegType
    public var skirtEdges: Set<Edge>
    /// Linear colour.
    public var skirtColor: StageColor
    public var railEdges: Set<Edge>
    /// Above the top surface, metres.
    public var railHeight: Double
    public var stairs: [StairAttachment]
    public var topMaterial: TopMaterial
    /// The catalog brand of the platform system (e.g. "Litedeck"), used for weights and the load
    /// rating; nil = generic (any brand's figures).
    public var system: String?

    public init(width: Double = 4, depth: Double = 2, platform: PlatformSize = .m2x1, orientation: Orientation = .alongWidth,
                heightMode: HeightMode = .level, height: Double = 0.6, rakeAngle: Double = 0, rakeHighEdge: Edge = .back,
                cornerHeights: CornerHeights? = nil, legType: LegType = .square, skirtEdges: Set<Edge> = [.front],
                skirtColor: StageColor = .black, railEdges: Set<Edge> = [], railHeight: Double = 1.1,
                stairs: [StairAttachment] = [], topMaterial: TopMaterial = .blackMatte, system: String? = nil) {
        self.width = width; self.depth = depth; self.platform = platform; self.orientation = orientation
        self.heightMode = heightMode; self.height = height; self.rakeAngle = rakeAngle; self.rakeHighEdge = rakeHighEdge
        self.cornerHeights = cornerHeights ?? CornerHeights(all: height)
        self.legType = legType; self.skirtEdges = skirtEdges; self.skirtColor = skirtColor
        self.railEdges = railEdges; self.railHeight = railHeight; self.stairs = stairs
        self.topMaterial = topMaterial; self.system = system
    }

    /// The same values brought into range (sizes, heights, angle, rail height, stair widths).
    public var clamped: DeckParameters {
        var c = self
        func clamp(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
        }
        c.width = clamp(width, Self.sizeRange, 4)
        c.depth = clamp(depth, Self.sizeRange, 2)
        c.height = clamp(height, Self.heightRange, 0.6)
        c.rakeAngle = clamp(rakeAngle, Self.rakeRange, 0)
        c.cornerHeights = CornerHeights(frontLeft: clamp(cornerHeights.frontLeft, Self.heightRange, c.height),
                                        frontRight: clamp(cornerHeights.frontRight, Self.heightRange, c.height),
                                        backLeft: clamp(cornerHeights.backLeft, Self.heightRange, c.height),
                                        backRight: clamp(cornerHeights.backRight, Self.heightRange, c.height))
        c.railHeight = clamp(railHeight, Self.railHeightRange, 1.1)
        c.stairs = stairs.map { s in
            var s = s
            s.width = clamp(s.width, 0.3...10, 1)
            s.offset = s.offset.isFinite ? s.offset : 0
            return s
        }
        return c
    }

    // MARK: Heights

    /// Height of the top surface at a point of the deck's local plan (metres), from the height mode.
    public func topHeight(x: Double, y: Double) -> Double {
        switch heightMode {
        case .level:
            return height
        case .rake:
            let slope = tan(rakeAngle * .pi / 180)
            let distance: Double = switch rakeHighEdge {
            case .back: y + depth / 2
            case .front: depth / 2 - y
            case .right: x + width / 2
            case .left: width / 2 - x
            }
            return height + slope * min(max(distance, 0), rakeHighEdge == .back || rakeHighEdge == .front ? depth : width)
        case .corners:
            let u = min(max((x + width / 2) / width, 0), 1)
            let v = min(max((y + depth / 2) / depth, 0), 1)
            let c = cornerHeights
            let front = c.frontLeft + (c.frontRight - c.frontLeft) * u
            let back = c.backLeft + (c.backRight - c.backLeft) * u
            return front + (back - front) * v
        }
    }

    /// The top's height at each corner (front left, front right, back left, back right).
    public var effectiveCornerHeights: CornerHeights {
        CornerHeights(frontLeft: topHeight(x: -width / 2, y: -depth / 2), frontRight: topHeight(x: width / 2, y: -depth / 2),
                      backLeft: topHeight(x: -width / 2, y: depth / 2), backRight: topHeight(x: width / 2, y: depth / 2))
    }

    /// The highest point of the top surface.
    public var maxHeight: Double { effectiveCornerHeights.values.max() ?? height }
    /// The lowest point of the top surface.
    public var minHeight: Double { effectiveCornerHeights.values.min() ?? height }

    /// True when the top is not flat.
    public var isRaked: Bool { maxHeight - minHeight > 0.0005 }
}

// MARK: - Storage in a parametric object

extension DeckParameters {
    /// Parameter keys. `width`, `depth` and `height` are the generic keys (overall size, highest top).
    public enum Key {
        public static let platform = "deck.platform"
        public static let orientation = "deck.orientation"
        public static let heightMode = "deck.heightMode"
        public static let baseHeight = "deck.baseHeight"
        public static let rakeAngle = "deck.rakeAngle"
        public static let rakeHighEdge = "deck.rakeHighEdge"
        public static let corners = "deck.corners"
        public static let legType = "deck.legType"
        public static let skirt = "deck.skirt"
        public static let skirtColor = "deck.skirtColor"
        public static let rails = "deck.rails"
        public static let railHeight = "deck.railHeight"
        public static let stairs = "deck.stairs"
        public static let top = "deck.top"
        public static let system = "deck.system"
        /// Every `deck.*` key.
        public static let all: [String] = [platform, orientation, heightMode, baseHeight, rakeAngle, rakeHighEdge, corners,
                                           legType, skirt, skirtColor, rails, railHeight, stairs, top, system]
    }

    /// True for a deck made by this card's tool (it has a `deck.platform` parameter).
    public static func isParametricDeck(_ p: ParametricObject) -> Bool {
        p.typeID == .deck && p.parameters[Key.platform] != nil
    }

    /// Reads a parametric deck's parameters; nil when `p` is not one (``isParametricDeck(_:)``).
    /// Missing or invalid values take their defaults, and everything is brought into range.
    public init?(_ p: ParametricObject) {
        guard Self.isParametricDeck(p) else { return nil }
        let v = p.parameters
        let d = DeckParameters()
        func length(_ key: String) -> Double? { v[key]?.doubleValue.flatMap { $0.isFinite ? $0 : nil } }
        func edges(_ key: String) -> Set<Edge> {
            guard case .array(let a)? = v[key] else { return [] }
            return Set(a.compactMap { $0.stringValue.flatMap(Edge.init(rawValue:)) })
        }
        let height = length(Key.baseHeight) ?? length("height") ?? d.height
        var corners = CornerHeights(all: height)
        if case .array(let a)? = v[Key.corners], a.count == 4 {
            let h = a.map { $0.doubleValue ?? height }
            corners = CornerHeights(frontLeft: h[0], frontRight: h[1], backLeft: h[2], backRight: h[3])
        }
        var stairs: [StairAttachment] = []
        if case .array(let a)? = v[Key.stairs] {
            for item in a {
                guard case .dictionary(let s) = item, let edge = s["edge"]?.stringValue.flatMap(Edge.init) else { continue }
                stairs.append(StairAttachment(edge: edge, offset: s["offset"]?.doubleValue ?? 0, width: s["width"]?.doubleValue ?? 1))
            }
        }
        var color = d.skirtColor
        if case .color(let c)? = v[Key.skirtColor] { color = c }
        self.init(width: length("width") ?? d.width, depth: length("depth") ?? d.depth,
                  platform: v[Key.platform]?.stringValue.flatMap(PlatformSize.init) ?? d.platform,
                  orientation: v[Key.orientation]?.stringValue.flatMap(Orientation.init) ?? d.orientation,
                  heightMode: v[Key.heightMode]?.stringValue.flatMap(HeightMode.init) ?? d.heightMode,
                  height: height, rakeAngle: length(Key.rakeAngle) ?? 0,
                  rakeHighEdge: v[Key.rakeHighEdge]?.stringValue.flatMap(Edge.init) ?? d.rakeHighEdge,
                  cornerHeights: corners, legType: v[Key.legType]?.stringValue.flatMap(LegType.init) ?? d.legType,
                  skirtEdges: v[Key.skirt] == nil ? d.skirtEdges : edges(Key.skirt), skirtColor: color,
                  railEdges: edges(Key.rails), railHeight: length(Key.railHeight) ?? d.railHeight, stairs: stairs,
                  topMaterial: v[Key.top]?.stringValue.flatMap(TopMaterial.init) ?? d.topMaterial,
                  system: v[Key.system]?.stringValue)
        self = clamped
    }

    /// The parameters to store, keyed as ``init(_:)`` reads them (equal decks give equal
    /// dictionaries).
    public var parameterValues: [String: PropertyValue] {
        let c = clamped
        var v: [String: PropertyValue] = [
            "width": .length(c.width), "depth": .length(c.depth), "height": .length(c.maxHeight),
            Key.platform: .string(c.platform.rawValue), Key.orientation: .string(c.orientation.rawValue),
            Key.heightMode: .string(c.heightMode.rawValue), Key.legType: .string(c.legType.rawValue),
            Key.skirt: .array(c.skirtEdges.sorted().map { .string($0.rawValue) }),
            Key.skirtColor: .color(c.skirtColor),
            Key.rails: .array(c.railEdges.sorted().map { .string($0.rawValue) }),
            Key.railHeight: .length(c.railHeight), Key.top: .string(c.topMaterial.rawValue),
        ]
        // Every mode's values are kept, so switching modes and back loses nothing.
        v[Key.baseHeight] = .length(c.height)
        v[Key.rakeAngle] = .angle(c.rakeAngle)
        v[Key.rakeHighEdge] = .string(c.rakeHighEdge.rawValue)
        v[Key.corners] = .array(c.cornerHeights.values.map { .length($0) })
        if !c.stairs.isEmpty {
            v[Key.stairs] = .array(c.stairs.map { .dictionary(["edge": .string($0.edge.rawValue), "offset": .length($0.offset),
                                                                "width": .length($0.width)]) })
        }
        if let system = c.system, !system.isEmpty { v[Key.system] = .string(system) }
        return v
    }

    /// `parameters` with this deck's values written in: every `deck.*` key and the generic size
    /// keys are replaced, other keys (record-like extras, `hung`) are kept.
    public func applied(to parameters: [String: PropertyValue]) -> [String: PropertyValue] {
        var out = parameters
        for key in Key.all + ["width", "depth", "height", "legs"] { out[key] = nil }
        out.merge(parameterValues) { _, new in new }
        return out
    }

    /// A deck node, base at `position` (model space).
    public func makeNode(name: String, position: SIMD3<Double> = .zero, layerID: LayerID? = nil,
                         classID: ClassID = StageClass.noneID) -> StageNode {
        StageNode(name: name, kind: .parametric(ParametricObject(typeID: .deck, parameters: parameterValues)),
                  transform: StageTransform(translation: position), layerID: layerID, classID: classID)
    }

    /// Parameters for turning an older deck (a catalog platform or an assembled stage) into a
    /// parametric deck of the same size and height: its `width`/`depth`/`height` parameters, else
    /// its catalog product's size, else 2 × 1 m at 0.4 m.
    public init(converting p: ParametricObject, catalog: ProductCatalog = .bundled) {
        let product = p.catalogProductID.flatMap { catalog.product(id: $0) }
        func length(_ key: String) -> Double? { p.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        let width = length("width") ?? product?.width ?? 2
        let depth = length("depth") ?? product?.depth ?? 1
        let height = length("height") ?? product?.height ?? 0.4
        func multiple(_ v: Double, of u: Double) -> Bool { abs(v / u - (v / u).rounded()) < 0.01 }
        let imperial = multiple(width, of: 1.22) && multiple(depth, of: 1.22) && !(multiple(width, of: 0.5) && multiple(depth, of: 0.5))
        var system: String?
        if let product, product.family == DeckCatalog.platformFamily { system = product.brand }
        self.init(width: width, depth: depth, platform: imperial ? .ft8x4 : .m2x1, height: height, system: system)
        self = clamped
    }
}

// MARK: - Commands

extension NodeProperty where Value == ParametricObject {
    /// The whole parametric object of a node. Throws for other kinds of node.
    public static var parametricObject: Self {
        Self(name: "parametricObject", get: { node in
            guard let p = node.kind.parametric else { throw CommandError.notParametric(node.id) }
            return p
        }, set: { node, value in
            guard node.kind.parametric != nil else { throw CommandError.notParametric(node.id) }
            node.kind = .parametric(value)
        })
    }
}

extension SetNodeValuesCommand where Value == ParametricObject {
    /// Sets the deck parameters of deck nodes. An older deck becomes a parametric deck, and its
    /// catalog product is dropped (the deck's pieces are counted from its platforms). One undo
    /// step; coalesces with the next deck edit (steppers). Nodes that are not decks are left out.
    public static func setDeck(_ deck: DeckParameters, of ids: some Sequence<NodeID>, in document: StageDocument,
                               actionName: String = "Edit Deck") -> Self {
        var values: [NodeID: ParametricObject] = [:]
        for id in ids {
            guard var p = document.node(id)?.kind.parametric, p.typeID == .deck, p.importedGeometry.isEmpty else { continue }
            p.parameters = deck.applied(to: p.parameters)
            p.catalogProductID = nil
            values[id] = p
        }
        return Self(.parametricObject, values: values, actionName: actionName)
    }
}
