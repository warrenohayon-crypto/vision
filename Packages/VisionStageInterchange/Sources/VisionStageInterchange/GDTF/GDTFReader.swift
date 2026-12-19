import Foundation
import simd
import VisionStageCore

/// Reads a `.gdtf` archive (standalone, or nested inside an MVR) into a ``GDTFFixtureType`` with
/// its ``GDTFFixtureDetails``, plus the meshes of its models.
///
/// Tolerant by design (R-01 §10): GDTF 1.0 to 2.0 drafts are read the same way; unknown elements
/// and attributes are ignored; an unexpected `DataVersion` is a report note, not an error. Only an
/// unreadable archive or a missing/broken `description.xml` throws.
///
/// Units: GDTF lengths are metres and its geometry space is Z up, the same as model space, so
/// geometry transforms are copied as they are. Model meshes: glTF/GLB is read as glTF space
/// (metres, Y up); 3DS is lost unless a decoder for `3ds` is supplied (I-06). Each mesh is then
/// scaled per axis to its model's `Length`/`Width`/`Height`, which is how GDTF viewers size models.
public struct GDTFReader: Sendable {
    public struct Result: Sendable {
        public var fixtureType: GDTFFixtureType
        public var meshes: [StageMesh]
        public var materials: [StageMaterial]
        public var report: ImportReport
    }

    /// Load model meshes (`false` keeps only the data, e.g. for a quick patch import).
    public var loadGeometry: Bool
    /// Extra decoders by lowercase extension (e.g. `"3ds"`).
    public var meshDecoders: [String: EmbeddedMeshDecoder]

    public init(loadGeometry: Bool = true, meshDecoders: [String: EmbeddedMeshDecoder] = [:]) {
        self.loadGeometry = loadGeometry; self.meshDecoders = meshDecoders
    }

    /// The document ID for a fixture type: derived from the GDTF `FixtureTypeID` GUID and the file
    /// name (two revisions of a type are separate files and separate library items).
    public static func fixtureTypeID(gdtfFixtureTypeID: UUID?, fileName: String) -> FixtureTypeID {
        DeterministicID.make(FixtureTypeID.self, "gdtf", gdtfFixtureTypeID?.uuidString ?? "", fileName)
    }

    /// Parses a GDTF archive. `fileName` is the name the fixture type is filed under (MVR `GDTFSpec`).
    public func read(_ data: Data, fileName: String) throws -> Result {
        let zip: ZipArchive
        do { zip = try ZipArchive(data: data) } catch {
            throw InterchangeError.malformed(fileName: fileName, reason: "\(error)")
        }
        guard let descriptionEntry = zip.entryIgnoringCase("description.xml") else {
            throw InterchangeError.malformed(fileName: fileName, reason: "no description.xml in the archive")
        }
        let root: XNode
        do { root = try XMLTree.parse(try zip.read(descriptionEntry)) } catch {
            throw InterchangeError.malformed(fileName: fileName, reason: "description.xml: \(error)")
        }
        guard root.name == "GDTF", let ft = root.child("FixtureType") else {
            throw InterchangeError.malformed(fileName: fileName, reason: "description.xml has no <GDTF><FixtureType>")
        }
        return parse(root: root, fixtureType: ft, zip: zip, fileName: fileName)
    }

    // MARK: Parsing

