import Foundation

/// Top-level grouping of catalog products. Raw values are the stable persisted keys, identical to
/// the app's `LibraryCategory` raw values (card P0-03); never change them. Display names stay in
/// the app until localisation (epic P3).
public enum CatalogCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case staging, lighting, audio, video, truss, rigging, sfx, control, power, backline, venue
}

/// The procedural 3D shape family used to draw a product from its dimensions. Raw values are the
/// stable persisted keys, identical to the app's `ProductShape` raw values; never change them.
public enum CatalogShape: String, Sendable, Hashable, Codable, CaseIterable {
    // Lighting
    case movingHead, movingHeadWash, movingBar, parCan, ledPar, ledBatten, strobe,
         blinder, profileSpot, fresnel, followspot, laser, hazer, tube, panel
    // Audio
    case lineArrayBox, pointSource, subwoofer, wedge, columnSpeaker, ampRack, microphone
    // Video
    case ledPanel, projector, camera, ptzCamera, projectionScreen, mediaServer
    // Structure
    case boxTruss, triangleTruss, ladderTruss, trussTower, cornerBlock, basePlate,
         roofSystem, mobileStage
    // Rigging
    case chainHoist, bumper, spanset
    // Staging
    case stageDeck, stairs, rollingRiser, barrier
    // SFX
    case sfxJet, sparkular, confettiCannon, flameUnit
    // Control / power
    case mixingConsole, lightingConsole, distroBox, generator, cableRamp
    // Backline / venue
    case drumKit, guitarAmp, bassAmp, piano, keyboardStand, roadCase, table, chair, tent
}

/// One product of the built-in catalog (a real-world fixture, speaker, truss piece, deck …).
///
/// Values are approximate planning figures; check the manufacturer's spec sheet before rigging
/// or load calculations.
///
/// Dimensions keep the app's names: `width` is the left-right extent, `height` the vertical
/// extent and `depth` the front-back extent, in metres. In Z-up model space that is width along
/// local X, depth along local Y and height along local Z.
public struct CatalogProduct: Sendable, Hashable, Codable, Identifiable {
    /// Stable ID, a slug of "brand model" (e.g. "robe-megapointe"). A persisted key: saved
    /// documents refer to it through `catalogProductID`, so it must never change.
    public var id: String
    public var brand: String
    public var model: String
    public var category: CatalogCategory
    /// Finer grouping inside a category (e.g. "Wash", "Box Truss"); English display text, not a key.
    public var family: String
    public var shape: CatalogShape
    /// Metres.
    public var width: Double
    public var height: Double
    public var depth: Double
    /// Kilograms; 0 means unknown.
    public var weight: Double
    /// Watts; 0 means unknown or passive.
    public var power: Int
    /// Short free-text specification (display text).
    public var specs: String

    public init(id: String, brand: String, model: String, category: CatalogCategory, family: String,
                shape: CatalogShape, width: Double, height: Double, depth: Double,
                weight: Double = 0, power: Int = 0, specs: String = "") {
        self.id = id; self.brand = brand; self.model = model; self.category = category; self.family = family
        self.shape = shape; self.width = width; self.height = height; self.depth = depth
        self.weight = weight; self.power = power; self.specs = specs
    }

    /// Width, depth and height as a model-space size (X, Y, Z), metres.
    public var size: SIMD3<Double> { SIMD3(width, depth, height) }
}
