import Foundation
import simd
import VisionStageCore

/// Imports ASCII DXF (R12 to R2018) and binary DXF (R12 and R13+) into a document fragment (I-04).
///
/// Mapping:
/// - **Layers** become design layers (ID from the layer name), with colour, on/off, frozen and lock.
/// - **2D entities** (LINE, ARC, CIRCLE, ELLIPSE, LWPOLYLINE, 2D/3D POLYLINE, SPLINE, SOLID,
///   TRACE, LEADER, HATCH outlines) become one ``FreeGeometry`` node each, holding a
///   ``CurveSet`` in the node's local XY plane. The node transform carries the entity's plane
///   (OCS and elevation), so tilted and mirrored entities keep their place. Curve coordinates are
///   metres; transforms carry no scale.
/// - **TEXT, MTEXT and ATTRIB** become ``Annotation`` nodes.
/// - **Named blocks** become symbols; **INSERT** becomes a symbol instance (MINSERT a group of
///   instances). Entities on layer `0` inside a block get no layer, so they take the instance's
///   layer (the core's rule for symbol content). Attribute values go into the instance's
///   `foreignData["dxf.attribute.<TAG>"]`; visible attributes are also child annotations.
/// - **Anonymous blocks** (`*D` dimensions, `*U` …) are expanded inline under a group node.
///   DIMENSION is imported as its geometry.
/// - **3DFACE** entities are batched into one mesh per (container, layer, colour);
///   **polyface and polygon meshes** and **MESH** become one mesh node each.
/// - **Units** come from `$INSUNITS`; without it (R12, or 0 = unitless) the unit is assumed from
///   `$MEASUREMENT` (millimetres unless imperial) and the report warns.
///
/// IDs are deterministic: `DeterministicID` of the file key (the file name, or the format
/// setting `dxf.sourceKey`) and the entity handle (or, without handles, the entity type and its
/// position in its block). Re-importing a changed file updates nodes in place.
///
/// Format settings:
/// - `dxf.sourceKey`: the key for IDs instead of the file name (keeps IDs stable when the
///   file is renamed; must differ between different drawings).
/// - `dxf.importPaperSpace`: `true` to import paper-space entities too (default: skipped).
/// - `dxf.expansionLimit`: the most objects block inserts may create (default 2,000,000; ten
///   times that counting symbol instances). Lower it to fail fast on hostile files.
public struct DXFImporter: Importer {
    public init() {}

    public var formats: [InterchangeFormat] { [.dxf] }

    public static let sourceKeySetting = "dxf.sourceKey"
    public static let importPaperSpaceSetting = "dxf.importPaperSpace"
    public static let expansionLimitSetting = "dxf.expansionLimit"

    public func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                           progress: ProgressReporter) async throws -> ImportResult {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return try Self.importData(data, fileName: url.lastPathComponent, format: format, options: options, progress: progress)
    }

    /// Imports DXF bytes (for tests and for callers that already hold the data).
    public static func importData(_ data: Data, fileName: String, format: InterchangeFormat = .dxf,
                                  options: ImportOptions = ImportOptions(),
                                  progress: ProgressReporter = .none) throws -> ImportResult {
        guard data.count < Int(Int32.max) else {
            throw InterchangeError.unsupported("DXF files larger than 2 GB")
        }
        let readProgress = progress.subrange(0...0.3)
        let tokens = try DXFTokens.tokenize(data) { try readProgress.report($0 * 0.8, phase: "Reading DXF") }
        guard !tokens.pairs.isEmpty else {
            throw InterchangeError.malformed(fileName: fileName, reason: tokens.stopReason ?? "the file is empty")
        }
        let file = try DXFFile.read(tokens) { try readProgress.report(0.8 + $0 * 0.2, phase: "Reading DXF") }
        guard file.sawEntitiesSection || !file.blocks.isEmpty || !file.layers.isEmpty || file.version != nil else {
            throw InterchangeError.malformed(fileName: fileName, reason: tokens.stopReason ?? "no DXF sections were found")
        }
        let converter = DXFConverter(file: file, fileName: fileName, format: format, options: options)
        try converter.run(progress: progress.subrange(0.3...1))
        return ImportResult(fragment: converter.fragment, report: converter.report)
    }

    /// `$INSUNITS` codes (DXF reference) as units; nil for 0 (unitless) and unknown codes.
    public static func unit(forINSUNITS code: Int) -> LinearUnit? {
        switch code {
        case 1: .inch
        case 2: .foot
        case 3: LinearUnit(metresPerUnit: 1609.344, name: "mi")
        case 4: .millimetre
        case 5: .centimetre
        case 6: .metre
        case 7: .kilometre
        case 8: LinearUnit(metresPerUnit: 2.54e-8, name: "µin")
        case 9: LinearUnit(metresPerUnit: 2.54e-5, name: "mil")
        case 10: .yard
        case 11: LinearUnit(metresPerUnit: 1e-10, name: "Å")
        case 12: LinearUnit(metresPerUnit: 1e-9, name: "nm")
        case 13: LinearUnit(metresPerUnit: 1e-6, name: "µm")
        case 14: .decimetre
        case 15: LinearUnit(metresPerUnit: 10, name: "dam")
        case 16: LinearUnit(metresPerUnit: 100, name: "hm")
        case 17: LinearUnit(metresPerUnit: 1e9, name: "Gm")
        case 21: LinearUnit(metresPerUnit: 1200.0 / 3937.0, name: "ft (US survey)")
        case 22: LinearUnit(metresPerUnit: 100.0 / 3937.0, name: "in (US survey)")
        case 23: LinearUnit(metresPerUnit: 3600.0 / 3937.0, name: "yd (US survey)")
        case 24: LinearUnit(metresPerUnit: 6336000.0 / 3937.0, name: "mi (US survey)")
        default: nil
        }
    }
}

// MARK: - Converter

/// Where entities are being placed: the scene, a symbol, or under a node (inline blocks).
private struct DXFContainer {
    var parent: NodeParent
    /// The block base point, subtracted from content coordinates (source units).
    var base: SIMD3<Double> = .zero
    /// ID path components for content expanded inline (one per expansion level).
    var idPath: [String] = []
    var inSymbol = false
    /// The layer for entities on layer `0`: the `0` layer in the scene, the instance's layer for
    /// inline expansions, nil (inherit) in symbols.
    var layerZero: LayerID?
    /// What BYBLOCK colours resolve to (nil: inherit).
    var byBlockColour: DXFColour?
    /// Key for 3DFACE batches and handle-less ordinals.
    var key: String
    /// Block names being expanded, for cycle detection.
    var stack: [String] = []
    /// Content of a dimension block (its definition POINTs are not drawn).
    var isDimension = false
    /// Inside an expansion whose cost was already charged to the expansion budget.
    var isCharged = false
}

/// What expanding a block costs: nodes created inline, and objects drawn counting each symbol
/// instance's content (see ``DXFConverter/inlineBudget``). Sums saturate.
private struct ExpansionCost {
    var inline = 0
    var expanded = 0

    /// The cost of `cells` inserts of a block with this content cost: an anonymous block is
    /// expanded inline (a group plus its content per cell); a named one is one instance per cell.
    func inline(of cells: Int, anonymous: Bool) -> ExpansionCost {
        let perCell = anonymous ? DXFConverter.saturatingSum(inline, 1) : 1
        return ExpansionCost(inline: DXFConverter.saturatingProduct(cells, perCell),
                             expanded: DXFConverter.saturatingProduct(cells, max(expanded, 1)))
    }
}

private struct FaceBatch {
    var nodeID: NodeID
    var meshID: MeshID
    var name: String
    var positions: [SIMD3<Double>] = []
    var indices: [UInt32] = []
    var rgb: Int?
    var count = 0
}

private final class DXFConverter {
    let file: DXFFile
    let fileName: String
    let options: ImportOptions
    var report: ImportReport
    var fragment = StageDocument()

    let fileKey: String
    let conversion: CoordinateConversion
    /// Metres per source unit (with any extra scale).
    let s: Double
    let importPaperSpace: Bool

    var layerIDs: [String: LayerID] = [:]
    var layerColours: [String: DXFColour] = [:]
    var blocks: [String: DXFBlockDef] = [:]
    var symbolIDs: [String: SymbolID] = [:]
    var builtSymbols = Set<String>()
    var usedKeys = Set<String>()
    var ordinals: [String: Int] = [:]
    var faceBatches: [String: FaceBatch] = [:]
    var faceBatchOrder: [String] = []
    var materialIDs: [Int: MaterialID] = [:]
    var missingHandles = 0
    var duplicateHandles = 0
    var processed = 0
    var totalEntities = 1
    var progress: ProgressReporter = .none