    private func parse(root: XNode, fixtureType ft: XNode, zip: ZipArchive, fileName: String) -> Result {
        var report = ImportReport(formatID: InterchangeFormat.gdtf.id, sourceName: fileName)
        let dataVersion = root["DataVersion"]
        if let v = dataVersion, let major = Int(v.split(separator: ".").first ?? "") {
            if major > 2 { report.note("\(fileName): GDTF DataVersion \(v) is newer than this reader knows (1.0–2.0); unknown parts are ignored.", severity: .warning) }
        } else {
            report.note("\(fileName): GDTF DataVersion is missing or unreadable (\(dataVersion ?? "none")); read as 1.x.", severity: .warning)
        }

        let guid = ft["FixtureTypeID"].flatMap(UUID.init(uuidString:))
        let typeID = Self.fixtureTypeID(gdtfFixtureTypeID: guid, fileName: fileName)
        let name = XMLNumber.text(ft["Name"]) ?? XMLNumber.text(ft["LongName"]) ?? XMLNumber.text(ft["ShortName"]) ?? (fileName as NSString).deletingPathExtension
        let manufacturer = XMLNumber.text(ft["Manufacturer"]) ?? ""
        let revision = ft.child("Revisions")?.children("Revision").last.flatMap { XMLNumber.text($0["Text"]) ?? XMLNumber.text($0["Date"]) }

        // Geometry tree
        var geometryCount = 0
        let geometries = (ft.child("Geometries")?.children ?? []).compactMap { parseGeometry($0, count: &geometryCount, depth: 0) }
        report.converted("geometry", count: geometryCount)

        // Modes, footprints per break
        let topLevel = Dictionary(geometries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let geometryXML = Dictionary((ft.child("Geometries")?.children ?? []).compactMap { e in e["Name"].map { ($0, e) } },
                                     uniquingKeysWith: { a, _ in a })
        var modes: [GDTFModeDetails] = []
        for mode in ft.child("DMXModes")?.children("DMXMode") ?? [] {
            modes.append(modeDetails(mode, topLevel: topLevel, geometryXML: geometryXML))
        }
        report.converted("mode", count: modes.count)

        // Physical data
        var physical = GDTFPhysicalData()
        if let props = ft.child("PhysicalDescriptions")?.child("Properties") {
            physical.weight = XMLNumber.double(props.child("Weight")?["Value"])
            let powers = props.children("PowerConsumption").compactMap { XMLNumber.double($0["Value"]) }
            physical.powerConsumption = powers.isEmpty ? nil : powers.reduce(0, +)
            physical.legHeight = XMLNumber.double(props.child("LegHeight")?["Value"])
            if let t = props.child("OperatingTemperature") {
                physical.operatingTemperatureLow = XMLNumber.double(t["Low"])
                physical.operatingTemperatureHigh = XMLNumber.double(t["High"])
            }
        }

        // Models and meshes
        var models: [GDTFModel] = []
        var meshes: [StageMesh] = []
        var materials: [StageMaterial] = []
        for m in ft.child("Models")?.children("Model") ?? [] {
            var model = GDTFModel(name: m["Name"] ?? "", file: XMLNumber.text(m["File"]), primitiveType: XMLNumber.text(m["PrimitiveType"]) ?? "Undefined",
                                  length: XMLNumber.double(m["Length"]) ?? 0, width: XMLNumber.double(m["Width"]) ?? 0,
                                  height: XMLNumber.double(m["Height"]) ?? 0)
            if let file = model.file, loadGeometry {
                if let built = loadModelMesh(model, file: file, zip: zip, typeKey: typeID.uuidString, fileName: fileName, report: &report) {
                    model.meshID = built.mesh.id
                    meshes.append(built.mesh)
                    materials += built.materials
                }
            } else if model.file == nil {
                report.approximated("model", message: "Model “\(model.name)” is a built-in \(model.primitiveType) primitive; drawn as a box until primitives are supported.", source: fileName)
            }
            models.append(model)
        }

        let wheels = ft.child("Wheels")?.children("Wheel") ?? []
        let details = GDTFFixtureDetails(
            dataVersion: dataVersion, shortName: XMLNumber.text(ft["ShortName"]), longName: XMLNumber.text(ft["LongName"]),
            typeDescription: XMLNumber.text(ft["Description"]), physical: physical, models: models, geometries: geometries, modes: modes,
            wheelCount: wheels.count, wheelSlotCount: wheels.reduce(0) { $0 + $1.children("Slot").count })
        let type = GDTFFixtureType(
            id: typeID, gdtfFixtureTypeID: guid, revision: revision, name: name, manufacturer: manufacturer, fileName: fileName,
            modes: modes.map { GDTFFixtureType.Mode(name: $0.name, footprint: $0.footprints.map(\.footprint).max()) },
            details: details)
        report.converted("fixtureType", message: "\(manufacturer) \(name): \(modes.count) mode(s), \(geometryCount) geometries, \(models.count) model(s).", source: fileName)
        return Result(fixtureType: type, meshes: meshes, materials: materials, report: report)
    }

    /// Element names that appear inside geometries but are not geometries themselves.
    private static let nonGeometryElements: Set<String> = ["Break", "Protocol", "PinPatch", "Facet", "SubPhysicalUnit"]

    private func parseGeometry(_ e: XNode, count: inout Int, depth: Int) -> GDTFGeometryNode? {
        guard depth < 64, !Self.nonGeometryElements.contains(e.name), let name = e["Name"] else { return nil }
        count += 1
        var node = GDTFGeometryNode(type: e.name, name: name, model: XMLNumber.text(e["Model"]),
                                    transform: Self.parseMatrix(e["Position"]) ?? .identity)
        if e.name == "Beam" || e["BeamType"] != nil || e["BeamAngle"] != nil {
            var b = GDTFBeam()
            if let v = XMLNumber.text(e["BeamType"]) { b.beamType = v }
            if let v = XMLNumber.double(e["BeamAngle"]) { b.beamAngle = v }
            if let v = XMLNumber.double(e["FieldAngle"]) { b.fieldAngle = v }
            if let v = XMLNumber.double(e["BeamRadius"]) { b.beamRadius = v }
            if let v = XMLNumber.double(e["LuminousFlux"]) { b.luminousFlux = v }
            if let v = XMLNumber.double(e["PowerConsumption"]) { b.powerConsumption = v }
            if let v = XMLNumber.double(e["ColorTemperature"]) { b.colorTemperature = v }
            if let v = XMLNumber.text(e["LampType"]) { b.lampType = v }
            b.throwRatio = XMLNumber.double(e["ThrowRatio"])
            b.rectangleRatio = XMLNumber.double(e["RectangleRatio"])
            node.beam = b
        }
        if e.name == "GeometryReference" { node.referencedGeometry = XMLNumber.text(e["Geometry"]) }
        node.children = e.children.compactMap { parseGeometry($0, count: &count, depth: depth + 1) }
        return node
    }

    /// GDTF matrix text: 4×4, row-major, `{r0}{r1}{r2}{r3}`, translation in the 4th column, metres.
    /// A 3×3 rotation-only form `{r0}{r1}{r2}` is accepted too.
    static func parseMatrix(_ text: String?) -> StageTransform? {
        guard let text else { return nil }
        let rows = text.split(whereSeparator: { $0 == "{" || $0 == "}" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "," }
            .map { $0.split(separator: ",").compactMap { XMLNumber.double(String($0)) } }
        guard rows.count == 4 || rows.count == 3 else { return nil }
        var m = matrix_identity_double4x4
        for (r, row) in rows.enumerated() {
            guard row.count == rows.count else { return nil }
            for (c, v) in row.enumerated() { m[c][r] = v }
        }
        guard m.determinant.isFinite, m.determinant != 0 else { return nil }
        return StageTransform(m)
    }

    // MARK: Footprint

    /// Footprint per GDTF break: the highest DMX offset used in each break. Channels of a geometry
    /// instanced through `GeometryReference` are counted once per reference, shifted by the
    /// reference's `Break@DMXOffset`; a channel with `DMXBreak="Overwrite"` uses the reference's
    /// last break. (R-01 §4.3 marks the general case unverified against real multi-break fixtures.)
    private func modeDetails(_ mode: XNode, topLevel: [String: GDTFGeometryNode], geometryXML: [String: XNode]) -> GDTFModeDetails {
        let rootName = mode["Geometry"] ?? ""
        // GeometryReferences under the mode's root, with their breaks.
        struct Ref { var template: String; var breaks: [(dmxBreak: Int, offset: Int)] }
        var refs: [Ref] = []
        func collect(_ e: XNode, depth: Int) {
            guard depth < 64 else { return }
            if e.name == "GeometryReference", let t = XMLNumber.text(e["Geometry"]) {
                let breaks = e.children("Break").map { b in
                    (min(max(XMLNumber.int(b["DMXBreak"]) ?? 1, 1), 65_536), min(max(XMLNumber.int(b["DMXOffset"]) ?? 1, 1), 65_536))
                }
                refs.append(Ref(template: t, breaks: breaks))
            }
            for c in e.children { collect(c, depth: depth + 1) }
        }
        if let rootXML = geometryXML[rootName] { collect(rootXML, depth: 0) }
        // Geometry name → template it belongs to (for referenced templates only).
        var templateOf: [String: String] = [:]
        for t in Set(refs.map(\.template)) {
            func mark(_ n: GDTFGeometryNode) { templateOf[n.name] = t; n.children.forEach(mark) }
            if let node = topLevel[t] { mark(node) }
        }

        var footprint: [Int: Int] = [:]
        var channelCount = 0
        for ch in mode.child("DMXChannels")?.children("DMXChannel") ?? [] {
            channelCount += 1
            // DMX offsets are small; anything else is damaged data (and must not overflow below).
            let offsets = (ch["Offset"] ?? "").split(separator: ",").compactMap { XMLNumber.int(String($0)) }.filter { (1...65_536).contains($0) }
            guard let highest = offsets.max(), highest > 0 else { continue }   // "None": virtual channel
            let breakText = ch["DMXBreak"]?.trimmingCharacters(in: .whitespaces) ?? "1"
            let isOverwrite = breakText.lowercased() == "overwrite"
            let channelBreak = XMLNumber.int(breakText) ?? 1
            if let geometry = ch["Geometry"], let template = templateOf[geometry] {
                for ref in refs where ref.template == template {
                    let chosen = isOverwrite ? ref.breaks.last : ref.breaks.first { $0.dmxBreak == channelBreak }
                    guard let chosen else { continue }
                    footprint[chosen.dmxBreak] = max(footprint[chosen.dmxBreak] ?? 0, highest + chosen.offset - 1)
                }
            } else {
                let b = isOverwrite ? 1 : channelBreak
                footprint[b] = max(footprint[b] ?? 0, highest)
            }
        }
        return GDTFModeDetails(name: mode["Name"] ?? "", modeDescription: XMLNumber.text(mode["Description"]), geometry: rootName,
                               channelCount: channelCount,
                               footprints: footprint.sorted { $0.key < $1.key }.map { .init(dmxBreak: $0.key, footprint: $0.value) })
    }

    // MARK: Models

    private func loadModelMesh(_ model: GDTFModel, file: String, zip: ZipArchive, typeKey: String, fileName: String,
                               report: inout ImportReport) -> EmbeddedMeshBuilder.Built? {
        // Default level of detail first, then low, then high.
        var candidates: [(path: String, ext: String)] = []
        for folder in ["gltf", "gltf_low", "gltf_high"] {
            candidates.append(("models/\(folder)/\(file).glb", "glb"))
            candidates.append(("models/\(folder)/\(file).gltf", "gltf"))
        }
        for folder in ["3ds", "3ds_low", "3ds_high"] { candidates.append(("models/\(folder)/\(file).3ds", "3ds")) }
        guard let (entry, ext) = candidates.lazy.compactMap({ c in zip.entryIgnoringCase(c.path).map { ($0, c.ext) } }).first else {
            report.lost("model", message: "Model “\(model.name)”: file “\(file)” is not in the archive.", source: fileName)
            return nil
        }
        do {
            let data = try zip.read(entry)
            let asset: MeshAsset
            let conversion: CoordinateConversion
            if ext == "3ds" {
                guard let decoder = meshDecoders["3ds"] else {
                    report.lost("model", message: "Model “\(model.name)”: 3DS meshes are not read yet (\(entry.name)); drawn from its size.", source: fileName)
                    return nil
                }
                asset = try decoder(data, entry.name)
                conversion = CoordinateConversion(from: .threeDSInMVR)
            } else {
                let folder = (entry.name as NSString).deletingLastPathComponent
                asset = try MeshAsset(gltf: data) { uri in try zip.read(named: folder.isEmpty ? uri : "\(folder)/\(uri)") }
                conversion = CoordinateConversion(from: .gltf)
            }
            for w in asset.warnings { report.approximated("model", message: "Model “\(model.name)”: \(w).", source: fileName) }
            var built = EmbeddedMeshBuilder.build(asset, key: ["gdtf", typeKey, "model", model.name], name: "\(model.name)",
                                                  fileName: entry.name, contentHash: EmbeddedMeshBuilder.contentHash(entry), conversion: conversion,
                                                  recentreThreshold: nil)
            if let why = EmbeddedMeshBuilder.implausibility(built) {
                report.lost("model", message: "Model “\(model.name)”: \(entry.name) was not imported: \(why).", source: fileName)
                return nil
            }
            built.mesh = Self.fit(built.mesh, offset: built.offset, to: SIMD3(model.length, model.width, model.height))
            built.offset = .zero
            report.converted("model", source: fileName)
            return built
        } catch {
            report.lost("model", message: "Model “\(model.name)”: \(entry.name) could not be read (\(error)).", source: fileName)
            return nil
        }
    }

    /// Scales a model mesh per axis about its origin so its bounds match the model's size. Axes with no size in the GDTF (0) or a flat mesh are left alone.
    static func fit(_ mesh: StageMesh, offset: SIMD3<Double>, to size: SIMD3<Double>) -> StageMesh {
        var m = mesh
        m.positions = mesh.positions.map { SIMD3<Float>(SIMD3<Double>($0) + offset) }
        guard let b = m.bounds else { return m }
        let extent = SIMD3<Double>(b.max - b.min)
        var scale = SIMD3<Double>(repeating: 1)
        for i in 0..<3 where size[i] > 0 && size[i] <= EmbeddedMeshBuilder.maximumExtent && extent[i] > 1e-9 { scale[i] = size[i] / extent[i] }
        guard scale != SIMD3(repeating: 1) else { return m }
        m.positions = m.positions.map { SIMD3<Float>(SIMD3<Double>($0) * scale) }
        if !m.normals.isEmpty {
            m.normals = m.normals.map { n in
                let v = SIMD3<Double>(n) / scale
                let l = simd_length(v)
                return SIMD3<Float>(l > 0 ? v / l : v)
            }
        }
        return m
    }
}
