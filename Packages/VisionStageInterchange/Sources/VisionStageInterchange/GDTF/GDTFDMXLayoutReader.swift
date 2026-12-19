import Foundation
import VisionStageCore

/// Reads the DMX modes of a `.gdtf` file with their channel functions, for live input (card L2-01).
///
/// The document keeps only each mode's footprint (`GDTFModeDetails`); the channel functions stay in
/// the GDTF file the document holds, and are read here when live input starts. Nothing is written
/// back to the document.
///
/// - Channels of a geometry repeated through `GeometryReference` (pixels of a batten) are listed
///   once per reference, shifted by the reference's `Break@DMXOffset`, with `isInstance` set (the
///   same rule as `GDTFReader`'s footprints).
/// - Every `LogicalChannel`'s functions are kept, in DMX order; the channel's attribute is the first
///   logical channel's.
/// - Colour wheel slots keep their CIE colour (`Slot@Color`, "x,y,Y").
public struct GDTFDMXLayoutReader: Sendable {
    public init() {}

    /// All modes of a GDTF archive.
    public func layouts(_ data: Data, fileName: String) throws -> [DMXModeLayout] {
        let zip: ZipArchive
        do { zip = try ZipArchive(data: data) } catch {
            throw InterchangeError.malformed(fileName: fileName, reason: "\(error)")
        }
        guard let entry = zip.entryIgnoringCase("description.xml") else {
            throw InterchangeError.malformed(fileName: fileName, reason: "no description.xml in the archive")
        }
        let root: XNode
        do { root = try XMLTree.parse(try zip.read(entry)) } catch {
            throw InterchangeError.malformed(fileName: fileName, reason: "description.xml: \(error)")
        }
        guard root.name == "GDTF", let ft = root.child("FixtureType") else {
            throw InterchangeError.malformed(fileName: fileName, reason: "description.xml has no <GDTF><FixtureType>")
        }
        return layouts(fixtureType: ft)
    }

    /// The mode called `name` (exact, then case-insensitive), or nil.
    public func layout(_ data: Data, fileName: String, mode name: String?) throws -> DMXModeLayout? {
        let all = try layouts(data, fileName: fileName)
        guard let name else { return all.first }
        return all.first { $0.modeName == name } ?? all.first { $0.modeName.caseInsensitiveCompare(name) == .orderedSame }
    }

    func layouts(fixtureType ft: XNode) -> [DMXModeLayout] {
        var wheels: [String: [DMXModeLayout.WheelSlot]] = [:]
        for w in ft.child("Wheels")?.children("Wheel") ?? [] {
            guard let name = w["Name"] else { continue }
            wheels[name] = w.children("Slot").map { s in
                DMXModeLayout.WheelSlot(name: s["Name"] ?? "", color: Self.parseCIE(s["Color"]))
            }
        }
        let geometryXML = Dictionary((ft.child("Geometries")?.children ?? []).compactMap { e in e["Name"].map { ($0, e) } },
                                     uniquingKeysWith: { a, _ in a })
        return (ft.child("DMXModes")?.children("DMXMode") ?? []).map { mode in
            DMXModeLayout(modeName: mode["Name"] ?? "", channels: channels(of: mode, geometryXML: geometryXML), wheels: wheels)
        }
    }

    private struct Reference { var name: String; var template: String; var breaks: [(dmxBreak: Int, offset: Int)] }

