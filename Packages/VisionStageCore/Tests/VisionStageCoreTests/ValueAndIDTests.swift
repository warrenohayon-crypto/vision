import Foundation
import Testing
@testable import VisionStageCore

@Suite("IDs, tables and values")
struct ValueAndIDTests {
    @Test func idsEncodeAsPlainUUIDStrings() throws {
        let uuid = UUID(uuidString: "6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E01")!
        let id = NodeID(uuid)
        #expect(try jsonString([id]) == "[\"6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E01\"]")
        #expect(try jsonRoundTrip(id) == id)
        #expect(NodeID(uuidString: "not a uuid") == nil)
        #expect(NodeID(uuidString: uuid.uuidString.lowercased()) == id)
    }

    @Test func idTableEncodesSortedAndRejectsDuplicates() throws {
        let a = HangingPosition(id: HangingPositionID(uuidString: "00000000-0000-0000-0000-00000000000B")!, name: "B")
        let b = HangingPosition(id: HangingPositionID(uuidString: "00000000-0000-0000-0000-00000000000A")!, name: "A")
        var table = IDTable<HangingPosition>()
        let firstInsert = table.insertNew(a)
        let secondInsert = table.insertNew(a)
        #expect(firstInsert)
        #expect(!secondInsert)
        table.upsert(b)
        #expect(table.count == 2)
        #expect(table.sortedByID.map(\.name) == ["A", "B"])
        let json = try jsonString(table)
        #expect(json.range(of: "\"A\"")!.lowerBound < json.range(of: "\"B\"")!.lowerBound)
        #expect(try jsonRoundTrip(table) == table)

        let duplicated = "[{\"id\":\"\(a.id)\",\"name\":\"x\"},{\"id\":\"\(a.id)\",\"name\":\"y\"}]"
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(IDTable<HangingPosition>.self, from: Data(duplicated.utf8)) }

        table[a.id] = nil
        #expect(!table.contains(a.id))
        let removedB = table.remove(b.id)
        #expect(removedB?.name == "A")
        #expect(table.isEmpty)
    }

    @Test(arguments: [
        PropertyValue.string("F34"), .int(-3), .double(1.25), .bool(true), .length(12.5), .angle(-90),
        .vector3(SIMD3(1, 2, 3)), .color(StageColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.4)),
        .uuid(UUID(uuidString: "6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E01")!),
        .array([.string("NDI"), .int(2)]), .dictionary(["type": .string("File"), "value": .string("loop.mov"), "nested": .array([.bool(false)])]),
    ])
    func propertyValueRoundTrips(_ value: PropertyValue) throws {
        #expect(try jsonRoundTrip(value) == value)
        #expect(try jsonString(value).contains("\"type\":\"\(value.type.rawValue)\""))
    }

    @Test func propertyValueAccessors() {
        #expect(PropertyValue.length(2).doubleValue == 2)
        #expect(PropertyValue.int(3).doubleValue == 3)
        #expect(PropertyValue.string("x").doubleValue == nil)
        #expect(PropertyValue.bool(true).boolValue == true)
        #expect(PropertyValue.string("x").stringValue == "x")
    }

    @Test(arguments: [
        Curve2D.line(start: SIMD2(0, 0), end: SIMD2(1, 2)),
        .arc(center: SIMD2(1, 1), radius: 2, startAngle: 0, endAngle: 90),
        .circle(center: SIMD2(0, 0), radius: 0.5),
        .polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1)], isClosed: true),
        .cubicBezier(points: [SIMD2(0, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0)], isClosed: false),
    ])
    func curvesRoundTrip(_ curve: Curve2D) throws {
        #expect(try jsonRoundTrip(curve) == curve)
    }

    @Test func dmxAddressConversions() {
        let a = DMXAddress(absolute: 513)!
        #expect(a.universe == 2 && a.address == 1)
        #expect(DMXAddress(absolute: 512)!.universe == 1)
        #expect(DMXAddress(absolute: 512)!.address == 512)
        #expect(DMXAddress(absolute: 0) == nil)
        #expect(DMXAddress(universe: 3, address: 17).absolute == 2 * 512 + 17)
        #expect(!DMXAddress(universe: 1, address: 513).isValid)
        #expect(!DMXAddress(universe: 0, address: 1).isValid)
        #expect(DMXAddress(universe: 64, address: 512).isValid) // large patches (64+ universes)
        let patch = DMXPatch(addresses: [DMXAddress(dmxBreak: 1, universe: 5, address: 1), DMXAddress(dmxBreak: 0, universe: 4, address: 100)])
        #expect(patch.universe == 4 && patch.address == 100)
    }

    @Test func unitsConvertToMetres() {
        #expect(ModelSpace.metres(3500, from: .millimeter) == 3.5)
        #expect(ModelSpace.metres(12, from: .feetInches) == 12 * 0.3048)
        #expect(LengthUnit(rawValue: "ft-in") == .feetInches)
        #expect(ModelSpace.upAxis == SIMD3(0, 0, 1))
    }
}