    /// Nodes not inserted (out-of-range numbers, or under a node that was not inserted).
    var droppedIDs = Set<NodeID>()
    /// Expansion budget (review-01 #2): nested anonymous blocks and MINSERT arrays multiply, so a
    /// few hundred bytes can ask for billions of objects. `inline` counts nodes created here;
    /// `expanded` also counts symbol content once per instance (what the plan and 3D view draw).
    static let defaultInlineBudget = 2_000_000
    let inlineBudget: Int
    var expandedBudget: Int { inlineBudget * 10 }
    var inlineUsed = 0, expandedUsed = 0
    var budgetSkippedInserts = 0, budgetSkippedObjects = 0
    var blockCosts: [String: ExpansionCost] = [:]

    init(file: DXFFile, fileName: String, format: InterchangeFormat, options: ImportOptions) {
        self.file = file
        self.fileName = fileName
        self.options = options
        self.report = ImportReport(formatID: format.id, sourceName: fileName)
        self.fileKey = options.formatSettings[DXFImporter.sourceKeySetting] ?? fileName
        self.importPaperSpace = options.boolSetting(DXFImporter.importPaperSpaceSetting) ?? false
        let limit = options.formatSettings[DXFImporter.expansionLimitSetting].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        self.inlineBudget = min(max(limit ?? Self.defaultInlineBudget, 0), Self.defaultInlineBudget)

        let fileUnit = file.insUnits.flatMap(DXFImporter.unit(forINSUNITS:))
        let fallbackUnit: LinearUnit = file.measurement == 0 ? .inch : .millimetre
        let resolved = options.resolveSourceSpace(fileUnit: fileUnit, fileUpAxis: .z,
                                                  fallback: SourceSpace(unit: fallbackUnit, upAxis: .z))
        report.sourceSpace = resolved
        report.notes += resolved.notes
        self.conversion = resolved.conversion
        self.s = conversion.scale
    }

    // MARK: Run

    func run(progress: ProgressReporter) throws {
        self.progress = progress
        let version = file.version ?? "unknown"
        report.note("DXF version \(version) (\(DXFConverter.releaseName(version)))\(file.tokens.isBinary ? ", binary" : "").")
        if let stop = file.tokens.stopReason {
            report.note("The file is damaged: \(stop). Everything before that point was imported.", severity: .warning)
        } else if !file.sawEOF {
            report.note("The file has no EOF marker; it may be truncated.", severity: .warning)
        }
        if let code = file.insUnits, code != 0, DXFImporter.unit(forINSUNITS: code) == nil {
            report.note("$INSUNITS = \(code) is not a length unit VisionStage knows; the unit was assumed.", severity: .warning)
        }

        for block in file.blocks { blocks[block.name.uppercased()] = block }
        for layer in file.layers { addLayer(layer) }
        totalEntities = max(1, file.entities.count)

        // Model space; also the content of the model-space block if the ENTITIES section is empty
        // (some writers put everything there).
        let layerZero = layerID(named: "0")
        let scene = DXFContainer(parent: .scene, layerZero: layerZero, byBlockColour: nil, key: "scene")
        var modelSpace = file.entities
        if modelSpace.isEmpty, let ms = file.blocks.first(where: { $0.name.uppercased() == "*MODEL_SPACE" }) {
            modelSpace = ms.entities
        }
        for record in modelSpace { try convert(record, in: scene) }
        try finishFaceBatches()

        let unused = file.blocks.filter { !$0.isLayout && !$0.isAnonymous && !builtSymbols.contains($0.name.uppercased()) }
        if !unused.isEmpty {
            report.note("\(unused.count) block definition(s) not used in model space were not imported.")
        }
        if missingHandles > 0 {
            report.note("\(missingHandles) entities have no handle; their IDs come from their order in the file, so editing the drawing may make a re-import duplicate them.", severity: .warning)
        }
        if duplicateHandles > 0 {
            report.note("\(duplicateHandles) entities repeat a handle already used; they were given new IDs.", severity: .warning)
        }
        if budgetSkippedInserts > 0 {
            report.note("\(budgetSkippedInserts) block insert(s) were skipped: expanding them would have created more than \(inlineBudget) objects (\(expandedBudget) counting symbol instances); about \(budgetSkippedObjects) objects were dropped.", severity: .warning)
        }
        if !file.tokens.unusableNumbers.isEmpty {
            report.note("\(file.tokens.unusableNumbers.count) value(s) in the file are not usable numbers (NaN, infinity or out of range); they were read as 0 or the nearest usable value.", severity: .warning)
        }
        report.note("Linetypes, lineweights, text styles and plot settings are not imported.")
        try progress.report(1, phase: "Converting entities")
    }

    static func releaseName(_ v: String) -> String {
        switch v {
        case "AC1006": "R10"
        case "AC1009": "R11/R12"
        case "AC1012": "R13"
        case "AC1014": "R14"
        case "AC1015": "AutoCAD 2000"
        case "AC1018": "AutoCAD 2004"
        case "AC1021": "AutoCAD 2007"
        case "AC1024": "AutoCAD 2010"
        case "AC1027": "AutoCAD 2013"
        case "AC1032": "AutoCAD 2018"
        default: "unrecognised version"
        }
    }

    // MARK: Layers

    func addLayer(_ def: DXFLayerDef) {
        let key = def.name.uppercased()
        guard layerIDs[key] == nil else { return }
        let id: LayerID = DeterministicID.make("dxf", fileKey, "layer", key)
        let rgb = def.colour.rgb
        let colour = rgb.flatMap { $0 == 0xFFFFFF && def.colour == .aci(7) ? nil : DXFColourTable.stageColor(rgb: $0) }
        fragment.layers.append(DesignLayer(id: id, name: def.name, isVisible: !(def.isOff || def.isFrozen),
                                           isLocked: def.isLocked, color: colour))
        layerIDs[key] = id
        layerColours[key] = def.colour
        report.converted("layer")
    }

    func layerID(named name: String) -> LayerID {
        let key = name.uppercased()
        if let id = layerIDs[key] { return id }
        addLayer(DXFLayerDef(name: name, colour: .aci(7), isOff: false, isFrozen: false, isLocked: false))
        if key != "0" { report.note("Layer “\(name)” is used but not defined in the layer table; it was created.") }
        return layerIDs[key]!
    }

    /// The layer of an entity in a container (layer `0` follows the container's rule).
    func resolveLayer(_ v: DXFView, in c: DXFContainer) -> LayerID? {
        let name = v.layerName
        if name == "0" { return c.layerZero }
        return layerID(named: name)
    }

    /// The stroke colour for an entity: nil for BYLAYER, BYBLOCK without a block colour, and ACI 7.
    func strokeColour(_ v: DXFView, in c: DXFContainer) -> StageColor? {
        var colour = v.colour
        if colour == .byBlock { colour = c.byBlockColour ?? .byLayer }
        if colour == .aci(7) { return nil }
        return colour.rgb.map(DXFColourTable.stageColor(rgb:))
    }

    /// The colour of an entity resolved through BYLAYER (meshes do not inherit layer colours).
    func resolvedRGB(_ v: DXFView, in c: DXFContainer) -> Int? {
        var colour = v.colour
        if colour == .byBlock { colour = c.byBlockColour ?? .byLayer }
        if colour == .byLayer {
            let name = v.layerName
            if name == "0", c.inSymbol { return nil }
            colour = layerColours[name.uppercased()] ?? .byLayer
        }
        return colour.rgb
    }

    func material(rgb: Int?) -> MaterialID? {
        guard let rgb else { return nil }
        if let id = materialIDs[rgb] { return id }
        let hex = String(format: "%06X", rgb)
        let id: MaterialID = DeterministicID.make("dxf", "colour", hex)
        fragment.materials.upsert(StageMaterial(id: id, name: "DXF #\(hex)", baseColor: DXFColourTable.stageColor(rgb: rgb), roughness: 0.8))
        materialIDs[rgb] = id
        return id
    }

    // MARK: IDs

    /// A stable key for an entity: its handle, or its type and position in the container.
    func entityKey(_ v: DXFView, type: String, in c: DXFContainer) -> String {
        var key: String
        if let handle = v.handle {
            key = handle.uppercased()
        } else {
            let n = ordinals[c.key + type, default: 0]
            ordinals[c.key + type] = n + 1
            key = "#\(c.key):\(type):\(n)"
            missingHandles += 1
        }
        let full = (c.idPath + [key]).joined(separator: "/")
        if !usedKeys.insert(full).inserted {
            duplicateHandles += 1
            var n = 2
            while !usedKeys.insert(full + "~\(n)").inserted { n += 1 }
            key += "~\(n)"
        }
        return key
    }