    private func channels(of mode: XNode, geometryXML: [String: XNode]) -> [DMXModeLayout.Channel] {
        // GeometryReferences under the mode's root geometry, and which geometry names each template holds.
        var refs: [Reference] = []
        func collect(_ e: XNode, depth: Int) {
            guard depth < 64 else { return }
            if e.name == "GeometryReference", let t = XMLNumber.text(e["Geometry"]) {
                let breaks = e.children("Break").map { b in
                    (min(max(XMLNumber.int(b["DMXBreak"]) ?? 1, 1), 65_536), min(max(XMLNumber.int(b["DMXOffset"]) ?? 1, 1), 65_536))
                }
                refs.append(Reference(name: e["Name"] ?? t, template: t, breaks: breaks))
            }
            for c in e.children { collect(c, depth: depth + 1) }
        }
        if let root = mode["Geometry"].flatMap({ geometryXML[$0] }) { collect(root, depth: 0) }
        var templateOf: [String: String] = [:]
        for t in Set(refs.map(\.template)) {
            func mark(_ e: XNode, depth: Int) {
                guard depth < 64 else { return }
                if let n = e["Name"] { templateOf[n] = t }
                e.children.forEach { mark($0, depth: depth + 1) }
            }
            if let e = geometryXML[t] { mark(e, depth: 0) }
        }

        var out: [DMXModeLayout.Channel] = []
        for ch in mode.child("DMXChannels")?.children("DMXChannel") ?? [] {
            let offsets = (ch["Offset"] ?? "").split(separator: ",").compactMap { XMLNumber.int(String($0)) }.filter { (1...65_536).contains($0) }
            guard !offsets.isEmpty, offsets.count <= 4 else { continue }   // "None": a virtual channel, nothing to read
            let resolution = offsets.count
            let logical = ch.children("LogicalChannel")
            guard let attribute = logical.first?["Attribute"].flatMap(XMLNumber.text) else { continue }
            var functions: [DMXModeLayout.Function] = []
            for lc in logical {
                for f in lc.children("ChannelFunction") {
                    let from = DMXValueText.parse(f["DMXFrom"], resolution: resolution) ?? 0
                    var fn = DMXModeLayout.Function(
                        name: f["Name"] ?? "", attribute: XMLNumber.text(f["Attribute"]) ?? lc["Attribute"] ?? attribute,
                        dmxFrom: from, physicalFrom: XMLNumber.double(f["PhysicalFrom"]) ?? 0,
                        physicalTo: XMLNumber.double(f["PhysicalTo"]) ?? 1, wheel: XMLNumber.text(f["Wheel"]))
                    fn.sets = f.children("ChannelSet").compactMap { s in
                        guard let setFrom = DMXValueText.parse(s["DMXFrom"], resolution: resolution) else { return nil }
                        return DMXModeLayout.ChannelSet(name: s["Name"] ?? "", dmxFrom: setFrom,
                                                        wheelSlotIndex: XMLNumber.int(s["WheelSlotIndex"]).flatMap { $0 > 0 ? $0 : nil })
                    }.sorted { $0.dmxFrom < $1.dmxFrom }
                    functions.append(fn)
                }
            }
            functions.sort { $0.dmxFrom < $1.dmxFrom }
            if functions.isEmpty { functions = [DMXModeLayout.Function(name: attribute, attribute: attribute, dmxFrom: 0)] }

            let breakText = ch["DMXBreak"]?.trimmingCharacters(in: .whitespaces) ?? "1"
            let isOverwrite = breakText.lowercased() == "overwrite"
            let channelBreak = XMLNumber.int(breakText) ?? 1
            let geometry = ch["Geometry"] ?? ""
            if let template = templateOf[geometry] {
                for ref in refs where ref.template == template {
                    guard let chosen = isOverwrite ? ref.breaks.last : ref.breaks.first(where: { $0.dmxBreak == channelBreak }) else { continue }
                    out.append(.init(dmxBreak: chosen.dmxBreak, offsets: offsets.map { $0 + chosen.offset - 1 }, geometry: ref.name,
                                     isInstance: true, attribute: attribute, functions: functions))
                }
            } else {
                out.append(.init(dmxBreak: isOverwrite ? 1 : max(channelBreak, 1), offsets: offsets, geometry: geometry,
                                 isInstance: false, attribute: attribute, functions: functions))
            }
        }
        return out
    }

    /// `"x,y,Y"` → CIE colour.
    static func parseCIE(_ text: String?) -> CIEColor? {
        guard let parts = text?.split(separator: ",").compactMap({ XMLNumber.double(String($0)) }), parts.count >= 2 else { return nil }
        return CIEColor(x: parts[0], y: parts[1], luminance: parts.count > 2 ? parts[2] : 100)
    }
}
