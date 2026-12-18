import Foundation
import VisionStageCore

/// A minimal GDTF for a fixture placed from the built-in catalog, which has no GDTF of its own.
///
/// Why generate one: an MVR fixture is a `Fixture` only with a `GDTFSpec`; written as a plain
/// `SceneObject` it would lose its patch, IDs, focus and position in every receiving application
/// (and in VisionStage's own importer). The file holds only what the catalog knows: the product's
/// name, maker, box size, weight and power, and per DMX mode one dimmer channel per DMX break the
/// fixtures are patched on, so the patch footprint is a placeholder. Its `Description` says so, and
/// the export report tells the user to replace it with the manufacturer's GDTF.
///
/// The file is deterministic: `FixtureTypeID` derives from the product ID and the revision date is
/// fixed, so exporting twice gives the same bytes.
enum GDTFPlaceholder {
    /// File name `Brand@Model@VisionStage placeholder.gdtf` (characters a GDTF name cannot hold
    /// replaced).
    static func fileName(for product: CatalogProduct) -> String {
        "\(clean(product.brand))@\(clean(product.model))@VisionStage placeholder.gdtf"
    }

    static func fixtureTypeID(for product: CatalogProduct) -> UUID {
        DeterministicID.uuid(name: ["mvr-export", "catalog-gdtf", product.id].joined(separator: "\u{1F}"))
    }

    static func clean(_ s: String) -> String {
        let bad: Set<Character> = ["@", "/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        let t = String(s.map { bad.contains($0) ? " " : $0 }).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Unknown" : t
    }

    /// - Parameters:
    ///   - modes: mode name → the GDTF DMX breaks (from 1) to give a channel.
    static func make(for product: CatalogProduct, modes: [String: Set<Int>]) throws -> Data {
        func a(_ s: String) -> String { XNode.escape(s, attribute: true) }
        func n(_ v: Double) -> String { MVRNumber.decimal(v) }
        let size = product.size   // X = width, Y = depth, Z = height (metres)
        var physical = ""
        if product.weight > 0 || product.power > 0 {
            physical = "    <PhysicalDescriptions>\n      <Properties>\n"
            if product.weight > 0 { physical += "        <Weight Value=\"\(n(product.weight))\"/>\n" }
            if product.power > 0 { physical += "        <PowerConsumption Value=\"\(product.power)\" PowerFactor=\"1\"/>\n" }
            physical += "      </Properties>\n    </PhysicalDescriptions>\n"
        }
        var modeXML = ""
        for name in modes.keys.sorted() {
            modeXML += "      <DMXMode Name=\"\(a(name))\" Geometry=\"Body\">\n        <DMXChannels>\n"
            for b in (modes[name] ?? [1]).sorted() {
                modeXML += """
                          <DMXChannel DMXBreak="\(b)" Offset="1" Highlight="None" Geometry="Beam" InitialFunction="Beam_Dimmer.Dimmer.Dimmer 1">
                            <LogicalChannel Attribute="Dimmer" Snap="No" Master="None" MibFade="0" DMXChangeTimeLimit="0">
                              <ChannelFunction Name="Dimmer 1" Attribute="Dimmer" OriginalAttribute="" DMXFrom="0/1" Default="0/1" PhysicalFrom="0" PhysicalTo="1" RealFade="0" RealAcceleration="0"/>
                            </LogicalChannel>
                          </DMXChannel>

                """
            }
            modeXML += "        </DMXChannels>\n        <Relations/>\n        <FTMacros/>\n      </DMXMode>\n"
        }
        let description = "Placeholder made by VisionStage from its catalog product “\(product.id)”: size, weight and power only, one dimmer channel per DMX break. Replace it with the manufacturer's GDTF."
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <GDTF DataVersion="1.2">
          <FixtureType Name="\(a(product.model))" ShortName="\(a(product.model))" LongName="\(a(product.brand + " " + product.model))" Manufacturer="\(a(product.brand))" Description="\(a(description))" FixtureTypeID="\(fixtureTypeID(for: product).uuidString)" Thumbnail="" RefFT="" CanHaveChildren="Yes">
            <AttributeDefinitions>
              <ActivationGroups/>
              <FeatureGroups>
                <FeatureGroup Name="Dimmer" Pretty="Dimmer">
                  <Feature Name="Dimmer"/>
                </FeatureGroup>
              </FeatureGroups>
              <Attributes>
                <Attribute Name="Dimmer" Pretty="Dim" Feature="Dimmer.Dimmer" PhysicalUnit="LuminousIntensity"/>
              </Attributes>
            </AttributeDefinitions>
            <Wheels/>
        \(physical)    <Models>
              <Model Name="Body" Length="\(n(size.x))" Width="\(n(size.y))" Height="\(n(size.z))" PrimitiveType="Cube"/>
            </Models>
            <Geometries>
              <Geometry Name="Body" Model="Body" Position="{1,0,0,0}{0,1,0,0}{0,0,1,0}{0,0,0,1}">
                <Beam Name="Beam" Position="{1,0,0,0}{0,1,0,0}{0,0,1,\(n(-size.z / 2))}{0,0,0,1}" LampType="LED" PowerConsumption="\(max(product.power, 0))" LuminousFlux="10000" ColorTemperature="6000" BeamAngle="25" FieldAngle="25" BeamRadius="0.05" BeamType="Wash" ColorRenderingIndex="100"/>
              </Geometry>
            </Geometries>
            <DMXModes>
        \(modeXML)    </DMXModes>
            <Revisions>
              <Revision Text="VisionStage placeholder" Date="2026-01-01T00:00:00" UserID="0"/>
            </Revisions>
            <FTPresets/>
            <Protocols/>
          </FixtureType>
        </GDTF>

        """
        var zip = ZipWriter()
        try zip.add("description.xml", Data(xml.utf8))
        return try zip.finish()
    }
}
