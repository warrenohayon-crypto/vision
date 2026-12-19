import Foundation

/// One DMX start address for one DMX break of a fixture. Universe from 1; address 1...512.
public struct DMXAddress: Sendable, Hashable, Codable {
    public static let channelsPerUniverse = 512

    /// The fixture's DMX break this address is for (MVR `Address@break`, 0-based, default 0).
    public var dmxBreak: Int
    public var universe: Int
    public var address: Int

    public init(dmxBreak: Int = 0, universe: Int, address: Int) {
        self.dmxBreak = dmxBreak; self.universe = universe; self.address = address
    }

    /// The highest universe number (sACN's limit; Art-Net's 32,768 port-addresses are fewer).
    /// Bounding it keeps ``absolute`` far from integer overflow.
    public static let maximumUniverse = 63_999

    /// The largest ``absolute`` of a valid address.
    public static let maximumAbsolute = maximumUniverse * channelsPerUniverse

    /// From an absolute 1-based address: universe = (n−1)/512 + 1, address = (n−1)%512 + 1.
    /// (R-01 marks the MVR absolute form's base as unverified; this is the documented assumption.)
    /// Nil outside 1...``maximumAbsolute``.
    public init?(dmxBreak: Int = 0, absolute: Int) {
        guard (1...Self.maximumAbsolute).contains(absolute) else { return nil }
        self.init(dmxBreak: dmxBreak, universe: (absolute - 1) / Self.channelsPerUniverse + 1,
                  address: (absolute - 1) % Self.channelsPerUniverse + 1)
    }

    /// The 1-based address over all universes. Exact for a valid address; for an invalid one
    /// (from a hand-edited file) the arithmetic saturates instead of trapping.
    public var absolute: Int {
        let (base, o1) = (universe &- 1).multipliedReportingOverflow(by: Self.channelsPerUniverse)
        let (sum, o2) = base.addingReportingOverflow(address)
        if o1 || o2 || universe == .min { return universe > 0 ? .max : .min }
        return sum
    }

    public var isValid: Bool {
        (1...Self.maximumUniverse).contains(universe) && (1...Self.channelsPerUniverse).contains(address) && dmxBreak >= 0
    }

    /// The address `channels` slots further on (`advanced(by: 0)` is this one), or nil when this
    /// address is invalid or the result would be past the last universe.
    public func advanced(by channels: Int) -> DMXAddress? {
        guard isValid else { return nil }
        let (n, overflow) = absolute.addingReportingOverflow(channels)
        return overflow ? nil : DMXAddress(dmxBreak: dmxBreak, absolute: n)
    }
}

/// A fixture's DMX patch: one address per DMX break. A fixture with no patch has `patch == nil`.
public struct DMXPatch: Sendable, Equatable, Codable {
    public var addresses: [DMXAddress]

    public init(addresses: [DMXAddress]) { self.addresses = addresses }

    /// A single-break patch.
    public init(universe: Int, address: Int) {
        self.addresses = [DMXAddress(universe: universe, address: address)]
    }

    /// The address of the first break (break 0, or the lowest break present).
    public var primary: DMXAddress? { addresses.min { $0.dmxBreak < $1.dmxBreak } }
    public var universe: Int? { primary?.universe }
    public var address: Int? { primary?.address }
}

/// The link from a fixture to its GDTF fixture type in the document library.
public struct GDTFReference: Sendable, Equatable, Codable {
    /// Key into ``StageDocument/fixtureTypes``.
    public var fixtureTypeID: FixtureTypeID

    public init(fixtureTypeID: FixtureTypeID) { self.fixtureTypeID = fixtureTypeID }
}

/// A GDTF fixture type held once per document (first-class library item, not per-instance data).
/// The `.gdtf` file itself is stored in the package's `gdtf/` folder (F-03) under `fileName`.
public struct GDTFFixtureType: Identifiable, Sendable, Equatable, Codable {
    public struct Mode: Sendable, Equatable, Codable {
        public var name: String
        /// DMX footprint per break, in channels (approximate until I-02 computes it per break).
        public var footprint: Int?
        public init(name: String, footprint: Int? = nil) { self.name = name; self.footprint = footprint }
    }