    func nodeID(_ key: String, in c: DXFContainer, suffix: [String] = []) -> NodeID {
        NodeID(DeterministicID.uuid(name: (["dxf", fileKey, "entity"] + c.idPath + [key] + suffix).joined(separator: "\u{1F}")))
    }

    // MARK: Transforms

    /// A node transform for a planar frame given in container coordinates (source units).
    /// The node's local curve coordinates are source × `s`.
    func place(_ frame: simd_double4x4, in c: DXFContainer) -> StageTransform {
        let m = DXFGeometry.translation(-c.base) * frame
        return StageTransform(conversion.matrix * m * simd_double4x4(diagonal: SIMD4(1 / s, 1 / s, 1 / s, 1)))
    }

    /// A node transform for an instance whose content is already in model space.
    func placeInstance(_ t: simd_double4x4, in c: DXFContainer) -> StageTransform {
        conversion.transform(StageTransform(DXFGeometry.translation(-c.base) * t))
    }

    // MARK: Nodes

    /// Inserts a node unless its numbers break ``ModelLimits`` (NaN, infinite or absurdly large
    /// coordinates, scales, angles: a damaged file) or its parent was not inserted. Every node
    /// the importer makes goes through here, so nothing it adds can trap the plan or the renderer.
    @discardableResult
    func insertChecked(_ node: StageNode, into parent: NodeParent, type: String, source: String?) throws -> Bool {
        if case .node(let p) = parent, droppedIDs.contains(p) {
            droppedIDs.insert(node.id)
            return false
        }
        guard StageDocument.numberRepairs(for: node).isEmpty else {
            droppedIDs.insert(node.id)
            report.lost("entity.\(type)", message: "\(node.name) has coordinates, sizes or angles that are not finite numbers or are far too large; not imported", source: source)
            return false
        }
        try fragment.insert(node, into: parent)
        return true
    }

    @discardableResult
    func addNode(_ v: DXFView, key: String, name: String, kind: NodeKind, transform: StageTransform,
                 in c: DXFContainer, layer: LayerID?? = nil, type: String) throws -> NodeID {
        let id = nodeID(key, in: c)
        var foreign: [String: String] = [:]
        if let handle = v.handle { foreign["dxf.handle"] = handle }
        let node = StageNode(id: id, name: name, kind: kind, transform: transform,
                             layerID: layer ?? resolveLayer(v, in: c), isVisible: !v.isInvisible, foreignData: foreign)
        try insertChecked(node, into: c.parent, type: type, source: v.handle)
        return id
    }

    func addCurves(_ v: DXFView, type: String, name: String, curves: [Curve2D], frame: simd_double4x4,
                   in c: DXFContainer, fill: Bool = false) throws {
        guard !curves.isEmpty else {
            report.lost("entity.\(type)", message: "\(name) has no drawable geometry", source: v.handle)
            return
        }
        let key = entityKey(v, type: type, in: c)
        let stroke = strokeColour(v, in: c)
        // Lineweight 370 in hundredths of a millimetre; negative values are BYLAYER, BYBLOCK or default.
        let weight = v.int(370).flatMap { $0 > 0 ? Double($0) / 100 : nil }
        let set = CurveSet(curves: curves, strokeColor: stroke, fillColor: fill ? (stroke ?? resolvedRGB(v, in: c).map(DXFColourTable.stageColor(rgb:)) ?? .gray) : nil,
                           lineWeight: weight)
        try addNode(v, key: key, name: name, kind: .geometry(FreeGeometry(curves: set)), transform: place(frame, in: c), in: c, type: type)
        if let t = v.double(39), t != 0 {
            report.approximated("thickness", message: "\(name): thickness \(t) ignored (drawn flat)", source: v.handle)
        }
    }

    // MARK: Entities

    func tick() throws {
        processed += 1
        if processed & 4095 == 0 {
            try progress.report(min(Double(processed) / Double(totalEntities), 0.99), phase: "Converting entities")
        }
    }

