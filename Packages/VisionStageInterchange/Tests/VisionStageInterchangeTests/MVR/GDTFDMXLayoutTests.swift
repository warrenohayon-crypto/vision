import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// L2-01: channel functions read from a GDTF for live input.
@Suite struct GDTFDMXLayoutTests {
    /// A moving head with 16-bit pan/tilt, a dimmer, RGB, a colour wheel, a shutter with strobe and a
    /// zoom; a second mode with pixels through GeometryReference.
    static let moverXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <GDTF DataVersion="1.2">
      <FixtureType Name="Live Mover" ShortName="LM" LongName="Live Mover" Manufacturer="Test" Description="" FixtureTypeID="B0000000-0000-4000-8000-0000000000AB">
        <Wheels>
          <Wheel Name="Color1">
            <Slot Name="Open" Color="0.3127,0.3290,100"/>
            <Slot Name="Red" Color="0.64,0.33,21.3"/>
            <Slot Name="Blue" Color="0.15,0.06,7.2"/>
          </Wheel>
        </Wheels>
        <Geometries>
          <Geometry Name="Base">
            <Axis Name="Yoke"><Axis Name="Head"><Beam Name="Beam" BeamAngle="20"/></Axis></Axis>
            <GeometryReference Name="Pixel 1" Geometry="Pixel"><Break DMXOffset="1" DMXBreak="1"/></GeometryReference>
            <GeometryReference Name="Pixel 2" Geometry="Pixel"><Break DMXOffset="4" DMXBreak="1"/></GeometryReference>
          </Geometry>
          <Geometry Name="Pixel"><Beam Name="PixelBeam"/></Geometry>
        </Geometries>
        <DMXModes>
          <DMXMode Name="Standard" Geometry="Base">
            <DMXChannels>
              <DMXChannel DMXBreak="1" Offset="1,2" Geometry="Yoke">
                <LogicalChannel Attribute="Pan"><ChannelFunction Name="Pan" Attribute="Pan" DMXFrom="0/1" PhysicalFrom="-270" PhysicalTo="270"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="3,4" Geometry="Head">
                <LogicalChannel Attribute="Tilt"><ChannelFunction Name="Tilt" Attribute="Tilt" DMXFrom="0/1" PhysicalFrom="-135" PhysicalTo="135"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="5" Geometry="Beam">
                <LogicalChannel Attribute="Dimmer"><ChannelFunction Name="Dimmer" Attribute="Dimmer" DMXFrom="0/1" PhysicalFrom="0" PhysicalTo="1"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="6" Geometry="Beam">
                <LogicalChannel Attribute="Shutter1">
                  <ChannelFunction Name="Closed" Attribute="Shutter1" DMXFrom="0/1"/>
                  <ChannelFunction Name="Open" Attribute="Shutter1" DMXFrom="20/1"/>
                  <ChannelFunction Name="Strobe" Attribute="Shutter1Strobe" DMXFrom="64/1" PhysicalFrom="1" PhysicalTo="20"/>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="7" Geometry="Beam">
                <LogicalChannel Attribute="ColorAdd_R"><ChannelFunction Attribute="ColorAdd_R" DMXFrom="0/1"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="8" Geometry="Beam">
                <LogicalChannel Attribute="Color1">
                  <ChannelFunction Name="Wheel" Attribute="Color1" DMXFrom="0/1" Wheel="Color1">
                    <ChannelSet Name="Open" DMXFrom="0/1" WheelSlotIndex="1"/>
                    <ChannelSet Name="Red" DMXFrom="10/1" WheelSlotIndex="2"/>
                    <ChannelSet Name="Blue" DMXFrom="20/1" WheelSlotIndex="3"/>
                  </ChannelFunction>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="9" Geometry="Beam">
                <LogicalChannel Attribute="Zoom"><ChannelFunction Attribute="Zoom" DMXFrom="0" PhysicalFrom="5" PhysicalTo="45"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="None" Geometry="Beam">
                <LogicalChannel Attribute="Dimmer"><ChannelFunction Attribute="Dimmer" DMXFrom="0/1"/></LogicalChannel>
              </DMXChannel>
            </DMXChannels>
          </DMXMode>
          <DMXMode Name="Pixels" Geometry="Base">
            <DMXChannels>
              <DMXChannel DMXBreak="1" Offset="1" Geometry="PixelBeam">
                <LogicalChannel Attribute="Dimmer"><ChannelFunction Attribute="Dimmer" DMXFrom="0/1"/></LogicalChannel>
              </DMXChannel>
            </DMXChannels>
          </DMXMode>
        </DMXModes>
      </FixtureType>
    </GDTF>
    """

    static var moverGDTF: Data {
        var z = ZipWriter()
        try! z.add("description.xml", Data(moverXML.utf8))
        return try! z.finish()
    }

    @Test func readsChannelFunctions() throws {
        let layouts = try GDTFDMXLayoutReader().layouts(Self.moverGDTF, fileName: "mover.gdtf")
        #expect(layouts.map(\.modeName) == ["Standard", "Pixels"])
        let std = layouts[0]
        #expect(std.channels.count == 7)   // the virtual (Offset="None") channel is dropped
        let pan = try #require(std.channels.first { $0.attribute == "Pan" })
        #expect(pan.offsets == [1, 2] && pan.resolution == 2 && pan.maxValue == 65_535)
        #expect(pan.functions.first?.physicalFrom == -270 && pan.functions.first?.physicalTo == 270)
        let shutter = try #require(std.channels.first { $0.attribute == "Shutter1" })
        #expect(shutter.functions.map(\.attribute) == ["Shutter1", "Shutter1", "Shutter1Strobe"])
        #expect(shutter.function(at: 100)?.name == "Strobe")
        #expect(shutter.end(of: shutter.functions[2]) == 256)
        let wheel = try #require(std.channels.first { $0.attribute == "Color1" })
        #expect(wheel.functions[0].wheel == "Color1")
        #expect(wheel.functions[0].set(at: 15)?.wheelSlotIndex == 2)
        #expect(std.wheels["Color1"]?.count == 3)
        #expect(std.wheels["Color1"]?[1].color == CIEColor(x: 0.64, y: 0.33, luminance: 21.3))
        let zoom = try #require(std.channels.first { $0.attribute == "Zoom" })
        #expect(zoom.functions[0].dmxFrom == 0 && zoom.functions[0].physicalTo == 45)   // GDTF 1.0 plain value
        #expect(std.footprints == [1: 9])
    }

    @Test func expandsGeometryReferences() throws {
        let pixels = try #require(try GDTFDMXLayoutReader().layout(Self.moverGDTF, fileName: "mover.gdtf", mode: "pixels"))
        #expect(pixels.channels.map(\.offsets) == [[1], [4]])
        #expect(pixels.channels.allSatisfy { $0.isInstance })
        #expect(pixels.channels.map(\.geometry) == ["Pixel 1", "Pixel 2"])
    }

    @Test func dmxValueText() {
        #expect(DMXValueText.parse("128/1", resolution: 1) == 128)
        #expect(DMXValueText.parse("1/1", resolution: 2) == 256)
        #expect(DMXValueText.parse("32768/2", resolution: 1) == 128)
        #expect(DMXValueText.parse("200", resolution: 1) == 200)
        #expect(DMXValueText.parse("x/1", resolution: 1) == nil)
        #expect(DMXValueText.parse("1/9", resolution: 1) == nil)
    }

    @Test func channelsWithoutLogicalChannelsAreSkipped() throws {
        // The footprint test GDTF has DMX channels with no LogicalChannel: nothing to evaluate.
        let layouts = try GDTFDMXLayoutReader().layouts(Synth.gdtf(), fileName: "synth.gdtf")
        #expect(layouts.count == 2)
        #expect(layouts.allSatisfy { m in m.channels.isEmpty })
    }
}