    public var id: FixtureTypeID
    /// The GDTF `FixtureTypeID` GUID, if known. With `revision` it identifies the type across files.
    public var gdtfFixtureTypeID: UUID?
    public var revision: String?
    public var name: String
    public var manufacturer: String
    /// File name, e.g. `Robe@Robin_MegaPointe@v1.2.gdtf` (MVR `GDTFSpec`).
    public var fileName: String
    public var modes: [Mode]
    /// Geometry tree, beams, models, per-break footprints and physical data from the GDTF, when
    /// the importer could read the file (I-02). Optional, so older documents decode unchanged.
    public var details: GDTFFixtureDetails?

    public init(id: FixtureTypeID = FixtureTypeID(), gdtfFixtureTypeID: UUID? = nil, revision: String? = nil, name: String,
                manufacturer: String, fileName: String, modes: [Mode] = [], details: GDTFFixtureDetails? = nil) {
        self.id = id; self.gdtfFixtureTypeID = gdtfFixtureTypeID; self.revision = revision; self.name = name
        self.manufacturer = manufacturer; self.fileName = fileName; self.modes = modes; self.details = details
    }
}

/// A lighting or DMX device (MVR `Fixture`). Its 3D body comes from the GDTF type (or from a
/// catalog product); `geometry` holds any extra inline geometry (MVR `SceneObject` with a GDTF spec).
public struct FixtureData: Sendable, Equatable, Codable {
    public var gdtf: GDTFReference?
    /// DMX mode name (MVR `GDTFMode`). Kept on the fixture, not in the patch, because an unpatched
    /// fixture still has a mode.
    public var modeName: String?
    public var patch: DMXPatch?
    /// The app catalog product, for fixtures placed from the built-in library (F-06).
    public var catalogProductID: String?
    /// Display ID, e.g. "A12" (MVR `FixtureID`).
    public var fixtureID: String?
    /// Selectable number (MVR `FixtureIDNumeric`), the "channel" in many consoles.
    public var fixtureIDNumeric: Int?
    /// Position on its truss or pipe (MVR `UnitNumber`).
    public var unitNumber: Int?
    /// Second numbering pool (MVR `CustomId` / `CustomIdType`).
    public var customID: Int?
    public var customIDType: Int?
    /// Free-text purpose (MVR `Function`).
    public var function: String?
    /// The focus point node this fixture aims at.
    public var focusPointID: NodeID?
    public var hangingPositionID: HangingPositionID?
    /// Fixture colour (gel), CIE xyY as in MVR.
    public var color: CIEColor?
    public var gobo: String?
    public var invertPan: Bool
    public var invertTilt: Bool
    public var castsShadows: Bool
    /// The fixture this one repeats (MVR `multipatch`): same IDs, different place and address.
    public var multipatchParentID: NodeID?
    public var geometry: [GeometryItem]

    public init(gdtf: GDTFReference? = nil, modeName: String? = nil, patch: DMXPatch? = nil, catalogProductID: String? = nil,
                fixtureID: String? = nil, fixtureIDNumeric: Int? = nil, unitNumber: Int? = nil, customID: Int? = nil,
                customIDType: Int? = nil, function: String? = nil, focusPointID: NodeID? = nil,
                hangingPositionID: HangingPositionID? = nil, color: CIEColor? = nil, gobo: String? = nil,
                invertPan: Bool = false, invertTilt: Bool = false, castsShadows: Bool = false,
                multipatchParentID: NodeID? = nil, geometry: [GeometryItem] = []) {
        self.gdtf = gdtf; self.modeName = modeName; self.patch = patch; self.catalogProductID = catalogProductID
        self.fixtureID = fixtureID; self.fixtureIDNumeric = fixtureIDNumeric; self.unitNumber = unitNumber
        self.customID = customID; self.customIDType = customIDType; self.function = function
        self.focusPointID = focusPointID; self.hangingPositionID = hangingPositionID; self.color = color; self.gobo = gobo
        self.invertPan = invertPan; self.invertTilt = invertTilt; self.castsShadows = castsShadows
        self.multipatchParentID = multipatchParentID; self.geometry = geometry
    }
}