    func convert(_ record: DXFRecord, in c: DXFContainer) throws {
        try tick()
        let v = file.view(record)
        let type = record.type
        if v.isPaperSpace, !importPaperSpace {
            report.lost("paperSpace", message: "Paper-space entities (sheet layouts) are not imported", source: nil)
            return
        }
        switch type {
        case "LINE": try line(v, in: c)
        case "POINT":
            if !c.isDimension { report.lost("entity.POINT", message: "Points are not imported", source: v.handle) }
        case "CIRCLE":
            let centre = v.point(10)
            try addCurves(v, type: type, name: "Circle", curves: [.circle(center: SIMD2(centre.x, centre.y) * s, radius: v.double(40, default: 0) * s)],
                          frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: centre.z), in: c)
            report.converted("entity.CIRCLE")
        case "ARC":
            let centre = v.point(10)
            try addCurves(v, type: type, name: "Arc",
                          curves: [Curve2D.arc(center: SIMD2(centre.x, centre.y) * s, radius: v.double(40, default: 0) * s,
                                               startAngle: v.double(50, default: 0), endAngle: v.double(51, default: 360)).withReducedAngles],
                          frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: centre.z), in: c)
            report.converted("entity.ARC")
        case "ELLIPSE": try ellipse(v, in: c)
        case "LWPOLYLINE": try lwpolyline(v, in: c)
        case "POLYLINE": try polyline(record, v, in: c)
        case "SPLINE": try spline(v, in: c)
        case "SOLID", "TRACE":
            let pts = [v.point(10), v.point(11), v.point(13), v.point(12)]
            var flat = pts.map { SIMD2($0.x, $0.y) * s }
            if simd_distance(flat[2], flat[3]) < 1e-12 { flat.remove(at: 2) }
            try addCurves(v, type: type, name: type == "SOLID" ? "Solid" : "Trace", curves: [.polyline(points: flat, isClosed: true)],
                          frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: pts[0].z), in: c, fill: true)
            report.converted("entity.\(type)")
        case "TEXT": try text(v, in: c)
        case "MTEXT": try mtext(v, in: c)
        case "INSERT": try insert(record, v, in: c)
        case "DIMENSION", "ARC_DIMENSION", "LARGE_RADIAL_DIMENSION": try dimension(v, type: type, in: c)
        case "HATCH": try hatch(v, in: c)
        case "3DFACE": try face(v, in: c)
        case "MESH": try mesh(v, in: c)
        case "LEADER": try leader(v, in: c)
        case "ATTDEF":
            report.converted("entity.ATTDEF", count: 0)   // templates; the inserts carry the values
        case "VIEWPORT":
            report.lost("entity.VIEWPORT", message: "Viewports (sheet layouts) are not imported", source: v.handle)
        case "3DSOLID", "BODY", "REGION", "SURFACE", "EXTRUDEDSURFACE", "LOFTEDSURFACE", "REVOLVEDSURFACE", "SWEPTSURFACE",
             "PLANESURFACE", "NURBSURFACE":
            report.lost("entity.\(type)", message: "\(type) is an ACIS solid or surface, which DXF import cannot convert; export it as a mesh (3DFACE, polyface or MESH)", source: v.handle)
        default:
            report.lost("entity.\(type)", message: "\(type) entities are not supported", source: v.handle)
        }
    }

    func line(_ v: DXFView, in c: DXFContainer) throws {
        let a = v.point(10), b = v.point(11)
        let tol = max(simd_length(b - a), 1) * 1e-12
        if abs(a.z - b.z) <= tol {
            try addCurves(v, type: "LINE", name: "Line", curves: [.line(start: SIMD2(a.x, a.y) * s, end: SIMD2(b.x, b.y) * s)],
                          frame: DXFGeometry.translation(SIMD3(0, 0, a.z)), in: c)
        } else {
            // A sloped line: a frame whose X axis runs along it.
            try addCurves(v, type: "LINE", name: "Line", curves: [.line(start: .zero, end: SIMD2(simd_length(b - a) * s, 0))],
                          frame: lineFrame(a, b), in: c)
        }
        report.converted("entity.LINE")
    }

    func lineFrame(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double4x4 {
        let x = simd_normalize(b - a)
        var z = simd_cross(x, SIMD3(0, 0, 1))
        z = simd_length(z) < 1e-9 ? SIMD3(0, -1, 0) : simd_normalize(z)
        let y = simd_cross(z, x)
        return DXFGeometry.matrix(simd_double3x3(columns: (x, y, z)), a)
    }

    func ellipse(_ v: DXFView, in c: DXFContainer) throws {
        let centre = v.point(10), majorEnd = v.point(11)
        let ratio = v.double(40, default: 1)
        let a = simd_length(majorEnd)
        guard a > 0 else { report.lost("entity.ELLIPSE", message: "Ellipse with a zero axis", source: v.handle); return }
        let z = v.extrusion
        let x = simd_normalize(majorEnd - z * simd_dot(majorEnd, z))
        let y = simd_cross(z, x)
        let frame = DXFGeometry.matrix(simd_double3x3(columns: (x, y, z)), centre)
        let t0 = v.double(41, default: 0), t1 = v.double(42, default: 2 * .pi)
        let full = abs((t1 - t0) - 2 * .pi) < 1e-9 || abs(t1 - t0) < 1e-12
        let pts = DXFGeometry.ellipseBezier(centre: .zero, major: SIMD2(a * s, 0), ratio: ratio, t0: full ? 0 : t0, t1: full ? 2 * .pi : t1)
        try addCurves(v, type: "ELLIPSE", name: "Ellipse", curves: [.cubicBezier(points: pts, isClosed: full)], frame: frame, in: c)
        report.approximated("entity.ELLIPSE", message: "Ellipses are drawn as Bézier curves (within 0.03 %)", source: v.handle)
    }

    func lwpolyline(_ v: DXFView, in c: DXFContainer) throws {
        var pts: [SIMD2<Double>] = []
        var bulges: [Double] = []
        var hasWidth = false
        for p in v.pairs.dropFirst() {
            switch p.code {
            case 10: pts.append(SIMD2(file.tokens.double(p), 0)); bulges.append(0)
            case 20: if !pts.isEmpty { pts[pts.count - 1].y = file.tokens.double(p) }
            case 42: if !bulges.isEmpty { bulges[bulges.count - 1] = file.tokens.double(p) }
            case 40, 41, 43: if file.tokens.double(p) != 0 { hasWidth = true }
            default: break
            }
        }
        let closed = (v.int(70) ?? 0) & 1 != 0
        let curves = DXFGeometry.bulgeCurves(points: pts, bulges: bulges, closed: closed, scale: s)
        try addCurves(v, type: "LWPOLYLINE", name: "Polyline", curves: curves,
                      frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: v.double(38, default: 0)), in: c)
        if hasWidth {
            report.approximated("entity.LWPOLYLINE", message: "Polyline width is not imported (drawn as a centre line)", source: v.handle)
        } else if !curves.isEmpty {
            report.converted("entity.LWPOLYLINE")
        }
    }

    func polyline(_ record: DXFRecord, _ v: DXFView, in c: DXFContainer) throws {
        let flags = v.int(70) ?? 0
        let vertices = record.children.map { file.view($0) }
        if flags & 64 != 0 { return try polyface(v, vertices: vertices, in: c) }
        if flags & 16 != 0 { return try polygonMesh(v, flags: flags, vertices: vertices, in: c) }
        // Spline-fit polylines list the frame (flag 16) and the fitted vertices (flag 8); draw the fit.
        let drawn = vertices.filter { (($0.int(70) ?? 0) & 16) == 0 }
        let closed = flags & 1 != 0
        if flags & 8 != 0 {
            try polyline3D(v, type: "POLYLINE", points: drawn.map { $0.point(10) }, closed: closed, in: c)
            report.converted("entity.POLYLINE")
            return
        }
        let elevation = v.point(10).z
        let pts = drawn.map { p -> SIMD2<Double> in let q = p.point(10); return SIMD2(q.x, q.y) }
        let bulges = drawn.map { $0.double(42, default: 0) }
        let widths = v.double(40, default: 0) != 0 || v.double(41, default: 0) != 0
            || drawn.contains { $0.double(40, default: 0) != 0 || $0.double(41, default: 0) != 0 }
        let curves = DXFGeometry.bulgeCurves(points: pts, bulges: bulges, closed: closed, scale: s)
        try addCurves(v, type: "POLYLINE", name: "Polyline", curves: curves,
                      frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: elevation), in: c)
        if widths {
            report.approximated("entity.POLYLINE", message: "Polyline width is not imported (drawn as a centre line)", source: v.handle)
        } else if flags & 6 != 0 {
            report.approximated("entity.POLYLINE", message: "Curve- or spline-fit polyline drawn through its fitted vertices", source: v.handle)
        } else if !curves.isEmpty {
            report.converted("entity.POLYLINE")
        }
    }

    /// A polyline in 3D (WCS points): one node in the points' plane, or, if they are not planar,
    /// a group of straight segments.
    func polyline3D(_ v: DXFView, type: String, points: [SIMD3<Double>], closed: Bool, in c: DXFContainer) throws {
        guard points.count >= 2 else {
            report.lost("entity.\(type)", message: "\(type) with fewer than two points", source: v.handle); return
        }
        if let frame = DXFGeometry.planeFrame(for: points) {
            let local = points.map { p -> SIMD2<Double> in let q = DXFGeometry.toLocal(p, frame: frame); return SIMD2(q.x, q.y) * s }
            try addCurves(v, type: type, name: "3D polyline", curves: [.polyline(points: local, isClosed: closed)], frame: frame, in: c)
            return
        }
        let key = entityKey(v, type: type, in: c)
        // The group carries the block-base offset; segments are placed in container coordinates.
        let group = try addNode(v, key: key, name: "3D polyline", kind: .group,
                                transform: placeInstance(matrix_identity_double4x4, in: c), in: c, type: type)
        let layer = resolveLayer(v, in: c)
        let local = DXFContainer(parent: .node(group), key: c.key)
        let stroke = strokeColour(v, in: c)
        let n = closed ? points.count : points.count - 1
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % points.count]
            guard simd_distance(a, b) > 0 else { continue }
            let id = nodeID(key, in: c, suffix: ["segment", String(i)])
            let node = StageNode(id: id, name: "Segment \(i + 1)",
                                 kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(simd_distance(a, b) * s, 0))], strokeColor: stroke))),
                                 transform: place(lineFrame(a, b), in: local), layerID: layer)
            try insertChecked(node, into: local.parent, type: type, source: v.handle)
        }
    }

    func spline(_ v: DXFView, in c: DXFContainer) throws {
        var data = DXFGeometry.SplineData(degree: v.int(71) ?? 3, knots: [], controlPoints: [], weights: [], fitPoints: [],
                                          isClosed: (v.int(70) ?? 0) & 1 != 0)
        for p in v.pairs.dropFirst() {
            let value = { self.file.tokens.double(p) }
            switch p.code {
            case 40: data.knots.append(value())
            case 41: data.weights.append(value())
            case 10: data.controlPoints.append(SIMD3(value(), 0, 0))
            case 20: if !data.controlPoints.isEmpty { data.controlPoints[data.controlPoints.count - 1].y = value() }
            case 30: if !data.controlPoints.isEmpty { data.controlPoints[data.controlPoints.count - 1].z = value() }
            case 11: data.fitPoints.append(SIMD3(value(), 0, 0))
            case 21: if !data.fitPoints.isEmpty { data.fitPoints[data.fitPoints.count - 1].y = value() }
            case 31: if !data.fitPoints.isEmpty { data.fitPoints[data.fitPoints.count - 1].z = value() }
            default: break
            }
        }
        guard let (points, exact) = DXFGeometry.splineToBezier(data) else {
            report.lost("entity.SPLINE", message: "Spline without usable control or fit points", source: v.handle); return
        }
        let normal: SIMD3<Double>? = v.hasCode(210) ? v.extrusion : nil
        guard let frame = DXFGeometry.planeFrame(for: points, preferredNormal: normal) ?? DXFGeometry.planeFrame(for: points) else {
            // Non-planar: Curve2D is planar, so draw the spline as a 3D polyline through samples.
            let samples = exact ? sampleBezier3D(points) : points
            try polyline3D(v, type: "SPLINE", points: samples, closed: false, in: c)
            report.approximated("entity.SPLINE", message: "Non-planar spline drawn as straight segments", source: v.handle)
            return
        }
        let local = points.map { p -> SIMD2<Double> in let q = DXFGeometry.toLocal(p, frame: frame); return SIMD2(q.x, q.y) * s }
        let closed = data.isClosed && simd_distance(points.first!, points.last!) < 1e-9 * max(1, simd_length(points.first!))
        let curve: Curve2D = exact ? .cubicBezier(points: local, isClosed: closed) : .polyline(points: local, isClosed: closed)
        try addCurves(v, type: "SPLINE", name: "Spline", curves: [curve], frame: frame, in: c)
        if exact {
            report.converted("entity.SPLINE")
        } else {
            report.approximated("entity.SPLINE", message: data.controlPoints.isEmpty
                                ? "Spline defined only by fit points drawn as a polyline through them"
                                : "Rational or high-degree spline drawn as a polyline (16 points per span)", source: v.handle)
        }
    }

    func sampleBezier3D(_ pts: [SIMD3<Double>]) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = [pts[0]]
        var i = 0
        while i + 3 < pts.count {
            let p0 = pts[i], p1 = pts[i + 1], p2 = pts[i + 2], p3 = pts[i + 3]
            for k in 1...16 {
                let t = Double(k) / 16, u = 1 - t
                out.append(p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t))
            }
            i += 3
        }
        return out
    }

    // MARK: Text

    func text(_ v: DXFView, in c: DXFContainer, type: String = "TEXT", key: String? = nil, parent: DXFContainer? = nil,
              relativeTo: simd_double4x4? = nil) throws {
        let v = v.truncatedAtEmbeddedObject()
        let raw = v.string(1) ?? ""
        let string = DXFText.decodeSpecialCodes(raw)
        let first = v.point(10)
        let h = v.int(72) ?? 0, vj = v.int(73) ?? 0
        let anchor = (h != 0 || vj != 0) && v.hasCode(11) ? v.point(11) : first
        let frame = DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: 0) * DXFGeometry.translation(anchor)
            * DXFGeometry.rotationZ(degrees: v.double(50, default: 0))
        let annotation = Annotation(text: string, textHeight: v.double(40, default: 1) * s)
        let key = key ?? entityKey(v, type: type, in: c)
        let target = parent ?? c
        let transform: StageTransform
        if let relativeTo {
            transform = StageTransform(conversion.matrix * (relativeTo.inverse * frame) * simd_double4x4(diagonal: SIMD4(1 / s, 1 / s, 1 / s, 1)))
        } else {
            transform = place(frame, in: c)
        }
        let id = nodeID(key, in: c)
        var foreign: [String: String] = [:]
        if let handle = v.handle { foreign["dxf.handle"] = handle }
        if type == "ATTRIB", let tag = v.name(2) { foreign["dxf.attributeTag"] = tag }
        let node = StageNode(id: id, name: string.isEmpty ? "Text" : String(string.prefix(40)), kind: .annotation(annotation),
                             transform: transform, layerID: resolveLayer(v, in: c), isVisible: !v.isInvisible, foreignData: foreign)
        try insertChecked(node, into: target.parent, type: type, source: v.handle)
        report.converted("entity.\(type)")
    }

    func mtext(_ v: DXFView, in c: DXFContainer) throws {
        let v = v.truncatedAtEmbeddedObject()
        var raw = ""
        for p in v.pairs.dropFirst() where p.code == 3 { raw += file.string(p) }
        raw += v.string(1) ?? ""
        let string = DXFText.plainMText(raw)
        let z = v.extrusion
        let x: SIMD3<Double>
        if v.hasCode(11) {
            let d = v.point(11)
            let projected = d - z * simd_dot(d, z)
            x = simd_length(projected) > 1e-12 ? simd_normalize(projected) : DXFGeometry.ocsBasis(z).columns.0
        } else {
            let basis = DXFGeometry.ocsBasis(z)
            // Degrees, as AutoCAD writes it (the DXF reference says radians; ezdxf documents the error).
            let angle = v.double(50, default: 0) * .pi / 180
            x = basis.columns.0 * cos(angle) + basis.columns.1 * sin(angle)
        }
        let frame = DXFGeometry.matrix(simd_double3x3(columns: (x, simd_cross(z, x), z)), v.point(10))
        let key = entityKey(v, type: "MTEXT", in: c)
        try addNode(v, key: key, name: string.isEmpty ? "Text" : String(string.prefix(40)),
                    kind: .annotation(Annotation(text: string, textHeight: v.double(40, default: 1) * s)), transform: place(frame, in: c), in: c,
                    type: "MTEXT")
        report.converted("entity.MTEXT")
    }

    // MARK: Expansion budget

    static func saturatingSum(_ a: Int, _ b: Int) -> Int {
        let (r, o) = a.addingReportingOverflow(b)
        return o ? Int.max : r
    }

    static func saturatingProduct(_ a: Int, _ b: Int) -> Int {
        let (r, o) = max(a, 0).multipliedReportingOverflow(by: max(b, 0))
        return o ? Int.max : r
    }

    /// The cost of expanding one copy of `block`'s content, memoised per block. Nesting past the
    /// importer's depth limit and self-references count nothing (they are skipped when converted).
    func blockCost(_ block: DXFBlockDef, depth: Int, visiting: Set<String> = []) -> ExpansionCost {
        let upper = block.name.uppercased()
        if let cost = blockCosts[upper] { return cost }
        guard depth < 32, !visiting.contains(upper) else { return ExpansionCost() }
        let visiting = visiting.union([upper])
        var total = ExpansionCost()
        // Named blocks inserted here become symbols, built once (inside a symbol definition nothing
        // is charged, so their content must be counted here, once per distinct block).
        var namedChildren: [String: DXFBlockDef] = [:]
        for record in block.entities {
            var cost = ExpansionCost(inline: 1, expanded: 1)
            if record.type == "INSERT" || record.type == "DIMENSION" {
                let v = file.view(record)
                if let child = v.name(2).flatMap({ blocks[$0.uppercased()] }), !child.isXref {
                    let isInsert = record.type == "INSERT"
                    let anonymous = child.isAnonymous || !isInsert
                    let cells = isInsert ? Self.saturatingProduct(max(1, v.int(70) ?? 1), max(1, v.int(71) ?? 1)) : 1
                    cost = blockCost(child, depth: depth + 1, visiting: visiting).inline(of: cells, anonymous: anonymous)
                    if cells > 1 { cost.inline = Self.saturatingSum(cost.inline, 1) }
                    if !anonymous { namedChildren[child.name.uppercased()] = child }
                }
            }
            total.inline = Self.saturatingSum(total.inline, cost.inline)
            total.expanded = Self.saturatingSum(total.expanded, cost.expanded)
            if total.inline == .max && total.expanded == .max { break }
        }
        for (_, child) in namedChildren.sorted(by: { $0.key < $1.key }) {
            total.inline = Self.saturatingSum(total.inline, blockCost(child, depth: depth + 1, visiting: visiting).inline)
        }
        blockCosts[upper] = total
        return total
    }

    /// Charges an expansion to the budget; false (and reported) when it would exceed it.
    func chargeBudget(_ cost: ExpansionCost, name: String, source: String?, type: String) -> Bool {
        let inline = Self.saturatingSum(inlineUsed, cost.inline), expanded = Self.saturatingSum(expandedUsed, cost.expanded)
        guard inline <= inlineBudget, expanded <= expandedBudget else {
            budgetSkippedInserts += 1
            budgetSkippedObjects = Self.saturatingSum(budgetSkippedObjects, cost.expanded)
            report.lost("entity.\(type)", message: "Insert of “\(name)” skipped: expanding it would create about \(cost.expanded) objects, over the import limit", source: source)
            return false
        }
        inlineUsed = inline
        expandedUsed = expanded
        return true
    }

    // MARK: Blocks

    /// The symbol for a named block, built on first use. Nil (and reported) for cycles.
    func symbol(for block: DXFBlockDef, stack: [String]) throws -> SymbolID? {
        let upper = block.name.uppercased()
        if let id = symbolIDs[upper] { return id }
        guard !stack.contains(upper) else { return nil }
        let id: SymbolID = DeterministicID.make("dxf", fileKey, "block", upper)
        var foreign: [String: String] = [:]
        if let h = block.handle { foreign["dxf.handle"] = h }
        try fragment.addSymbol(SymbolDefinition(id: id, name: block.name, foreignData: foreign))
        symbolIDs[upper] = id
        builtSymbols.insert(upper)
        let container = DXFContainer(parent: .symbol(id), base: block.base, idPath: [], inSymbol: true, layerZero: nil,
                                     byBlockColour: nil, key: "block:\(upper)", stack: stack + [upper])
        for record in block.entities { try convert(record, in: container) }
        report.converted("block")
        return id
    }

    func insert(_ record: DXFRecord, _ v: DXFView, in c: DXFContainer) throws {
        let name = v.name(2) ?? ""
        guard let block = blocks[name.uppercased()] else {
            report.lost("entity.INSERT", message: "Insert of block “\(name)”, which is not defined", source: v.handle); return
        }
        if block.isXref {
            report.lost("entity.INSERT", message: "External reference “\(name)” is not loaded; import the referenced drawing separately", source: v.handle)
            return
        }
        let upper = block.name.uppercased()
        if c.stack.contains(upper) || c.stack.count >= 32 {
            report.lost("entity.INSERT", message: "Block “\(name)” contains itself (or nests too deep); this insert was skipped", source: v.handle)
            return
        }
        let ins = v.point(10)
        var scale = SIMD3(v.double(41, default: 1), v.double(42, default: 1), v.double(43, default: 1))
        if scale.x == 0 || scale.y == 0 || scale.z == 0 {
            report.approximated("entity.INSERT", count: 0, message: "Insert of “\(name)” has a zero scale; 1 was used instead", source: v.handle)
            scale = SIMD3(scale.x == 0 ? 1 : scale.x, scale.y == 0 ? 1 : scale.y, scale.z == 0 ? 1 : scale.z)
        }
        // NaN, infinite, absurdly large or vanishing scales (1.7e308, 4.9e-324) would poison every
        // transform below them: skip the insert and say why (review-01 #1).
        let scaleLimit = ModelLimits.maxLinearFactor
        guard [scale.x, scale.y, scale.z].allSatisfy({ $0.isFinite && abs($0) <= scaleLimit && abs($0) >= 1 / scaleLimit }) else {
            report.lost("entity.INSERT", message: "Insert of “\(name)” has a scale that is not a usable number (\(scale.x), \(scale.y), \(scale.z)); not imported", source: v.handle)
            return
        }
        let placement = DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: 0) * DXFGeometry.translation(ins)
            * DXFGeometry.rotationZ(degrees: v.double(50, default: 0))
        let columns = max(1, v.int(70) ?? 1), rows = max(1, v.int(71) ?? 1)
        // Charge the whole expansion (MINSERT cells × nested content) before building any of it.
        if !c.inSymbol, !c.isCharged {
            let cells = Self.saturatingProduct(rows, columns)
            var cost = blockCost(block, depth: c.stack.count + 1).inline(of: cells, anonymous: block.isAnonymous)
            if cells > 1 { cost.inline = Self.saturatingSum(cost.inline, 1) }
            if !block.isAnonymous, !builtSymbols.contains(upper) {
                cost.inline = Self.saturatingSum(cost.inline, blockCost(block, depth: c.stack.count + 1).inline)
            }
            guard chargeBudget(cost, name: name, source: v.handle, type: "INSERT") else { return }
        }
        let key = entityKey(v, type: "INSERT", in: c)
        let layer = resolveLayer(v, in: c)

        var attributes: [String: String] = [:]
        for child in record.children {
            let a = file.view(child).truncatedAtEmbeddedObject()
            if let tag = a.name(2) { attributes["dxf.attribute.\(tag)"] = DXFText.decodeSpecialCodes(a.string(1) ?? "") }
        }

        func instanceKind(_ cellTransform: simd_double4x4, cellKey: String?, parent: DXFContainer) throws -> NodeID {
            let id = cellKey.map { nodeID(key, in: c, suffix: ["cell", $0]) } ?? nodeID(key, in: c)
            var foreign = cellKey == nil ? attributes : [:]
            if cellKey == nil, let h = v.handle { foreign["dxf.handle"] = h }
            let transform = cellKey == nil ? placeInstance(cellTransform, in: c) : conversion.transform(StageTransform(cellTransform))
            if block.isAnonymous {
                // Anonymous blocks (dimensions, dynamic-block states …) are expanded inline.
                let node = StageNode(id: id, name: block.name, kind: .group, transform: transform, layerID: layer,
                                     isVisible: !v.isInvisible, foreignData: foreign)
                guard try insertChecked(node, into: parent.parent, type: "INSERT", source: v.handle) else { return id }
                var inner = DXFContainer(parent: .node(id), base: block.base, idPath: c.idPath + [key] + (cellKey.map { ["cell", $0] } ?? []),
                                         inSymbol: c.inSymbol, layerZero: layer, byBlockColour: resolvedBlockColour(v, in: c),
                                         key: "inline:\(id)", stack: c.stack + [upper])
                inner.isCharged = true
                for r in block.entities { try convert(r, in: inner) }
            } else {
                guard let symbolID = try symbol(for: block, stack: c.stack) else {
                    report.lost("entity.INSERT", message: "Block “\(name)” contains itself; this insert was skipped", source: v.handle)
                    return id
                }
                let node = StageNode(id: id, name: block.name, kind: .symbolInstance(SymbolInstance(symbolID: symbolID)),
                                     transform: transform, layerID: layer, isVisible: !v.isInvisible, foreignData: foreign)
                try insertChecked(node, into: parent.parent, type: "INSERT", source: v.handle)
            }
            return id
        }

        let instanceID: NodeID
        if columns == 1 && rows == 1 {
            instanceID = try instanceKind(placement * DXFGeometry.scale(scale), cellKey: nil, parent: c)
            guard !droppedIDs.contains(instanceID) else { return }
            report.converted("entity.INSERT")
        } else {
            // MINSERT: a group at the insertion point holding one instance per cell.
            let groupID = nodeID(key, in: c)
            var foreign = attributes
            if let h = v.handle { foreign["dxf.handle"] = h }
            guard try insertChecked(StageNode(id: groupID, name: "\(block.name) array", kind: .group, transform: placeInstance(placement, in: c),
                                              layerID: layer, isVisible: !v.isInvisible, foreignData: foreign),
                                    into: c.parent, type: "INSERT", source: v.handle) else { return }
            let dx = v.double(44, default: 0), dy = v.double(45, default: 0)
            var cells = DXFContainer(parent: .node(groupID), base: .zero, idPath: c.idPath, inSymbol: c.inSymbol, layerZero: c.layerZero,
                                     byBlockColour: c.byBlockColour, key: c.key, stack: c.stack)
            cells.isCharged = true
            for r in 0..<rows {
                for col in 0..<columns {
                    _ = try instanceKind(DXFGeometry.translation(SIMD3(Double(col) * dx, Double(r) * dy, 0)) * DXFGeometry.scale(scale),
                                         cellKey: "\(r),\(col)", parent: cells)
                }
            }
            instanceID = groupID
            report.converted("entity.INSERT", message: "MINSERT of “\(name)” (\(rows)×\(columns)) imported as a group of instances", source: v.handle)
        }

        // Visible attributes as child annotations, placed relative to the instance.
        let attributeParent = DXFContainer(parent: .node(instanceID), base: c.base, idPath: c.idPath, inSymbol: c.inSymbol,
                                           layerZero: c.layerZero, byBlockColour: c.byBlockColour, key: c.key, stack: c.stack)
        // The attribute frame relative to the instance (or MINSERT group): base offsets cancel.
        let reference = columns == 1 && rows == 1 ? placement * DXFGeometry.scale(scale) : placement
        for child in record.children {
            let a = file.view(child)
            let flags = a.int(70) ?? 0
            guard flags & 1 == 0, !(a.string(1) ?? "").isEmpty else { continue }
            let childKey = entityKey(a, type: "ATTRIB", in: c)
            try text(a, in: c, type: "ATTRIB", key: childKey, parent: attributeParent,
                     relativeTo: reference)
        }
    }

    func resolvedBlockColour(_ v: DXFView, in c: DXFContainer) -> DXFColour? {
        var colour = v.colour
        if colour == .byBlock { colour = c.byBlockColour ?? .byLayer }
        return colour == .byLayer ? nil : colour
    }

    func dimension(_ v: DXFView, type: String, in c: DXFContainer) throws {
        let name = v.name(2) ?? ""
        guard let block = blocks[name.uppercased()], !c.stack.contains(name.uppercased()) else {
            report.lost("entity.\(type)", message: "Dimension without its geometry block “\(name)”; not imported", source: v.handle)
            return
        }
        let key = entityKey(v, type: type, in: c)
        let layer = resolveLayer(v, in: c)
        // The block content lies in the dimension's OCS at the text's elevation (as ezdxf's
        // virtual_entities), moved by the optional insertion point (12/22/32, OCS).
        let extrusion = v.extrusion
        var frame = DXFGeometry.isDefaultExtrusion(extrusion)
            ? matrix_identity_double4x4 : DXFGeometry.ocsFrame(extrusion: extrusion, elevation: v.point(11).z)
        if v.hasCode(12) {
            frame = DXFGeometry.translation(DXFGeometry.ocsBasis(extrusion) * v.point(12)) * frame
        }
        if !c.inSymbol, !c.isCharged {
            let cost = blockCost(block, depth: c.stack.count + 1).inline(of: 1, anonymous: true)
            guard chargeBudget(cost, name: name, source: v.handle, type: type) else { return }
        }
        let id = try addNode(v, key: key, name: "Dimension", kind: .group, transform: placeInstance(frame, in: c), in: c, type: type)
        guard !droppedIDs.contains(id) else { return }
        var inner = DXFContainer(parent: .node(id), base: block.base, idPath: c.idPath + [key], inSymbol: c.inSymbol, layerZero: layer,
                                 byBlockColour: resolvedBlockColour(v, in: c), key: "inline:\(id)", stack: c.stack + [name.uppercased()])
        inner.isDimension = true
        inner.isCharged = true
        for r in block.entities { try convert(r, in: inner) }
        report.approximated("entity.\(type)", message: "Dimensions are imported as their drawn geometry (lines, arrows, text), not as editable dimensions", source: v.handle)
    }

    // MARK: Hatch

    func hatch(_ v: DXFView, in c: DXFContainer) throws {
        let pairs = Array(v.pairs)
        let t = file.tokens
        var k = 1
        var elevation = 0.0
        var solid = false
        var curves: [Curve2D] = []
        var unsupportedEdges = 0
        func next() -> DXFPair? { k < pairs.count ? pairs[k] : nil }
        func take(_ code: Int32) -> Double? {
            guard let p = next(), p.code == code else { return nil }
            k += 1
            return t.double(p)
        }
        func takeInt(_ code: Int32) -> Int? {
            guard let p = next(), p.code == code else { return nil }
            k += 1
            return t.int(p)
        }
        /// Skips to the next pair with `code` (within `limit` pairs), returning whether found.
        func seek(_ code: Int32) -> Bool {
            while k < pairs.count, pairs[k].code != code { k += 1 }
            return k < pairs.count
        }
        /// A count read from the file, kept to what the remaining pairs can hold: a negative count
        /// trapped `0..<n`, a huge one looped for ever (review-01 #2).
        func count(_ n: Int?) -> Int { min(max(0, n ?? 0), pairs.count - k) }
        // Header up to the path count.
        var pathCount = 0
        var sawElevation = false
        while k < pairs.count {
            let p = pairs[k]
            if p.code == 30, !sawElevation { elevation = t.double(p); sawElevation = true }
            if p.code == 70 { solid = t.int(p) == 1 }
            if p.code == 91 { k += 1; pathCount = count(t.int(p)); break }
            k += 1
        }
        for _ in 0..<pathCount {
            guard seek(92) else { break }
            let pathType = t.int(pairs[k]); k += 1
            if pathType & 2 != 0 {
                // Polyline path: 72 has-bulge, 73 closed, 93 count, then 10/20(/42) per vertex.
                let hasBulge = (takeInt(72) ?? 0) != 0
                let closed = (takeInt(73) ?? 1) != 0
                let n = count(takeInt(93))
                var pts: [SIMD2<Double>] = [], bulges: [Double] = []
                for _ in 0..<n {
                    guard let x = take(10), let y = take(20) else { break }
                    pts.append(SIMD2(x, y))
                    bulges.append(hasBulge ? (take(42) ?? 0) : 0)
                }
                curves += DXFGeometry.bulgeCurves(points: pts, bulges: bulges, closed: closed, scale: s)
            } else {
                let edges = count(takeInt(93))
                var run: [SIMD2<Double>] = []
                func flush() { if run.count >= 2 { curves.append(.polyline(points: run, isClosed: false)) }; run = [] }
                for _ in 0..<edges {
                    guard seek(72) else { break }
                    let edgeType = t.int(pairs[k]); k += 1
                    switch edgeType {
                    case 1:
                        guard let x0 = take(10), let y0 = take(20), let x1 = take(11), let y1 = take(21) else { break }
                        let a = SIMD2(x0, y0) * s, b = SIMD2(x1, y1) * s
                        if let last = run.last, simd_distance(last, a) < 1e-9 * max(1, simd_length(a)) { run.append(b) } else { flush(); run = [a, b] }
                    case 2:
                        flush()
                        guard let cx = take(10), let cy = take(20), let r = take(40), let a0 = take(50), let a1 = take(51) else { break }
                        let ccw = (takeInt(73) ?? 1) != 0
                        // Clockwise edges store complementary angles (see ezdxf ArcEdge.load_tags).
                        let (start, end) = ccw ? (a0, a1) : (360 - a1, 360 - a0)
                        if abs(abs(end - start) - 360) < 1e-9 {
                            curves.append(.circle(center: SIMD2(cx, cy) * s, radius: r * s))
                        } else {
                            curves.append(Curve2D.arc(center: SIMD2(cx, cy) * s, radius: r * s, startAngle: start, endAngle: end).withReducedAngles)
                        }
                    case 3:
                        flush()
                        guard let cx = take(10), let cy = take(20), let mx = take(11), let my = take(21), let ratio = take(40),
                              let a0 = take(50), let a1 = take(51) else { break }
                        let ccw = (takeInt(73) ?? 1) != 0
                        let (start, end) = ccw ? (a0, a1) : (360 - a1, 360 - a0)
                        let full = abs(abs(end - start) - 360) < 1e-9
                        // 50/51 are angles from the major axis; convert to ellipse parameters (as ezdxf).
                        func param(_ degrees: Double) -> Double {
                            let a = degrees * .pi / 180
                            return atan2(sin(a) / max(ratio, 1e-12), cos(a))
                        }
                        let t0 = full ? 0 : param(start), t1 = full ? 2 * .pi : param(end)
                        curves.append(.cubicBezier(points: DXFGeometry.ellipseBezier(centre: SIMD2(cx, cy) * s, major: SIMD2(mx, my) * s, ratio: ratio,
                                                                                      t0: t0, t1: t1),
                                                   isClosed: full))
                    case 4:
                        flush()
                        var data = DXFGeometry.SplineData(degree: takeInt(94) ?? 3, knots: [], controlPoints: [], weights: [], fitPoints: [], isClosed: false)
                        _ = takeInt(73); _ = takeInt(74)
                        let nk = count(takeInt(95)), nc = count(takeInt(96))
                        for _ in 0..<nk { guard let u = take(40) else { break }; data.knots.append(u) }
                        for _ in 0..<nc {
                            guard let x = take(10), let y = take(20) else { break }
                            data.controlPoints.append(SIMD3(x, y, 0))
                            if let w = take(42) { data.weights.append(w) }
                        }
                        if let nf = takeInt(97) {
                            for _ in 0..<count(nf) { guard let x = take(11), let y = take(21) else { break }; data.fitPoints.append(SIMD3(x, y, 0)) }
                        }
                        if let (pts, exact) = DXFGeometry.splineToBezier(data) {
                            let flat = pts.map { SIMD2($0.x, $0.y) * s }
                            curves.append(exact ? .cubicBezier(points: flat, isClosed: false) : .polyline(points: flat, isClosed: false))
                        } else {
                            unsupportedEdges += 1
                        }
                    default:
                        unsupportedEdges += 1
                    }
                }
                flush()
            }
            // Source boundary objects: 97 count then 330 handles.
            if let n = takeInt(97) { for _ in 0..<count(n) { guard next()?.code == 330 else { break }; k += 1 } }
        }
        let fill = solid
        try addCurves(v, type: "HATCH", name: solid ? "Solid fill" : "Hatch", curves: curves,
                      frame: DXFGeometry.ocsFrame(extrusion: v.extrusion, elevation: elevation), in: c, fill: fill)
        if curves.isEmpty { return }
        if !solid {
            report.approximated("entity.HATCH", message: "Hatch pattern “\(v.name(2) ?? "")” imported as its boundary only", source: v.handle)
        } else if unsupportedEdges > 0 {
            report.approximated("entity.HATCH", message: "\(unsupportedEdges) hatch boundary edge(s) could not be read", source: v.handle)
        } else {
            report.converted("entity.HATCH")
        }
    }

    // MARK: Leader

    func leader(_ v: DXFView, in c: DXFContainer) throws {
        var pts: [SIMD3<Double>] = []
        for p in v.pairs.dropFirst() {
            switch p.code {
            case 10: pts.append(SIMD3(file.tokens.double(p), 0, 0))
            case 20: if !pts.isEmpty { pts[pts.count - 1].y = file.tokens.double(p) }
            case 30: if !pts.isEmpty { pts[pts.count - 1].z = file.tokens.double(p) }
            default: break
            }
        }
        try polyline3D(v, type: "LEADER", points: pts, closed: false, in: c)
        report.approximated("entity.LEADER", message: "Leader drawn as its line; the arrowhead is not imported", source: v.handle)
    }

    // MARK: Meshes

    func face(_ v: DXFView, in c: DXFContainer) throws {
        var corners = [v.point(10), v.point(11), v.point(12), v.point(13)]
        if corners[3] == corners[2] { corners.removeLast() }
        guard corners.allSatisfy({ ModelLimits.isCoordinate(conversion.point($0 - c.base)) }) else {
            report.lost("entity.3DFACE", message: "3D face with corners that are not finite numbers or are far too large; not imported", source: v.handle)
            return
        }
        let layer = resolveLayer(v, in: c)
        let rgb = resolvedRGB(v, in: c)
        let batchKey = "\(c.key)|\(layer?.uuidString ?? "-")|\(rgb.map { String($0) } ?? "-")"
        if faceBatches[batchKey] == nil {
            let layerName = v.layerName
            let id = NodeID(DeterministicID.uuid(name: ["dxf", fileKey, "3dface", c.key, layerName.uppercased(), rgb.map { String($0) } ?? "-"].joined(separator: "\u{1F}")))
            let meshID = MeshID(id.rawValue)
            // Placeholder geometry now (keeps file order); the mesh is filled in at the end.
            guard try insertChecked(StageNode(id: id, name: "3D faces (\(layerName))", kind: .group, layerID: layer),
                                    into: c.parent, type: "3DFACE", source: v.handle) else { return }
            faceBatches[batchKey] = FaceBatch(nodeID: id, meshID: meshID, name: "3D faces (\(layerName))", rgb: rgb)
            faceBatchOrder.append(batchKey)
        }
        guard faceBatches[batchKey] != nil else { return }   // its group was not inserted
        let base = UInt32(faceBatches[batchKey]!.positions.count)
        faceBatches[batchKey]!.positions += corners.map { $0 - c.base }
        faceBatches[batchKey]!.indices += [base, base + 1, base + 2]
        if corners.count == 4 { faceBatches[batchKey]!.indices += [base, base + 2, base + 3] }
        faceBatches[batchKey]!.count += 1
        report.converted("entity.3DFACE")
    }

    func finishFaceBatches() throws {
        for key in faceBatchOrder {
            guard let batch = faceBatches[key] else { continue }
            let item = makeMesh(id: batch.meshID, name: batch.name, positions: batch.positions, indices: batch.indices, rgb: batch.rgb)
            try fragment.updateNode(batch.nodeID) { $0.kind = .geometry(FreeGeometry(items: [item])) }
        }
    }

    /// Stores a mesh from container-space positions (source units, block base already removed)
    /// and returns the item that places it.
    func makeMesh(id: MeshID, name: String, positions: [SIMD3<Double>], indices: [UInt32], rgb: Int?) -> GeometryItem {
        let model = positions.map(conversion.point)
        let packed = MeshRecentring.pack(model)
        fragment.meshes.upsert(StageMesh(id: id, name: name, positions: packed.positions, parts: [StageMesh.Part(indices: indices)],
                                         source: StageMesh.Source(fileName: fileName)))
        return .mesh(MeshReference(meshID: id, materials: [material(rgb: rgb)]), transform: StageTransform(translation: packed.offset))
    }

    func addMeshNode(_ v: DXFView, type: String, name: String, positions: [SIMD3<Double>], indices: [UInt32], in c: DXFContainer) throws -> Bool {
        guard !positions.isEmpty, !indices.isEmpty else {
            report.lost("entity.\(type)", message: "\(name) without faces", source: v.handle); return false
        }
        guard positions.allSatisfy({ ModelLimits.isCoordinate(conversion.point($0 - c.base)) }) else {
            report.lost("entity.\(type)", message: "\(name) has vertices that are not finite numbers or are far too large; not imported", source: v.handle)
            return false
        }
        let key = entityKey(v, type: type, in: c)
        let id = nodeID(key, in: c)
        let item = makeMesh(id: MeshID(id.rawValue), name: name, positions: positions.map { $0 - c.base }, indices: indices, rgb: resolvedRGB(v, in: c))
        let inserted = try insertChecked(StageNode(id: id, name: name, kind: .geometry(FreeGeometry(items: [item])), layerID: resolveLayer(v, in: c),
                                                   isVisible: !v.isInvisible, foreignData: v.handle.map { ["dxf.handle": $0] } ?? [:]),
                                         into: c.parent, type: type, source: v.handle)
        if !inserted { _ = fragment.meshes.remove(MeshID(id.rawValue)) }
        return inserted
    }

    func polyface(_ v: DXFView, vertices: [DXFView], in c: DXFContainer) throws {
        var positions: [SIMD3<Double>] = []
        var indices: [UInt32] = []
        var faces: [[Int]] = []
        for vertex in vertices {
            let flags = vertex.int(70) ?? 0
            if flags & 128 != 0 && flags & 64 == 0 {
                faces.append([71, 72, 73, 74].compactMap { vertex.int($0) }.filter { $0 != 0 }.map { abs($0) - 1 })
            } else {
                positions.append(vertex.point(10))
            }
        }
        var bad = 0
        for f in faces {
            guard f.count >= 3, f.allSatisfy({ $0 >= 0 && $0 < positions.count }) else { bad += 1; continue }
            for i in 1..<(f.count - 1) { indices += [UInt32(f[0]), UInt32(f[i]), UInt32(f[i + 1])] }
        }
        guard try addMeshNode(v, type: "POLYFACE", name: "Polyface mesh", positions: positions, indices: indices, in: c) else { return }
        if bad > 0 {
            report.approximated("entity.POLYFACE", message: "\(bad) face(s) with invalid vertex indices skipped", source: v.handle)
        } else {
            report.converted("entity.POLYFACE")
        }
    }

    func polygonMesh(_ v: DXFView, flags: Int, vertices: [DXFView], in c: DXFContainer) throws {
        let m = v.int(71) ?? 0, n = v.int(72) ?? 0
        let smoothed = (v.int(75) ?? 0) != 0
        var pts = vertices.map { $0.point(10) }
        // m × n from a damaged file can overflow Int (review-01 #2).
        let (cells, overflow) = m.multipliedReportingOverflow(by: n)
        let gridCount = overflow ? Int.max : cells
        if smoothed {
            // Smoothed surfaces store the control frame (flag 16) plus the fitted surface; use the frame.
            let frame = vertices.filter { (($0.int(70) ?? 0) & 16) != 0 }.map { $0.point(10) }
            if frame.count == gridCount { pts = frame }
        }
        guard m >= 2, n >= 2, pts.count >= gridCount else {
            report.lost("entity.POLYGONMESH", message: "Polygon mesh with \(pts.count) vertices for a \(m)×\(n) grid", source: v.handle); return
        }
        pts = Array(pts.prefix(gridCount))
        let closedM = flags & 1 != 0, closedN = flags & 32 != 0
        var indices: [UInt32] = []
        for i in 0..<(closedM ? m : m - 1) {
            for j in 0..<(closedN ? n : n - 1) {
                let a = i * n + j, b = ((i + 1) % m) * n + j, cc = ((i + 1) % m) * n + (j + 1) % n, d = i * n + (j + 1) % n
                indices += [UInt32(a), UInt32(b), UInt32(cc), UInt32(a), UInt32(cc), UInt32(d)]
            }
        }
        guard try addMeshNode(v, type: "POLYGONMESH", name: "Polygon mesh", positions: pts, indices: indices, in: c) else { return }
        if smoothed {
            report.approximated("entity.POLYGONMESH", message: "Smoothed polygon mesh imported as its control frame", source: v.handle)
        } else {
            report.converted("entity.POLYGONMESH")
        }
    }

    func mesh(_ v: DXFView, in c: DXFContainer) throws {
        let pairs = Array(v.pairs)
        let t = file.tokens
        var k = 1
        var positions: [SIMD3<Double>] = []
        var faces: [[Int]] = []
        var level = 0
        while k < pairs.count {
            let p = pairs[k]
            switch p.code {
            case 91: level = t.int(p); k += 1
            case 92:
                let n = min(max(0, t.int(p)), pairs.count); k += 1
                while positions.count < n, k < pairs.count, pairs[k].code == 10 {
                    var q = SIMD3(t.double(pairs[k]), 0.0, 0.0); k += 1
                    if k < pairs.count, pairs[k].code == 20 { q.y = t.double(pairs[k]); k += 1 }
                    if k < pairs.count, pairs[k].code == 30 { q.z = t.double(pairs[k]); k += 1 }
                    positions.append(q)
                }
            case 93:
                let size = min(max(0, t.int(p)), pairs.count); k += 1
                var read = 0
                while read < size, k < pairs.count, pairs[k].code == 90 {
                    // A face count from a damaged file can be negative or 2³¹: read only what is there.
                    let count = max(0, t.int(pairs[k])); k += 1; read += 1
                    var face: [Int] = []
                    while face.count < count, k < pairs.count, pairs[k].code == 90 { face.append(t.int(pairs[k])); k += 1; read += 1 }
                    faces.append(face)
                }
                k = pairs.count   // edges, creases and overrides are not needed
            default: k += 1
            }
        }
        var indices: [UInt32] = []
        var bad = 0
        for f in faces {
            guard f.count >= 3, f.allSatisfy({ $0 >= 0 && $0 < positions.count }) else { bad += 1; continue }
            for i in 1..<(f.count - 1) { indices += [UInt32(f[0]), UInt32(f[i]), UInt32(f[i + 1])] }
        }
        guard try addMeshNode(v, type: "MESH", name: "Mesh", positions: positions, indices: indices, in: c) else { return }
        if level > 0 {
            report.approximated("entity.MESH", message: "Subdivision level \(level) not applied; the base cage is imported", source: v.handle)
        } else if bad > 0 {
            report.approximated("entity.MESH", message: "\(bad) face(s) with invalid vertex indices skipped", source: v.handle)
        } else {
            report.converted("entity.MESH")
        }
    }
}
