import Foundation

extension ParametricTypeID {
    /// Crowd barrier or fence section (catalog shape `barrier`).
    public static let barrier: ParametricTypeID = "barrier"
    /// A trailer stage with its own roof (catalog shape `mobileStage`).
    public static let mobileStage: ParametricTypeID = "mobileStage"
}

/// What a catalog product becomes in a ``StageDocument``.
public enum CatalogObjectType: Sendable, Hashable {
    /// A DMX-controlled device: a ``NodeKind/fixture(_:)`` node.
    case fixture
    /// A ``NodeKind/parametric(_:)`` node of this type.
    case parametric(ParametricTypeID)
}

extension CatalogShape {
    /// The document object type for products of this shape. Decided by shape, not category: the
    /// catalog has, for example, a lighting-category console (RoboSpot BaseStation), a
    /// control-category tent (FOH cover) and a rigging-category tower (Genie lift).
    public var objectType: CatalogObjectType {
        switch self {
        // Lighting and DMX-controlled effects are fixtures (MVR `Fixture`).
        case .movingHead, .movingHeadWash, .movingBar, .parCan, .ledPar, .ledBatten, .strobe, .blinder,
             .profileSpot, .fresnel, .followspot, .laser, .hazer, .tube, .panel,
             .sfxJet, .sparkular, .confettiCannon, .flameUnit:
            .fixture
        // Structure.
        case .boxTruss, .triangleTruss, .ladderTruss, .trussTower, .cornerBlock, .basePlate:
            .parametric(.truss)
        case .roofSystem: .parametric(.roof)
        case .mobileStage: .parametric(.mobileStage)
        case .chainHoist, .spanset: .parametric(.support)
        // Staging.
        case .stageDeck, .rollingRiser: .parametric(.deck)
        case .stairs: .parametric(.stairs)
        case .barrier: .parametric(.barrier)
        case .tent: .parametric(.tent)
        // Video.
        case .ledPanel, .projectionScreen: .parametric(.videoScreen)
        case .projector: .parametric(.projector)
        // Everything else is a catalog box: speakers, consoles, backline, furniture, cases, power,
        // bumpers, media servers, and physical cameras (a NodeKind.camera is a saved view, not a product).
        case .lineArrayBox, .pointSource, .subwoofer, .wedge, .columnSpeaker, .ampRack, .microphone,
             .camera, .ptzCamera, .mediaServer, .bumper,
             .mixingConsole, .lightingConsole, .distroBox, .generator, .cableRamp,
             .drumKit, .guitarAmp, .bassAmp, .piano, .keyboardStand, .roadCase, .table, .chair:
            .parametric(.product)
        }
    }
}

extension CatalogProduct {
    public var objectType: CatalogObjectType { shape.objectType }

    /// A node kind for placing this product in a document, with `catalogProductID` set. Parametric
    /// objects get `width`, `height` and `depth` length parameters from the catalog; truss spans
    /// (box, triangle, ladder) also get `length` (= width), the key the sample document uses.
    public func makeNodeKind() -> NodeKind {
        switch objectType {
        case .fixture:
            return .fixture(FixtureData(catalogProductID: id))
        case .parametric(let typeID):
            var parameters: [String: PropertyValue] = [
                "width": .length(width), "height": .length(height), "depth": .length(depth),
            ]
            if [.boxTruss, .triangleTruss, .ladderTruss].contains(shape) { parameters["length"] = .length(width) }
            return .parametric(ParametricObject(typeID: typeID, parameters: parameters, catalogProductID: id))
        }
    }
}
