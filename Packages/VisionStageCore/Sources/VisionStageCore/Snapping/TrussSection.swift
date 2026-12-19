import Foundation
import simd

// Truss span geometry in the core (card D5-01), so snapping and the renderer agree on where the
// chords are. VisionStageRender draws spans from these numbers (`ProductShapes.boxTruss` …).

/// The cross-section of a straight truss span.
public enum TrussSectionKind: String, Sendable, Equatable, CaseIterable {
    /// Four chords on a square (catalog shape `boxTruss`, and parametric truss without a product).
    case box
    /// Two bottom chords and one top chord (`triangleTruss`).
    case triangle
    /// Two chords one above the other (`ladderTruss`).
    case ladder
}

/// A straight truss span as the renderer draws it, in the node's frame (model metres, Z up):
/// - the span runs along local X, centred on the origin, from −``length``/2 to +``length``/2;
/// - the section sits on z = 0 (the underside of the bottom chords) and is centred on y = 0;
/// - it is ``size`` tall (box, ladder) or 0.87 × ``size`` (triangle, apex up).
///
/// Towers, corner blocks and base plates are not spans (``TrussSection/resolve(_:catalog:)``
/// returns nil for them).
public struct TrussSection: Sendable, Equatable {
    public var kind: TrussSectionKind
    /// Metres along local X.
    public var length: Double
    /// Profile size (the side of the square for a box truss), metres.
    public var size: Double

    public init(kind: TrussSectionKind, length: Double, size: Double) {
        self.kind = kind; self.length = length; self.size = size
    }

    /// Radius of a chord tube, metres (the renderer's `max(0.012, size × 0.085)`).
    public var chordRadius: Double { max(0.012, size * 0.085) }

    /// Height of a triangle section relative to its size.
    public static let triangleHeightRatio = 0.87

    /// Total height of the section, metres.
    public var height: Double { kind == .triangle ? size * Self.triangleHeightRatio : size }

    /// Centre lines of the chords as (y, z) in the node frame; each runs the whole length.
    public var chordOffsets: [SIMD2<Double>] {
        let r = chordRadius
        switch kind {
        case .box:
            let half = size / 2 - r
            return [SIMD2(-half, r), SIMD2(half, r), SIMD2(half, size - r), SIMD2(-half, size - r)]
        case .triangle:
            return [SIMD2(size / 2 - r, r), SIMD2(-(size / 2 - r), r), SIMD2(0, height - r)]
        case .ladder:
            return [SIMD2(0, r), SIMD2(0, size - r)]
        }
    }

    /// Number of lacing bays along the span (the renderer's `round(length / size)`, at least 1).
    public var segmentCount: Int {
        guard size > 0, length.isFinite, size.isFinite else { return 1 }
        return max(1, Int((length / size).rounded()))
    }

    /// Distance between lacing nodes along the span, metres.
    public var segmentSpacing: Double { length / Double(segmentCount) }

    var isValid: Bool { length > 0 && size > 0 && length.isFinite && size.isFinite }

    // MARK: Resolving document nodes

    /// Length and size of a parametric truss without a catalog product (the renderer's default).
    public static let defaultLength = 3.0
    public static let defaultSize = 0.29

    /// Box-truss profile sizes by common name, metres (F34 → 0.29, F44 → 0.39 …).
    public static func profileSize(named name: String) -> Double? {
        switch name.uppercased() {
        case "F14", "F24": 0.22
        case "F23", "F33": 0.29
        case "F32", "F34": 0.29
        case "F42", "F43", "F44": 0.39
        case "F52", "F53", "F54": 0.52
        default: nil
        }
    }

    /// The section kind drawn for a catalog shape, or nil if the shape is not a straight span.
    public static func kind(of shape: CatalogShape) -> TrussSectionKind? {
        switch shape {
        case .boxTruss: .box
        case .triangleTruss: .triangle
        case .ladderTruss: .ladder
        default: nil
        }
    }

    /// The span a parametric object draws as, resolved like the renderer: the catalog product's
    /// width (length) and height (size), then the `width`, `height`, `clearance`, `length`,
    /// `profile` and `size` parameters. A truss without a known product is a 3 m box span.
    /// Nil for other types and for towers, corner blocks and base plates.
    public static func resolve(_ object: ParametricObject, catalog: ProductCatalog) -> TrussSection? {
        guard object.typeID == .truss else { return nil }
        let product = object.catalogProductID.flatMap { catalog.product(id: $0) }
        let kind: TrussSectionKind
        var length = defaultLength, size = defaultSize
        if let product {
            guard let k = Self.kind(of: product.shape) else { return nil }
            kind = k
            length = product.width
            size = product.height
        } else {
            kind = .box
        }
        func value(_ key: String) -> Double? {
            object.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
        if let w = value("width") { length = w }
        if let h = value("height") { size = h }
        if let c = value("clearance") { size = c }
        if let l = value("length") { length = l }
        if let profile = object.parameters["profile"]?.stringValue, let s = profileSize(named: profile) { size = s }
        if let s = value("size") { size = s }
        let section = TrussSection(kind: kind, length: length, size: size)
        return section.isValid ? section : nil
    }

    /// The span a node draws as, if it is a straight truss span.
    public static func resolve(_ node: StageNode, catalog: ProductCatalog) -> TrussSection? {
        node.kind.parametric.flatMap { resolve($0, catalog: catalog) }
    }
}
