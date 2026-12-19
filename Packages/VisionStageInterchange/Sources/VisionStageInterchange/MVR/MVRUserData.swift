import Foundation
import VisionStageCore

/// VisionStage's own block in an MVR file's `UserData` (PERF-02): the parameters of parametric
/// objects (decks, stairs, trusses, supports, screens …) that MVR has no element for, so that
/// VisionStage → MVR → VisionStage keeps them editable. Other applications ignore the block and
/// see the plain geometry the exporter writes for those objects.
///
/// ```xml
/// <UserData>
///   <Data provider="VisionStage" ver="1">
///     <Parametric uuid="…object UUID…" geometry="…digest…">{"catalogProductID":…,"parameters":…}</Parametric>
///   </Data>
/// </UserData>
/// ```
///
/// - Entries are keyed by the MVR object's UUID (the node ID) and sorted by it, and the JSON has
///   sorted keys, so an export stays deterministic.
/// - `geometry` is a digest of the object's `Geometries` as written (file names, symbol references,
///   matrices). If another application changed the object's geometry, the digest no longer
///   matches and the importer keeps the file's geometry instead of the stale parameters.
/// - Only a `Data` block whose `provider` is ``provider`` and whose `ver` is at most
///   ``version`` is read; other providers' blocks are kept for export as before.
enum MVRUserData {
    static let provider = "VisionStage"
    static let version = 1
    static let entryElement = "Parametric"

    /// What MVR cannot hold of a parametric object.
    struct Payload: Codable, Equatable, Sendable {
        var typeID: ParametricTypeID
        var parameters: [String: PropertyValue]
        var catalogProductID: String?
        var function: String?
        var modeName: String?
        var hangingPositionID: HangingPositionID?
        /// True when the object had no imported geometry, so the MVR geometry is what the exporter
        /// generated from the parameters (deck layout, box). The importer drops it when it restores
        /// the parameters, so the object is drawn from them again.
        var generatedGeometry: Bool

        init(_ p: ParametricObject) {
            typeID = p.typeID; parameters = p.parameters; catalogProductID = p.catalogProductID; function = p.function
            modeName = p.modeName; hangingPositionID = p.hangingPositionID; generatedGeometry = p.importedGeometry.isEmpty
        }
    }

    struct Entry: Equatable, Sendable {
        var id: NodeID
        var geometryDigest: String
        var payload: Payload
    }

    // MARK: Writing

    static func json(_ payload: Payload) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(payload), as: UTF8.self)
    }

    /// The `Data` element for `entries`, or nil when there are none.
    static func dataElement(_ entries: [Entry]) throws -> XElement? {
        guard !entries.isEmpty else { return nil }
        var data = XElement("Data", [("provider", provider), ("ver", String(version))])
        for entry in entries.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            data.children.append(XElement(entryElement, [("uuid", entry.id.uuidString), ("geometry", entry.geometryDigest)],
                                          text: try json(entry.payload)))
        }
        return data
    }

    /// The document's `UserData`: what an import kept from other applications (`kept`, a
    /// serialized `<UserData>` element) with VisionStage's block added at its end.
    static func userData(kept: String?, ours: XElement?) -> XElement? {
        let kept = kept.flatMap { $0.hasPrefix("<UserData") ? $0 : nil }
        guard let ours else { return kept.map(XElement.raw) }
        guard let kept else { return XElement("UserData", children: [ours]) }
        var writer = XMLWriter(declaration: "")
        writer.write(ours)
        let block = writer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if kept.hasSuffix("</UserData>") {
            return .raw(String(kept.dropLast("</UserData>".count)) + block + "</UserData>")
        }
        if kept.hasSuffix("/>") {   // `<UserData/>`
            return .raw(String(kept.dropLast(2)) + ">" + block + "</UserData>")
        }
        return XElement("UserData", children: [ours])
    }

    // MARK: Reading

    /// Splits a file's `UserData`: VisionStage entries it can read, the XML of every other block
    /// (kept for export), and the `ver` of a VisionStage block too new to read, if any.
    static func read(_ userData: XNode) -> (entries: [NodeID: Entry], others: [String], newerVersion: String?) {
        var entries: [NodeID: Entry] = [:]
        var others: [String] = []
        var newer: String?
        let decoder = JSONDecoder()
        for child in userData.children {
            guard child.name == "Data", child["provider"] == provider else { others.append(child.xmlString); continue }
            guard let ver = XMLNumber.int(child["ver"]), ver >= 1, ver <= version else {
                newer = child["ver"] ?? "?"
                continue
            }
            for e in child.children(entryElement) {
                guard let id = e["uuid"].flatMap(NodeID.init(uuidString:)),
                      let payload = try? decoder.decode(Payload.self, from: Data(e.trimmedText.utf8)) else { continue }
                entries[id] = Entry(id: id, geometryDigest: e["geometry"] ?? "", payload: payload)
            }
        }
        return (entries, others, newer)
    }

    // MARK: Geometry digest

    /// A digest of a `Geometries` list as written: every item's element name, attributes (sorted)
    /// and matrix text, in order. The writer's element and the parsed node give the same digest.
    static func digest(_ geometries: XElement?) -> String {
        var parts: [String] = []
        for c in geometries?.children ?? [] {
            let attrs = c.attributes.sorted { $0.0 < $1.0 }.map { "\($0.0)=\($0.1)" }.joined(separator: ",")
            let matrix = c.children.first { $0.name == "Matrix" }?.text ?? ""
            parts.append("\(c.name)[\(attrs)]\(matrix.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return fnv1a(parts.joined(separator: ";"))
    }

    static func digest(_ geometries: XNode?) -> String {
        var parts: [String] = []
        for c in geometries?.children ?? [] {
            let attrs = c.attributes.keys.sorted().map { "\($0)=\(c.attributes[$0]!)" }.joined(separator: ",")
            parts.append("\(c.name)[\(attrs)]\(c.childText("Matrix") ?? "")")
        }
        return fnv1a(parts.joined(separator: ";"))
    }

    static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return String(h, radix: 16)
    }
}
