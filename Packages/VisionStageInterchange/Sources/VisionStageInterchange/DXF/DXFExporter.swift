import Foundation
import simd
import VisionStageCore

/// Writes a document (or a selection) as ASCII DXF, AutoCAD 2013 format (AC1027) (I-05).
///
/// **Why AC1027.** It is the oldest version that holds everything written here and stores text as
/// UTF-8 (R2007+), so accented layer and product names need no code page. AutoCAD 2013 and later
/// open it natively, and Vectorworks has imported 2013-format DXF since Vectorworks 2014. Nothing
/// here needs the R2018 (AC1032) additions, and older readers refuse AC1032.
///
/// Mapping:
/// - **Design layers** become layers (colour, on/off, locked; hidden layers are written as off,
///   because the model has no frozen state). Layer elevation is applied to positions.
///   Classes go into XDATA (application `VISIONSTAGE`: `class=<name>`, `id=<node UUID>`) so
///   layer names stay the document's; `dxf.classLayers` writes `<layer>-<class>` layers instead,
///   which is how Vectorworks users usually hand plans to AutoCAD users.
/// - **Curves** (``CurveSet``) are written in the node's plane: lines as LINE, arcs and circles as
///   ARC/CIRCLE with the plane as extrusion direction, connected runs of lines and arcs as one
///   LWPOLYLINE with bulges, Béziers as cubic SPLINEs. A filled closed curve becomes a solid HATCH.
///   A plane scaled unevenly (which turns circles into ellipses) is written as polylines through
///   points on the curves.
/// - **Annotations** become TEXT (one line) or MTEXT (several lines); leaders become polylines.
/// - **Meshes** become POLYFACE meshes (POLYLINE flag 64), split at 32,767 vertices or faces.
///   Polyface keeps one entity per mesh (a re-import gives one node, not a batch of faces), shares
///   vertices (a third the size of 3DFACE), and every DXF reader since R12 reads it.
///   `dxf.meshes = 3dface` writes one 3DFACE per triangle instead.
/// - **Symbols** become blocks and **symbol instances** INSERTs (nested blocks stay nested). An
///   instance whose transform has shear (no INSERT can hold it) is exploded into its content.
///   Imported block attributes (`dxf.attribute.<TAG>`) are written back as ATTRIBs.
/// - **Catalog products and fixtures without geometry** become one block per product type and
///   size: their bounding box (a polyface box in 3D, the footprint rectangle in plan view) with
///   attribute definitions NAME, PRODUCT, MODEL, FIXTURE_ID, UNIT, PATCH and MODE; each node is an
///   INSERT carrying its values.
/// - **Groups** are flattened (their transforms are applied); lights, cameras and empty focus
///   points are not written (reported).
/// - **Handles:** a node's `foreignData["dxf.handle"]` (and a symbol's, for its BLOCK) is reused
///   when it is valid and not taken, so AutoCAD round trips keep handles; all handles are unique.
///
/// Format settings:
/// - `dxf.unit`: `mm` (default), `cm`, `m`, `in` or `ft`. Without it, `ExportOptions.targetSpace`'s
///   unit is used if it is one of these. `$INSUNITS` is set to match.
/// - `dxf.view`: `3d` (default) or `plan` (top-view projection onto Z = 0: meshes become their
///   outline, tilted blocks are exploded, text is laid flat and readable).
/// - `dxf.meshes`: `polyface` (default) or `3dface`.
/// - `dxf.classLayers`: `true` to name layers `<layer>-<class>`.
/// - `dxf.xdata`: `false` to omit the VISIONSTAGE XDATA.
public struct DXFExporter: Exporter {
    public let catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    public var formats: [InterchangeFormat] { [.dxf] }

    public static let unitSetting = "dxf.unit"
    public static let viewSetting = "dxf.view"
    public static let meshesSetting = "dxf.meshes"
    public static let classLayersSetting = "dxf.classLayers"
    public static let xdataSetting = "dxf.xdata"

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        let (data, report) = try Self.exportData(document, scope: scope, fileName: url.lastPathComponent, options: options,
                                                 catalog: catalog, progress: progress)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return report
    }

    /// Writes the DXF bytes (for tests and callers that write the file themselves).
    public static func exportData(_ document: StageDocument, scope: ExportScope = .document, fileName: String = "export.dxf",
                                  options: ExportOptions = ExportOptions(), catalog: ProductCatalog = .bundled,
                                  progress: ProgressReporter = .none) throws -> (Data, ExportReport) {
        let writer = try DXFDocumentWriter(document: document, scope: scope, fileName: fileName, options: options, catalog: catalog)
        let text = try writer.run(progress: progress)
        return (Data(text.utf8), writer.report)
    }

    /// `$INSUNITS` code for a unit this exporter writes, or nil.
    public static func insUnits(for unit: LinearUnit) -> Int? {
        for code in [4, 5, 6, 1, 2] where DXFImporter.unit(forINSUNITS: code).map({ abs($0.metresPerUnit - unit.metresPerUnit) < 1e-12 }) == true {
            return code
        }
        return nil
    }

    static func unit(named name: String) -> LinearUnit? {
        switch name.lowercased() {
        case "mm", "millimetre", "millimeter": .millimetre
        case "cm", "centimetre", "centimeter": .centimetre
        case "m", "metre", "meter": .metre
        case "in", "inch": .inch
        case "ft", "foot", "feet": .foot
        default: nil
        }
    }
}

// MARK: - Writer

/// Where entities go: the model space or one block, with the layer that layer-less content uses.
/// DXF lineweights (group code 370), in hundredths of a millimetre.
enum DXFLineWeight {
    static let standard = [5, 9, 13, 15, 18, 20, 25, 30, 35, 40, 50, 53, 60, 70, 80, 90, 100, 106, 120, 140, 158, 200, 211]

    /// The nearest standard lineweight for `mm`, or nil for none.
    static func nearest(_ mm: Double?) -> Int? {
        guard let mm, mm > 0, mm.isFinite else { return nil }
        return standard.min { abs(Double($0) - mm * 100) < abs(Double($1) - mm * 100) }
    }
}

private struct DXFTarget {
    /// nil = model space, else an index into `blocks`.
    var block: Int?
    /// The layer for nodes without a layer: `0` in blocks (they take the instance's layer),
    /// the instance's layer when a block is exploded, `0` in the scene.
    var defaultLayer: String
    /// Depth of symbol nesting, to stop runaway recursion.
    var depth: Int = 0
}

/// A planar frame mapped into the output: origin, the images of local X and Y (with scale), and
/// the unit normal.
private struct DXFPlane {
    var origin: SIMD3<Double>
    var u: SIMD3<Double>
    var v: SIMD3<Double>

    func point(_ p: SIMD2<Double>) -> SIMD3<Double> { origin + u * p.x + v * p.y }

    var normal: SIMD3<Double>? {
        let n = simd_cross(u, v)
        let l = simd_length(n)
        return l > 1e-12 * max(simd_length_squared(u), simd_length_squared(v), 1e-300) ? n / l : nil
    }

    /// True when the map is a similarity (equal scale on both axes, no shear), so circles stay circles.
    var isSimilarity: Bool {
        let lu = simd_length(u), lv = simd_length(v)
        guard lu > 0, lv > 0 else { return false }
        return abs(lu - lv) <= 1e-9 * max(lu, lv) && abs(simd_dot(u, v)) <= 1e-9 * lu * lv
    }
}

/// A text's placement in its OCS: insertion point, rotation (degrees), height, extrusion and the OCS basis.
private struct DXFTextFrame {
    var insert: SIMD3<Double>
    var rotation: Double
    var height: Double
    var normal: SIMD3<Double>
    var basis: simd_double3x3
}

/// The resolved bounding box of a product or fixture, for its block.
private struct DXFProductBox: Hashable {
    var key: String
    var label: String
    var productID: String
    var model: String
    /// Width (X), depth (Y), height (Z), metres.
    var size: SIMD3<Double>
    var zMin: Double
}

private final class DXFDocumentWriter {
    let document: StageDocument
    let scope: ExportScope
    let options: ExportOptions
    let catalog: ProductCatalog
    var report: ExportReport

    /// Output units per metre.
    let k: Double
    let insUnits: Int
    let plan: Bool
    let useFaces: Bool
    let classLayers: Bool
    let writeXData: Bool

    var handles = DXFHandleAllocator()
    let skeleton: DXFSkeleton

    var layers: [DXFLayerOut] = []
    var layerIndex: [String: Int] = [:]             // uppercased name → index
    var layerNames: [LayerID: String] = [:]
    var classLayerNames: [String: String] = [:]     // "layerID|classID" → name
    var blocks: [DXFBlockOut] = []
    var blockNamesUsed = Set<String>()              // uppercased
    var symbolBlocks: [SymbolID: Int] = [:]
    var symbolsInProgress = Set<SymbolID>()
    var productBlocks: [DXFProductBox: Int] = [:]
    var productNamesUsed: [String: Int] = [:]

    var modelSpace = DXFTagWriter(reserving: 1 << 16)
    var modelBounds = DXFBounds()
    var progress: ProgressReporter = .none
    var processed = 0
    var total = 1

    /// The node currently being written: its handle (for its first entity), class and ID for XDATA.
    var pendingHandle: String?
    var currentXData: [String] = []
    var currentInvisible = false
    /// DXF lineweight (hundredths of a millimetre) for the node being written, or nil (BYLAYER).
    var currentLineWeight: Int?

    static let attributeTags = ["NAME", "PRODUCT", "MODEL", "FIXTURE_ID", "UNIT", "PATCH", "MODE"]

    init(document: StageDocument, scope: ExportScope, fileName: String, options: ExportOptions, catalog: ProductCatalog) throws {
        self.document = document
        self.scope = scope
        self.options = options
        self.catalog = catalog
        self.report = ExportReport(formatID: InterchangeFormat.dxf.id, sourceName: fileName)

        let settings = options.formatSettings
        var unit = LinearUnit.millimetre
        if let name = settings[DXFExporter.unitSetting] {
            guard let u = DXFExporter.unit(named: name) else {
                throw InterchangeError.unsupported("DXF unit “\(name)” (use mm, cm, m, in or ft)")
            }
            unit = u
        } else if let target = options.targetSpace?.unit, DXFExporter.insUnits(for: target) != nil {
            unit = target
        }
        if options.targetSpace?.upAxis == .y {
            report.note("DXF is always Z up; the requested Y-up axis was ignored.", severity: .warning)
        }
        self.k = 1 / unit.metresPerUnit
        self.insUnits = DXFExporter.insUnits(for: unit) ?? 4
        switch settings[DXFExporter.viewSetting]?.lowercased() {
        case nil, "3d": plan = false
        case "plan", "2d", "top": plan = true
        case let other?: throw InterchangeError.unsupported("DXF view “\(other)” (use 3d or plan)")
        }
        switch settings[DXFExporter.meshesSetting]?.lowercased() {
        case nil, "polyface": useFaces = false
        case "3dface": useFaces = true
        case let other?: throw InterchangeError.unsupported("DXF mesh entity “\(other)” (use polyface or 3dface)")
        }
        func flag(_ key: String) -> Bool? {
            guard let v = settings[key]?.lowercased() else { return nil }
            return ["1", "true", "yes", "on"].contains(v)
        }
        classLayers = flag(DXFExporter.classLayersSetting) ?? false
        writeXData = flag(DXFExporter.xdataSetting) ?? true

        // Reserve every handle the document carries before allocating any.
        for node in document.nodes { handles.reserve(node.foreignData["dxf.handle"]) }
        for symbol in document.symbols { handles.reserve(symbol.foreignData["dxf.handle"]) }
        skeleton = DXFSkeleton(handles: &handles)

        report.note("AutoCAD 2013 DXF (AC1027), \(unit.name), \(plan ? "plan view (top projection)" : "3D").")
    }

    // MARK: Run

    func run(progress: ProgressReporter) throws -> String {
        self.progress = progress
        addLayer(named: "0", colour: nil, isOff: false, isLocked: false)
        for layer in document.layers {
            let name = addLayer(named: layer.name, colour: layer.color.map(DXFColourOut.init), isOff: !layer.isVisible, isLocked: layer.isLocked)
            layerNames[layer.id] = name
            report.converted("layer")
        }

        let ids = scope.sceneNodeIDs(in: document)
        total = max(1, ids.count)
        let inScope = Set(ids)
        let roots = ids.filter { id in document.node(id)?.parent.nodeID.map { !inScope.contains($0) } ?? true }
        let scene = DXFTarget(block: nil, defaultLayer: "0")
        for root in roots {
            guard let world = document.worldTransform(of: root) else { continue }
            if !options.includeHidden, !document.isEffectivelyVisible(root) { continue }
            try emit(root, transform: world.matrix, into: scene)
        }
        if case .nodes = scope { report.note("Selection: \(roots.count) object(s) and their contents.") }

        var out = DXFTagWriter(reserving: modelSpace.text.utf8.count + blocks.reduce(0) { $0 + $1.entities.text.utf8.count } + (1 << 16))
        // Every handle is allocated by now, so the header's $HANDSEED is final.
        let header = DXFSkeleton.HeaderValues(insUnits: insUnits, metric: insUnits != 1 && insUnits != 2, extents: modelBounds,
                                              handleSeed: handles.seed)
        let classes = skeleton.classes()
        let tables = skeleton.tables(layers: layers, blocks: blocks)
        let blockSection = skeleton.blocks(blocks)
        let objects = skeleton.objects()
        out.append(skeleton.header(header))
        out.append(classes)
        out.append(tables)
        out.append(blockSection)
        out.tag(0, "SECTION"); out.tag(2, "ENTITIES")
        out.append(modelSpace)
        out.tag(0, "ENDSEC")
        out.append(objects)
        out.tag(0, "EOF")
        try progress.report(1, phase: "Writing DXF")
        return out.text
    }

    // MARK: Layers

    @discardableResult
    func addLayer(named raw: String, colour: DXFColourOut?, isOff: Bool, isLocked: Bool) -> String {
        var name = DXFString.tableName(raw, fallback: "Layer")
        if name.uppercased() == "0", let i = layerIndex["0"] {
            // A document layer called "0" sets the flags of layer 0.
            layers[i].colour = colour; layers[i].isOff = isOff; layers[i].isLocked = isLocked
            return "0"
        }
        if layerIndex[name.uppercased()] != nil {
            var n = 2
            while layerIndex["\(name)_\(n)".uppercased()] != nil { n += 1 }
            report.note("Layer “\(raw)” was renamed “\(name)_\(n)” (DXF layer names are unique regardless of case).", severity: .warning)
            name = "\(name)_\(n)"
        } else if name != raw {
            report.note("Layer “\(raw)” was renamed “\(name)” (characters DXF does not allow in names).")
        }
        layerIndex[name.uppercased()] = layers.count
        layers.append(DXFLayerOut(name: name, handle: handles.fresh(), colour: colour, isOff: isOff, isLocked: isLocked))
        return name
    }

    /// The layer name for a node, or nil when it has none (then the target's default applies).
    func layerName(for node: StageNode) -> String? {
        guard let id = node.layerID else { return nil }
        guard let base = layerNames[id] else {
            // A layer missing from the document's table: create it.
            let name = addLayer(named: "Layer \(id.uuidString.prefix(8))", colour: nil, isOff: false, isLocked: false)
            layerNames[id] = name
            report.note("A node refers to a layer that is not in the document; it was written on layer “\(name)”.", severity: .warning)
            return name
        }
        guard classLayers, node.classID != StageClass.noneID, let cls = document.classes[node.classID] else { return base }
        let key = "\(id.uuidString)|\(cls.id.uuidString)"
        if let name = classLayerNames[key] { return name }
        let layer = document.layer(id)
        let colour = (layer?.color ?? cls.color).map(DXFColourOut.init)
        let name = addLayer(named: "\(base)-\(cls.name)", colour: colour, isOff: !(layer?.isVisible ?? true) || !cls.isVisible,
                            isLocked: layer?.isLocked ?? false)
        classLayerNames[key] = name
        return name
    }

    // MARK: Traversal

    func tick() throws {
        processed += 1
        if processed & 1023 == 0 {
            try progress.report(min(0.95, Double(processed) / Double(total)), phase: "Writing DXF")
        }
    }

    func isShown(_ node: StageNode) -> Bool {
        if options.includeHidden { return true }
        guard node.isVisible else { return false }
        if let cls = document.classes[node.classID], !cls.isVisible { return false }
        if let id = node.layerID, let layer = document.layer(id), !layer.isVisible { return false }
        return true
    }

    /// Writes a node and its children. `m` maps the node's local frame (metres) into the target's
    /// frame (metres).
    func emit(_ id: NodeID, transform m: simd_double4x4, into target: DXFTarget) throws {
        try tick()
        guard let node = document.node(id), isShown(node) else { return }
        let layer = layerName(for: node) ?? target.defaultLayer
        var xdata: [String] = []
        if writeXData {
            xdata.append("id=\(node.id.uuidString)")
            if node.classID != StageClass.noneID, let cls = document.classes[node.classID] { xdata.append("class=\(cls.name)") }
        }
        pendingHandle = node.foreignData["dxf.handle"]
        currentXData = xdata
        currentInvisible = !node.isVisible || (document.classes[node.classID].map { !$0.isVisible } ?? false)
        currentLineWeight = DXFLineWeight.nearest(node.kind.geometry?.curves?.lineWeight ?? document.classes[node.classID]?.lineWeight)
        defer { pendingHandle = nil; currentLineWeight = nil }

        var consumedChildren = Set<NodeID>()
        switch node.kind {
        case .group:
            report.converted("node.group")
        case .geometry(let g):
            if let curves = g.curves { try writeCurves(curves, transform: m, layer: layer, into: target) }
            try writeItems(g.items, transform: m, layer: layer, into: target)
            report.converted("node.geometry")
        case .symbolInstance(let s):
            consumedChildren = try writeInstance(node, symbolID: s.symbolID, transform: m, layer: layer, into: target)
        case .parametric(let p):
            if p.importedGeometry.isEmpty, let deck = DeckParameters(p) {
                try writeDeck(DeckLayout(deck), transform: m, layer: layer, into: target)
            } else if ParametricModel.isD1_02Object(p), let model = ParametricModel.model(for: p, catalog: catalog) {
                try writeParametric(model, transform: m, layer: layer, into: target)
            } else if p.importedGeometry.isEmpty {
                consumedChildren = try writeProduct(node, box: productBox(for: p), transform: m, layer: layer, into: target)
            } else {
                try writeItems(p.importedGeometry, transform: m, layer: layer, into: target)
            }
            report.converted("node.parametric")
        case .fixture(let f):
            if f.geometry.isEmpty {
                consumedChildren = try writeProduct(node, box: productBox(for: f), transform: m, layer: layer, into: target)
            } else {
                try writeItems(f.geometry, transform: m, layer: layer, into: target)
            }
            report.converted("node.fixture")
        case .annotation(let a) where a.dimension != nil:
            writeDimension(node, a, transform: m, layer: layer, into: target)
            report.converted("node.dimension")
        case .annotation(let a):
            try writeAnnotation(a, transform: m, layer: layer, into: target)
            report.converted("node.annotation")
        case .focusPoint(let f):
            if f.geometry.isEmpty {
                report.lost("node.focusPoint", message: "Focus point “\(node.name)” has no geometry; not written", source: node.id.uuidString)
            } else {
                try writeItems(f.geometry, transform: m, layer: layer, into: target)
                report.converted("node.focusPoint")
            }
        case .lightSource:
            report.lost("node.lightSource", message: "Light “\(node.name)” has no DXF equivalent", source: node.id.uuidString)
        case .camera:
            report.lost("node.camera", message: "Camera “\(node.name)” has no DXF equivalent", source: node.id.uuidString)
        }

        for child in node.childIDs where !consumedChildren.contains(child) {
            guard let c = document.node(child) else { continue }
            try emit(child, transform: m * c.transform.matrix, into: target)
        }
    }

    // MARK: Entity output

    /// Appends to the target's buffer and returns the entity's handle.
    @discardableResult
    func entity(_ type: String, layer: String, colour: DXFColourOut?, in target: DXFTarget, handle: String? = nil,
                body: (inout DXFTagWriter) -> Void) -> String {
        let h = handle ?? takeHandle()
        var w = DXFTagWriter()
        w.tag(0, type); w.tag(5, h); w.tag(330, owner(of: target))
        w.tag(100, "AcDbEntity"); w.tag(8, layer)
        if currentInvisible { w.tag(60, 1) }
        if let colour { w.tag(62, colour.aci) }
        if let lw = currentLineWeight { w.tag(370, lw) }
        if let colour { w.tag(420, colour.rgb) }
        body(&w)
        if writeXData, !currentXData.isEmpty {
            w.tag(1001, DXFSkeleton.ownAppID)
            for s in currentXData { w.tag(1000, String(DXFString.line(s).prefix(255))) }
        }
        append(w, to: target)
        report.converted("entity.\(type)")
        return h
    }

    /// The node's own handle for its first entity, then new ones.
    func takeHandle() -> String {
        if let h = pendingHandle {
            pendingHandle = nil
            return handles.claimOrFresh(h)
        }
        return handles.fresh()
    }

    func owner(of target: DXFTarget) -> String {
        target.block.map { blocks[$0].recordHandle } ?? skeleton.modelRecord
    }

    func append(_ w: DXFTagWriter, to target: DXFTarget) {
        if let b = target.block { blocks[b].entities.append(w) } else { modelSpace.append(w) }
    }

    /// Records points (output units, target frame) for the extents.
    func extend(_ target: DXFTarget, _ points: [SIMD3<Double>]) {
        if let b = target.block {
            for p in points { blocks[b].bounds.add(p) }
        } else {
            for p in points { modelBounds.add(p) }
        }
    }

    /// Target frame (metres) → output coordinates: plan view drops Z; then the unit scale.
    func out(_ p: SIMD3<Double>) -> SIMD3<Double> {
        plan ? SIMD3(p.x * k, p.y * k, 0) : p * k
    }

    func outVector(_ v: SIMD3<Double>) -> SIMD3<Double> {
        plan ? SIMD3(v.x, v.y, 0) : v
    }

    /// The node plane in output coordinates.
    func plane(_ m: simd_double4x4) -> DXFPlane {
        DXFPlane(origin: out(m.columns.3.xyz), u: outVector(m.columns.0.xyz) * k, v: outVector(m.columns.1.xyz) * k)
    }

    // MARK: Curves

    /// A run of vertices with bulges (bulge of segment i → i+1), in the node's local plane.
    struct Chain {
        var points: [SIMD2<Double>]
        var bulges: [Double]
        var closed: Bool
        /// The single curve this chain came from, when it is one LINE or ARC.
        var single: Curve2D?
    }

    func writeCurves(_ set: CurveSet, transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        let p = plane(m)
        let stroke = set.strokeColor.map(DXFColourOut.init)
        let similar = p.isSimilarity && p.normal != nil
        var chains: [Chain] = []
        var others: [Curve2D] = []
        for curve in set.curves {
            switch curve {
            case let .line(a, b):
                appendSegment(&chains, from: a, to: b, bulge: 0, curve: curve)
            case let .polyline(points, closed):
                guard points.count >= 2 else { continue }
                if !closed, let last = chains.last, !last.closed, let end = last.points.last, near(end, points[0]) {
                    chains[chains.count - 1].points += points.dropFirst()
                    chains[chains.count - 1].bulges += Array(repeating: 0, count: points.count - 1)
                    chains[chains.count - 1].single = nil
                } else {
                    chains.append(Chain(points: points, bulges: Array(repeating: 0, count: points.count), closed: closed, single: nil))
                }
            case let .arc(c, r, a0, a1):
                var sweep = (a1 - a0).truncatingRemainder(dividingBy: 360)
                if sweep <= 1e-12 { sweep += 360 }
                if sweep >= 360 - 1e-9 { others.append(.circle(center: c, radius: r)); continue }
                guard similar else { others.append(curve); continue }
                let start = c + r * SIMD2(cos(a0 * .pi / 180), sin(a0 * .pi / 180))
                let end = c + r * SIMD2(cos(a1 * .pi / 180), sin(a1 * .pi / 180))
                appendSegment(&chains, from: start, to: end, bulge: tan(sweep * .pi / 180 / 4), curve: curve)
            case .circle, .cubicBezier:
                others.append(curve)
            }
        }
        // Close chains whose ends meet.
        for i in chains.indices where !chains[i].closed && chains[i].points.count > 2 {
            if let first = chains[i].points.first, let last = chains[i].points.last, near(first, last) {
                chains[i].points.removeLast()
                chains[i].closed = true
                chains[i].single = nil
            }
        }

        if let fill = set.fillColor {
            let closed = chains.filter(\.closed)
            let circles = others.filter { if case .circle = $0 { true } else { false } }
            if !closed.isEmpty || !circles.isEmpty {
                writeHatch(closed, circles: circles, plane: p, colour: DXFColourOut(set.strokeColor ?? fill), layer: layer, into: target)
                chains.removeAll(where: \.closed)
                others.removeAll { if case .circle = $0 { true } else { false } }
                report.converted("fill")
            }
        }

        for chain in chains { writeChain(chain, plane: p, colour: stroke, layer: layer, into: target) }
        for curve in others { writeOther(curve, plane: p, colour: stroke, layer: layer, into: target) }
        if !similar, set.curves.contains(where: { if case .arc = $0 { true } else if case .circle = $0 { true } else { false } }) {
            report.approximated("curve", message: plan ? "Arcs in a tilted plane were drawn as polylines in plan view"
                                                        : "Arcs under an uneven scale were drawn as polylines")
        }
    }

    func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Bool {
        simd_distance(a, b) <= 1e-9 * max(1, simd_length(a), simd_length(b))
    }

    func appendSegment(_ chains: inout [Chain], from a: SIMD2<Double>, to b: SIMD2<Double>, bulge: Double, curve: Curve2D) {
        if let last = chains.last, !last.closed, let end = last.points.last, near(end, a) {
            chains[chains.count - 1].bulges[chains[chains.count - 1].bulges.count - 1] = bulge
            chains[chains.count - 1].points.append(b)
            chains[chains.count - 1].bulges.append(0)
            chains[chains.count - 1].single = nil
        } else {
            chains.append(Chain(points: [a, b], bulges: [bulge, 0], closed: false, single: curve))
        }
    }

    /// The OCS for a plane: the extrusion direction, chosen with a non-negative Z (so plan
    /// drawings use +Z), and whether that flips the plane's orientation.
    func ocs(for p: DXFPlane) -> (normal: SIMD3<Double>, basis: simd_double3x3, flipped: Bool) {
        var n = p.normal ?? SIMD3(0, 0, 1)
        var flipped = false
        if n.z < -1e-12 || (abs(n.z) <= 1e-12 && (n.y < 0 || (n.y == 0 && n.x < 0))) { n = -n; flipped = true }
        if abs(n.x) < 1e-12 && abs(n.y) < 1e-12 { n = SIMD3(0, 0, 1) }
        return (n, DXFGeometry.ocsBasis(n), flipped)
    }

    /// Local plane point → OCS (x, y) and elevation.
    func ocsPoint(_ q: SIMD2<Double>, plane p: DXFPlane, basis: simd_double3x3) -> SIMD3<Double> {
        basis.transpose * p.point(q)
    }

    func writeChain(_ chain: Chain, plane p: DXFPlane, colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        let world = chain.points.map(p.point)
        extend(target, world)
        if case let .line(a, b)? = chain.single {
            entity("LINE", layer: layer, colour: colour, in: target) { w in
                w.tag(100, "AcDbLine"); w.point(10, p.point(a)); w.point(11, p.point(b))
            }
            return
        }
        let (n, basis, flipped) = ocs(for: p)
        if case let .arc(c, r, a0, a1)? = chain.single {
            writeArc(centre: c, radius: r, from: a0, to: a1, plane: p, colour: colour, layer: layer, into: target)
            return
        }
        guard p.normal != nil else {
            // A degenerate plane (seen edge-on in plan): straight segments.
            writeSegments(world, closed: chain.closed, colour: colour, layer: layer, into: target)
            return
        }
        let local = chain.points.map { ocsPoint($0, plane: p, basis: basis) }
        let elevation = local.first?.z ?? 0
        entity("LWPOLYLINE", layer: layer, colour: colour, in: target) { w in
            w.tag(100, "AcDbPolyline"); w.tag(90, local.count); w.tag(70, chain.closed ? 1 : 0)
            if elevation != 0 { w.tag(38, elevation) }
            for (i, q) in local.enumerated() {
                w.point(10, SIMD2(q.x, q.y))
                let b = i < chain.bulges.count ? chain.bulges[i] : 0
                if b != 0 { w.tag(42, flipped ? -b : b) }
            }
            w.extrusion(n)
        }
    }

    func writeSegments(_ points: [SIMD3<Double>], closed: Bool, colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        let n = closed ? points.count : points.count - 1
        guard n > 0 else { return }
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % points.count]
            guard simd_distance(a, b) > 0 else { continue }
            entity("LINE", layer: layer, colour: colour, in: target) { w in
                w.tag(100, "AcDbLine"); w.point(10, a); w.point(11, b)
            }
        }
    }

    func writeArc(centre c: SIMD2<Double>, radius r: Double, from a0: Double?, to a1: Double?, plane p: DXFPlane,
                  colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        let (n, basis, flipped) = ocs(for: p)
        let centre = ocsPoint(c, plane: p, basis: basis)
        let radius = r * simd_length(p.u)
        let ux = basis.transpose * p.u
        let phi = atan2(ux.y, ux.x) * 180 / .pi
        extend(target, [p.point(c - SIMD2(r, r)), p.point(c + SIMD2(r, r)), p.point(c + SIMD2(r, -r)), p.point(c + SIMD2(-r, r))])
        guard let a0, let a1 else {
            entity("CIRCLE", layer: layer, colour: colour, in: target) { w in
                w.tag(100, "AcDbCircle"); w.point(10, centre); w.tag(40, radius); w.extrusion(n)
            }
            return
        }
        // Local angle θ maps to φ + θ in the OCS, or φ − θ when the plane is flipped (then the arc runs the other way).
        let (start, end) = flipped ? (phi - a1, phi - a0) : (phi + a0, phi + a1)
        entity("ARC", layer: layer, colour: colour, in: target) { w in
            w.tag(100, "AcDbCircle"); w.point(10, centre); w.tag(40, radius); w.extrusion(n)
            w.tag(100, "AcDbArc"); w.tag(50, normalizedDegrees(start)); w.tag(51, normalizedDegrees(end))
        }
    }

    func normalizedDegrees(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 360)
        if x < 0 { x += 360 }
        if abs(x) < 1e-10 || abs(x - 360) < 1e-10 { x = 0 }
        return x
    }

    func writeOther(_ curve: Curve2D, plane p: DXFPlane, colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        let similar = p.isSimilarity && p.normal != nil
        switch curve {
        case let .circle(c, r):
            if similar {
                writeArc(centre: c, radius: r, from: nil, to: nil, plane: p, colour: colour, layer: layer, into: target)
            } else {
                writeSampled(sampleArc(c, r, 0, 360), closed: true, plane: p, colour: colour, layer: layer, into: target)
            }
        case let .arc(c, r, a0, a1):
            var end = a1
            while end <= a0 { end += 360 }
            writeSampled(sampleArc(c, r, a0, end), closed: false, plane: p, colour: colour, layer: layer, into: target)
        case let .cubicBezier(points, _):
            writeSpline(points.map(p.point), colour: colour, layer: layer, into: target)
        case .line, .polyline:
            break
        }
    }

    func sampleArc(_ c: SIMD2<Double>, _ r: Double, _ a0: Double, _ a1: Double) -> [SIMD2<Double>] {
        let steps = max(4, Int(ceil(abs(a1 - a0) / 7.5)))
        return (0...steps).map { i in
            let a = (a0 + (a1 - a0) * Double(i) / Double(steps)) * .pi / 180
            return c + r * SIMD2(cos(a), sin(a))
        }
    }

    func writeSampled(_ points: [SIMD2<Double>], closed: Bool, plane p: DXFPlane, colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        var pts = points
        if closed, pts.count > 2, let f = pts.first, let l = pts.last, near(f, l) { pts.removeLast() }
        writeChain(Chain(points: pts, bulges: Array(repeating: 0, count: pts.count), closed: closed, single: nil),
                   plane: p, colour: colour, layer: layer, into: target)
    }

    /// A piecewise cubic Bézier (p0, c1, c2, p1, …; output coordinates) as a clamped cubic SPLINE.
    func writeSpline(_ points: [SIMD3<Double>], colour: DXFColourOut?, layer: String, into target: DXFTarget) {
        guard points.count >= 4, (points.count - 1) % 3 == 0 else {
            if points.count >= 2 { writeSegments(points, closed: false, colour: colour, layer: layer, into: target) }
            return
        }
        extend(target, points)
        let spans = (points.count - 1) / 3
        var knots: [Double] = [0, 0, 0, 0]
        for i in 1..<spans { knots += [Double(i), Double(i), Double(i)] }
        knots += Array(repeating: Double(spans), count: 4)
        let normal = DXFGeometry.planeFrame(for: points).map { $0.columns.2.xyz }
        entity("SPLINE", layer: layer, colour: colour, in: target) { w in
            w.tag(100, "AcDbSpline")
            if let normal { w.point(210, normal) }
            w.tag(70, normal != nil ? 8 : 0); w.tag(71, 3); w.tag(72, knots.count); w.tag(73, points.count); w.tag(74, 0)
            w.tag(42, 1e-10); w.tag(43, 1e-10)
            for u in knots { w.tag(40, u) }
            for q in points { w.point(10, q) }
        }
    }

    func writeHatch(_ chains: [Chain], circles: [Curve2D], plane p: DXFPlane, colour: DXFColourOut, layer: String, into target: DXFTarget) {
        let (n, basis, flipped) = ocs(for: p)
        var paths: [(points: [SIMD3<Double>], bulges: [Double])] = []
        for chain in chains {
            paths.append((chain.points.map { ocsPoint($0, plane: p, basis: basis) }, chain.bulges.map { flipped ? -$0 : $0 }))
            extend(target, chain.points.map(p.point))
        }
        for case let .circle(c, r) in circles {
            // A circle as two half-circle bulges (bulge 1 = 180°).
            let a = c + SIMD2(r, 0), b = c - SIMD2(r, 0)
            paths.append(([ocsPoint(a, plane: p, basis: basis), ocsPoint(b, plane: p, basis: basis)], [1, 1].map { flipped ? -$0 : $0 }))
            extend(target, [p.point(c - SIMD2(r, r)), p.point(c + SIMD2(r, r))])
        }
        guard let elevation = paths.first?.points.first?.z else { return }
        entity("HATCH", layer: layer, colour: colour, in: target) { w in
            w.tag(100, "AcDbHatch"); w.point(10, SIMD3(0, 0, elevation)); w.point(210, n)
            w.tag(2, "SOLID"); w.tag(70, 1); w.tag(71, 0); w.tag(91, paths.count)
            for path in paths {
                let hasBulge = path.bulges.contains { $0 != 0 }
                w.tag(92, 3); w.tag(72, hasBulge ? 1 : 0); w.tag(73, 1); w.tag(93, path.points.count)
                for (i, q) in path.points.enumerated() {
                    w.point(10, SIMD2(q.x, q.y))
                    if hasBulge { w.tag(42, i < path.bulges.count ? path.bulges[i] : 0) }
                }
                w.tag(97, 0)
            }
            w.tag(75, 0); w.tag(76, 1); w.tag(98, 0)
        }
    }

    // MARK: Items and meshes

    func writeItems(_ items: [GeometryItem], transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        for item in items {
            let t = m * item.transform.matrix
            switch item.source {
            case .mesh(let ref):
                guard let mesh = document.meshes[ref.meshID] else {
                    report.lost("mesh", message: "A mesh referenced by a node is missing from the document", source: ref.meshID.uuidString)
                    continue
                }
                try writeMesh(mesh, materials: ref.materials, transform: t, layer: layer, into: target)
            case .symbol(let symbolID):
                _ = try writeSymbolInsert(symbolID, transform: t, layer: layer, into: target, node: nil)
            }
        }
    }

    func writeMesh(_ mesh: StageMesh, materials: [MaterialID?], transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        let world = mesh.positions.map { out((m * SIMD4(SIMD3<Double>($0), 1)).xyz) }
        guard !world.isEmpty else { return }
        if plan {
            // Top view: the outline (convex hull) of the projected vertices.
            let hull = DXFHull.convex(world.map { SIMD2($0.x, $0.y) })
            guard hull.count >= 2 else { return }
            let colour = meshColour(materials, slot: mesh.parts.first?.materialSlot ?? 0)
            extend(target, world)
            writeChain(Chain(points: hull, bulges: Array(repeating: 0, count: hull.count), closed: hull.count > 2, single: nil),
                       plane: DXFPlane(origin: .zero, u: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0)), colour: colour, layer: layer, into: target)
            report.approximated("mesh", message: "Meshes are drawn as their outline in plan view", source: mesh.id.uuidString)
            return
        }
        extend(target, world)
        let flip = m.determinant < 0
        for slot in Set(mesh.parts.map(\.materialSlot)).sorted() {
            var triangles: [(UInt32, UInt32, UInt32)] = []
            for part in mesh.parts where part.materialSlot == slot {
                var i = 0
                while i + 2 < part.indices.count {
                    let a = part.indices[i], b = part.indices[i + 1], c = part.indices[i + 2]
                    i += 3
                    guard Int(max(a, b, c)) < world.count, a != b, b != c, a != c else { continue }
                    triangles.append(flip ? (a, c, b) : (a, b, c))
                }
            }
            guard !triangles.isEmpty else { continue }
            let colour = meshColour(materials, slot: slot)
            if useFaces {
                for (a, b, c) in triangles {
                    try tick()
                    entity("3DFACE", layer: layer, colour: colour, in: target) { w in
                        w.tag(100, "AcDbFace")
                        w.point(10, world[Int(a)]); w.point(11, world[Int(b)]); w.point(12, world[Int(c)]); w.point(13, world[Int(c)])
                    }
                }
            } else {
                try writePolyface(world, triangles: triangles, colour: colour, layer: layer, into: target)
            }
        }
        report.converted("mesh")
    }

    /// A parametric deck (D1-01): in plan, the outline of every platform (the seams); in 3D, one
    /// polyface mesh per surface (tops, frames, legs, skirts, rails) in the surface's colour.
    func writeDeck(_ layout: DeckLayout, transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        if plan {
            let p = plane(m)
            for platform in layout.platforms {
                let lo = platform.center - platform.size / 2, hi = platform.center + platform.size / 2
                try tick()
                writeChain(Chain(points: [lo, SIMD2(hi.x, lo.y), hi, SIMD2(lo.x, hi.y)], bulges: [0, 0, 0, 0], closed: true, single: nil),
                           plane: p, colour: nil, layer: layer, into: target)
            }
            return
        }
        let mesh = layout.mesh()
        let world = mesh.positions.map { out((m * SIMD4(SIMD3<Double>($0), 1)).xyz) }
        guard !world.isEmpty else { return }
        extend(target, world)
        let flip = m.determinant < 0
        for part in mesh.parts {
            var triangles: [(UInt32, UInt32, UInt32)] = []
            var i = 0
            while i + 2 < part.indices.count {
                let a = part.indices[i], b = part.indices[i + 1], c = part.indices[i + 2]
                i += 3
                triangles.append(flip ? (a, c, b) : (a, b, c))
            }
            guard !triangles.isEmpty, part.materialSlot < layout.surfaces.count else { continue }
            let colour = DXFColourOut(layout.material(for: layout.surfaces[part.materialSlot]).color)
            if useFaces {
                for (a, b, c) in triangles {
                    try tick()
                    entity("3DFACE", layer: layer, colour: colour, in: target) { w in
                        w.tag(100, "AcDbFace")
                        w.point(10, world[Int(a)]); w.point(11, world[Int(b)]); w.point(12, world[Int(c)]); w.point(13, world[Int(c)])
                    }
                }
            } else {
                try writePolyface(world, triangles: triangles, colour: colour, layer: layer, into: target)
            }
        }
    }

    /// A parametric LED wall or line array (D1-02): its plan detail (every column's face along
    /// the curve, the boxes, the aiming line) in plan, its solids as faces in 3D.
    func writeParametric(_ model: ParametricModel, transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        if plan {
            let p = plane(m)
            for segment in model.planSegments {
                try tick()
                let a = SIMD2(segment.a.x, segment.a.y), b = SIMD2(segment.b.x, segment.b.y)
                writeChain(Chain(points: [a, b], bulges: [0, 0], closed: false, single: nil), plane: p, colour: nil, layer: layer, into: target)
            }
            return
        }
        let mesh = model.mesh(name: "Parametric")
        let world = mesh.positions.map { out((m * SIMD4(SIMD3<Double>($0), 1)).xyz) }
        guard !world.isEmpty else { return }
        extend(target, world)
        let flip = m.determinant < 0
        let materials = model.solidMaterials
        for part in mesh.parts {
            var triangles: [(UInt32, UInt32, UInt32)] = []
            var i = 0
            while i + 2 < part.indices.count {
                let a = part.indices[i], b = part.indices[i + 1], c = part.indices[i + 2]
                i += 3
                triangles.append(flip ? (a, c, b) : (a, b, c))
            }
            guard !triangles.isEmpty, part.materialSlot < materials.count else { continue }
            let colour = DXFColourOut(model.materials[materials[part.materialSlot]].color)
            if useFaces {
                for (a, b, c) in triangles {
                    try tick()
                    entity("3DFACE", layer: layer, colour: colour, in: target) { w in
                        w.tag(100, "AcDbFace")
                        w.point(10, world[Int(a)]); w.point(11, world[Int(b)]); w.point(12, world[Int(c)]); w.point(13, world[Int(c)])
                    }
                }
            } else {
                try writePolyface(world, triangles: triangles, colour: colour, layer: layer, into: target)
            }
        }
    }

    func meshColour(_ materials: [MaterialID?], slot: Int) -> DXFColourOut? {
        guard slot < materials.count, let id = materials[slot], let material = document.materials[id] else { return nil }
        return DXFColourOut(material.baseColor)
    }

    /// One POLYLINE (polyface) per chunk of at most 32,767 vertices and faces.
    func writePolyface(_ positions: [SIMD3<Double>], triangles: [(UInt32, UInt32, UInt32)], colour: DXFColourOut?,
                       layer: String, into target: DXFTarget) throws {
        let limit = 32767
        var start = 0
        var chunks = 0
        while start < triangles.count {
            var map: [UInt32: Int] = [:]
            var verts: [SIMD3<Double>] = []
            var faces: [(Int, Int, Int)] = []
            var i = start
            while i < triangles.count, faces.count < limit {
                let (a, b, c) = triangles[i]
                let newCount = [a, b, c].filter { map[$0] == nil }.count
                if verts.count + newCount > limit { break }
                func index(_ v: UInt32) -> Int {
                    if let j = map[v] { return j }
                    verts.append(positions[Int(v)]); map[v] = verts.count
                    return verts.count
                }
                faces.append((index(a), index(b), index(c)))
                i += 1
            }
            start = i
            chunks += 1
            try tick()
            let polyline = entity("POLYLINE", layer: layer, colour: colour, in: target) { w in
                w.tag(100, "AcDbPolyFaceMesh"); w.tag(66, 1); w.point(10, SIMD3<Double>.zero)
                w.tag(70, 64); w.tag(71, verts.count); w.tag(72, faces.count)
            }
            var w = DXFTagWriter(reserving: (verts.count + faces.count) * 120)
            let savedInvisible = currentInvisible
            func sub(_ type: String) {
                w.tag(0, type); w.tag(5, handles.fresh()); w.tag(330, polyline); w.tag(100, "AcDbEntity"); w.tag(8, layer)
                if savedInvisible { w.tag(60, 1) }
            }
            for v in verts {
                sub("VERTEX"); w.tag(100, "AcDbVertex"); w.tag(100, "AcDbPolyFaceMeshVertex"); w.point(10, v); w.tag(70, 192)
            }
            for (a, b, c) in faces {
                sub("VERTEX"); w.tag(100, "AcDbFaceRecord"); w.point(10, SIMD3<Double>.zero); w.tag(70, 128)
                w.tag(71, a); w.tag(72, b); w.tag(73, c)
            }
            sub("SEQEND")
            append(w, to: target)
        }
        if chunks > 1 {
            report.approximated("mesh", message: "A mesh with more than 32,767 vertices was split into \(chunks) polyface meshes")
        }
    }

    // MARK: Text

    /// The frame of a text: insertion point, rotation (degrees, in the OCS), height and normal.
    func textFrame(_ m: simd_double4x4, height: Double, billboard: Bool) -> DXFTextFrame {
        var p = plane(m)
        if billboard || plan {
            // Lay the text flat and readable: keep the direction of local X as seen from above.
            var dir = SIMD3(p.u.x, p.u.y, 0)
            if simd_length(dir) < 1e-12 { dir = SIMD3(k, 0, 0) }
            let scale = billboard ? k : max(simd_length(SIMD3(p.v.x, p.v.y, 0)), simd_length(SIMD3(p.u.x, p.u.y, 0)), 1e-300)
            let x = simd_normalize(dir) * (billboard ? k : scale)
            p = DXFPlane(origin: p.origin, u: x, v: SIMD3(-x.y, x.x, 0))
        }
        let (n, basis, _) = ocsForText(p)
        let ux = basis.transpose * p.u
        let rotation = normalizedDegrees(atan2(ux.y, ux.x) * 180 / .pi)
        let h = height * max(simd_length(p.v), 1e-300)
        return DXFTextFrame(insert: basis.transpose * p.origin, rotation: rotation, height: h, normal: n, basis: basis)
    }

    /// Text keeps the plane's own normal (a flipped text stays mirrored, as the geometry is).
    func ocsForText(_ p: DXFPlane) -> (SIMD3<Double>, simd_double3x3, Bool) {
        var n = p.normal ?? SIMD3(0, 0, 1)
        if abs(n.x) < 1e-12 && abs(n.y) < 1e-12 { n = SIMD3(0, 0, n.z < 0 ? -1 : 1) }
        return (n, DXFGeometry.ocsBasis(n), false)
    }

    func writeAnnotation(_ a: Annotation, transform m: simd_double4x4, layer: String, into target: DXFTarget) throws {
        let f = textFrame(m, height: a.textHeight, billboard: a.isBillboard)
        let worldInsert = out(m.columns.3.xyz)
        extend(target, [worldInsert])
        let lines = a.text.components(separatedBy: CharacterSet.newlines)
        if lines.count <= 1 {
            entity("TEXT", layer: layer, colour: nil, in: target) { w in
                writeTextBody(&w, text: a.text, frame: f)
                w.tag(100, "AcDbText")
            }
        } else {
            let chunks = DXFString.chunks(DXFString.mtext(a.text))
            let direction = f.basis * SIMD3(cos(f.rotation * .pi / 180), sin(f.rotation * .pi / 180), 0)
            entity("MTEXT", layer: layer, colour: nil, in: target) { w in
                w.tag(100, "AcDbMText"); w.point(10, f.basis * f.insert); w.tag(40, f.height); w.tag(41, 0.0)
                w.tag(71, 1); w.tag(72, 5)
                for chunk in chunks.dropLast() { w.tag(3, chunk) }
                w.tag(1, chunks.last ?? "")
                w.tag(7, "Standard"); w.extrusion(f.normal); w.point(11, direction)
            }
        }
        if a.isBillboard { report.approximated("annotation", message: "Billboard text was laid flat") }
        if a.leader.count >= 2 {
            let pts = a.leader.map { out((m * SIMD4($0, 1)).xyz) }
            if a.leader.allSatisfy({ abs($0.z) < 1e-12 }) {
                writeChain(Chain(points: a.leader.map { SIMD2($0.x, $0.y) }, bulges: Array(repeating: 0, count: a.leader.count), closed: false, single: nil),
                           plane: plane(m), colour: nil, layer: layer, into: target)
            } else {
                writeSegments(pts, closed: false, colour: nil, layer: layer, into: target)
            }
            report.approximated("annotation", message: "Leaders are written as polylines without arrowheads")
        }
    }

    /// AcDbText fields shared by TEXT, ATTDEF and ATTRIB.
    func writeTextBody(_ w: inout DXFTagWriter, text: String, frame f: DXFTextFrame) {
        w.tag(100, "AcDbText"); w.point(10, f.insert); w.tag(40, f.height); w.tag(1, DXFString.text(text))
        if f.rotation != 0 { w.tag(50, f.rotation) }
        w.tag(7, "Standard"); w.extrusion(f.normal)
    }

    // MARK: Dimensions (D2-01)

    /// A linear dimension as the geometry a DXF DIMENSION draws: dimension and extension lines,
    /// 45° ticks and the value as centred TEXT, on the node's layer. Attached ends are read live,
    /// so the file shows the dimension where the geometry is now.
    func writeDimension(_ node: StageNode, _ a: Annotation, transform m: simd_double4x4, layer: String, into target: DXFTarget) {
        guard let dim = a.dimension else { return }
        let pts = document.resolvedDimensionPoints(node.id) ?? (dim.start, dim.end, false, false)
        let g = dim.geometry(start: pts.start, end: pts.end, textHeight: a.textHeight)
        let p = plane(m)
        for (s, e) in g.segments where simd_distance(s, e) > 1e-12 {
            writeChain(Chain(points: [s, e], bulges: [0, 0], closed: false, single: .line(start: s, end: e)),
                       plane: p, colour: nil, layer: layer, into: target)
        }
        // The text in the dimension's plane, centred on its point, along the dimension line.
        let label = dim.label(for: g.value, units: document.units)
        let dir = SIMD2(cos(g.textAngle), sin(g.textAngle))
        let textPlane = DXFPlane(origin: p.point(g.textPosition), u: p.u * dir.x + p.v * dir.y, v: p.v * dir.x - p.u * dir.y)
        let (n, basis, _) = ocsForText(textPlane)
        let ux = basis.transpose * textPlane.u
        let rotation = normalizedDegrees(atan2(ux.y, ux.x) * 180 / .pi)
        let height = a.textHeight * max(simd_length(textPlane.v), 1e-300)
        let insert = basis.transpose * textPlane.origin
        extend(target, [textPlane.origin])
        entity("TEXT", layer: layer, colour: nil, in: target) { w in
            w.tag(100, "AcDbText"); w.point(10, insert); w.tag(40, height); w.tag(1, DXFString.text(label))
            if rotation != 0 { w.tag(50, rotation) }
            w.tag(7, "Standard"); w.tag(72, 1); w.point(11, insert); w.extrusion(n)
            w.tag(100, "AcDbText")
        }
        report.approximated("dimension", message: "Dimensions are written as lines and text, not as DXF DIMENSION entities")
    }

    // MARK: Symbols

    /// The block for a symbol, written on first use. Nil for a recursive symbol.
    func symbolBlock(_ id: SymbolID, depth: Int) throws -> Int? {
        if let b = symbolBlocks[id] { return b }
        guard let symbol = document.symbol(id), !symbolsInProgress.contains(id), depth < 32 else { return nil }
        symbolsInProgress.insert(id)
        let saved = (pendingHandle, currentXData, currentInvisible)
        defer {
            symbolsInProgress.remove(id)
            (pendingHandle, currentXData, currentInvisible) = saved
        }
        let index = newBlock(named: symbol.name, fallback: "Symbol", blockHandle: symbol.foreignData["dxf.handle"])
        symbolBlocks[id] = index
        let target = DXFTarget(block: index, defaultLayer: "0", depth: depth + 1)
        for root in symbol.rootNodeIDs {
            guard let node = document.node(root) else { continue }
            try emit(root, transform: node.transform.matrix, into: target)
        }
        report.converted("symbol")
        return index
    }

    func newBlock(named raw: String, fallback: String, blockHandle: String?) -> Int {
        var name = DXFString.tableName(raw.hasPrefix("*") ? String(raw.drop { $0 == "*" }) : raw, fallback: fallback)
        if blockNamesUsed.contains(name.uppercased()) || name.uppercased().hasPrefix("*") {
            var n = 2
            while blockNamesUsed.contains("\(name)_\(n)".uppercased()) { n += 1 }
            name = "\(name)_\(n)"
        }
        blockNamesUsed.insert(name.uppercased())
        let record = handles.fresh()
        let begin = handles.claimOrFresh(blockHandle)
        blocks.append(DXFBlockOut(name: name, recordHandle: record, blockHandle: begin, endHandle: handles.fresh()))
        return blocks.count - 1
    }

    /// INSERT parameters for a transform (target frame, metres), or nil if it has shear.
    func insertParameters(_ m: simd_double4x4) -> (point: SIMD3<Double>, scale: SIMD3<Double>, rotation: Double, normal: SIMD3<Double>)? {
        var c0 = m.columns.0.xyz, c1 = m.columns.1.xyz, c2 = m.columns.2.xyz
        let t = out(m.columns.3.xyz)
        if plan {
            // Only horizontal placements keep a flattened block flat.
            let tol = 1e-9 * max(simd_length(c0), simd_length(c1), simd_length(c2))
            guard abs(c0.z) <= tol, abs(c1.z) <= tol, abs(c2.x) <= tol, abs(c2.y) <= tol else { return nil }
            c2 = SIMD3(0, 0, 1)
            c0.z = 0; c1.z = 0
        }
        let l0 = simd_length(c0), l1 = simd_length(c1), l2 = simd_length(c2)
        guard l0 > 0, l1 > 0, l2 > 0 else { return nil }
        let tol = 1e-9
        guard abs(simd_dot(c0, c1)) <= tol * l0 * l1, abs(simd_dot(c0, c2)) <= tol * l0 * l2, abs(simd_dot(c1, c2)) <= tol * l1 * l2 else { return nil }
        var n = c2 / l2
        var sz = l2
        if n.z < -1e-12 || (abs(n.z) <= 1e-12 && (n.y < 0 || (n.y == 0 && n.x < 0))) { n = -n; sz = -sz }
        if abs(n.x) < 1e-12 && abs(n.y) < 1e-12 { n = SIMD3(0, 0, 1) }
        let basis = DXFGeometry.ocsBasis(n)
        let a = basis.transpose * c0
        let angle = atan2(a.y, a.x)
        let b = basis.transpose * c1
        let sy = simd_dot(SIMD2(b.x, b.y), SIMD2(-sin(angle), cos(angle)))
        return (basis.transpose * t, SIMD3(l0, sy, plan ? 1 : sz), normalizedDegrees(angle * 180 / .pi), n)
    }

    /// Writes an INSERT of a symbol (or explodes it). Returns the INSERT handle, if one was written.
    func writeSymbolInsert(_ id: SymbolID, transform m: simd_double4x4, layer: String, into target: DXFTarget,
                           node: StageNode?) throws -> String? {
        guard let block = try symbolBlock(id, depth: target.depth) else {
            report.lost("symbolInstance", message: "Symbol \(id.uuidString) is missing or contains itself", source: node?.id.uuidString)
            return nil
        }
        guard let ins = insertParameters(m) else {
            // Explode: write the content here, with the instance's layer for layer-less content.
            guard let symbol = document.symbol(id) else { return nil }
            let inner = DXFTarget(block: target.block, defaultLayer: layer, depth: target.depth + 1)
            let saved = (pendingHandle, currentXData, currentInvisible)
            for root in symbol.rootNodeIDs {
                guard let n = document.node(root) else { continue }
                try emit(root, transform: m * n.transform.matrix, into: inner)
            }
            (pendingHandle, currentXData, currentInvisible) = saved
            report.approximated("symbolInstance", message: plan ? "A tilted symbol instance was exploded in plan view"
                                                                : "A symbol instance with a sheared transform was exploded",
                                source: node?.id.uuidString)
            return nil
        }
        return writeInsert(block: block, ins, layer: layer, into: target, attributes: [], transform: m)
    }

    struct AttributeOut {
        var tag: String
        var value: String
        var visible: Bool
        /// The attribute's text frame in the target (metres).
        var frame: simd_double4x4
        var height: Double
        var handle: String?
    }

    @discardableResult
    func writeInsert(block: Int, _ ins: (point: SIMD3<Double>, scale: SIMD3<Double>, rotation: Double, normal: SIMD3<Double>),
                     layer: String, into target: DXFTarget, attributes: [AttributeOut], transform m: simd_double4x4) -> String {
        let name = blocks[block].name
        var placement = m
        if plan { placement.columns.2 = SIMD4(0, 0, 1, 0); placement.columns.3.z = 0 }
        // Extents: the block's content through the insert.
        let k4 = simd_double4x4(diagonal: SIMD4(k, k, k, 1)), kInv = simd_double4x4(diagonal: SIMD4(1 / k, 1 / k, 1 / k, 1))
        let blockBounds = blocks[block].bounds
        if let b = target.block { blocks[b].bounds.add(blockBounds, transform: k4 * placement * kInv) } else { modelBounds.add(blockBounds, transform: k4 * placement * kInv) }
        extend(target, [out(m.columns.3.xyz)])

        let handle = entity("INSERT", layer: layer, colour: nil, in: target) { w in
            w.tag(100, "AcDbBlockReference")
            if !attributes.isEmpty { w.tag(66, 1) }
            w.tag(2, name); w.point(10, ins.point)
            if ins.scale.x != 1 { w.tag(41, ins.scale.x) }
            if ins.scale.y != 1 { w.tag(42, ins.scale.y) }
            if ins.scale.z != 1 { w.tag(43, ins.scale.z) }
            if ins.rotation != 0 { w.tag(50, ins.rotation) }
            w.extrusion(ins.normal)
        }
        guard !attributes.isEmpty else { return handle }
        var w = DXFTagWriter()
        let invisibleEntity = currentInvisible
        for a in attributes {
            let f = textFrame(a.frame, height: a.height, billboard: false)
            w.tag(0, "ATTRIB"); w.tag(5, handles.claimOrFresh(a.handle)); w.tag(330, handle)
            w.tag(100, "AcDbEntity"); w.tag(8, layer)
            if invisibleEntity { w.tag(60, 1) }
            writeTextBody(&w, text: a.value, frame: f)
            w.tag(100, "AcDbAttribute"); w.tag(280, 0); w.tag(2, a.tag); w.tag(70, a.visible ? 0 : 1)
            report.converted("entity.ATTRIB")
        }
        w.tag(0, "SEQEND"); w.tag(5, handles.fresh()); w.tag(330, handle); w.tag(100, "AcDbEntity"); w.tag(8, layer)
        append(w, to: target)
        return handle
    }

    func writeInstance(_ node: StageNode, symbolID: SymbolID, transform m: simd_double4x4, layer: String,
                       into target: DXFTarget) throws -> Set<NodeID> {
        // Imported block attributes: dxf.attribute.<TAG>; visible ones also came back as child
        // annotations tagged with dxf.attributeTag, which give their position.
        let prefix = "dxf.attribute."
        let tags = node.foreignData.keys.filter { $0.hasPrefix(prefix) }.sorted()
        guard !tags.isEmpty, let block = try symbolBlock(symbolID, depth: target.depth), let ins = insertParameters(m) else {
            _ = try writeSymbolInsert(symbolID, transform: m, layer: layer, into: target, node: node)
            report.converted("node.symbolInstance")
            return []
        }
        var consumed = Set<NodeID>()
        var attributes: [AttributeOut] = []
        let saved = pendingHandle
        for key in tags {
            let tag = String(key.dropFirst(prefix.count))
            let value = node.foreignData[key] ?? ""
            if let child = document.children(of: node.id).first(where: { $0.foreignData["dxf.attributeTag"] == tag }),
               case .annotation(let a) = child.kind {
                consumed.insert(child.id)
                attributes.append(AttributeOut(tag: tag, value: value, visible: isShown(child), frame: m * child.transform.matrix,
                                               height: a.textHeight, handle: child.foreignData["dxf.handle"]))
            } else {
                attributes.append(AttributeOut(tag: tag, value: value, visible: false, frame: m, height: 0.1, handle: nil))
            }
        }
        pendingHandle = saved
        writeInsert(block: block, ins, layer: layer, into: target, attributes: attributes, transform: m)
        report.converted("node.symbolInstance")
        return consumed
    }

    // MARK: Products

    func productBox(for p: ParametricObject) -> DXFProductBox {
        let product = p.catalogProductID.flatMap { catalog.product(id: $0) }
        var size: SIMD3<Double>     // width, depth, height
        var shape = product?.shape
        if let product {
            size = product.size
        } else {
            switch p.typeID {
            case .deck: size = [2, 1, 0.4]; shape = .stageDeck
            case .stairs: size = [1, 1.2, 1]
            case .truss: size = [3, 0.29, 0.29]; shape = .boxTruss
            case .roof: size = [14, 12, 9]
            case .tent: size = [3, 3, 3]
            case .support: size = [0.3, 0.3, 0.55]
            case .videoScreen: size = [3, 0.1, 2]
            case .projector: size = [0.5, 0.6, 0.25]
            case .barrier: size = [1.2, 1.0, 1.2]
            case .mobileStage: size = [10, 8, 8]
            default: size = [0.5, 0.5, 0.5]
            }
        }
        func length(_ key: String) -> Double? { p.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        if let w = length("width") { size.x = w }
        if let h = length("height") { size.z = h }
        if let d = length("depth") { size.y = d }
        if let c = length("clearance") { size.z = c }
        let isTrussSpan = shape.map { [.boxTruss, .triangleTruss, .ladderTruss].contains($0) } ?? (p.typeID == .truss)
        if isTrussSpan {
            if let l = length("length") { size.x = l }
            if let s = length("size") { size.y = s; size.z = s }
        }
        let quantity = max(1, p.parameters["quantity"]?.intValue ?? 1)
        let hung = p.parameters["hung"]?.boolValue ?? false
        var zMin = 0.0
        if shape == .subwoofer { size.x = size.x * Double(quantity) + 0.02 * Double(quantity - 1) }
        if shape == .lineArrayBox { size.z *= Double(quantity) }
        if hung { zMin = -size.z }
        let id = p.catalogProductID ?? p.typeID.rawValue
        let model = product.map { "\($0.brand) \($0.model)" } ?? p.typeID.rawValue
        return DXFProductBox(key: "param:\(id)", label: product?.model ?? p.typeID.rawValue, productID: p.catalogProductID ?? "",
                             model: model, size: size, zMin: zMin)
    }

    func productBox(for f: FixtureData) -> DXFProductBox {
        if let product = f.catalogProductID.flatMap({ catalog.product(id: $0) }) {
            let hangs = CatalogProduct.hangableFixtureShapes.contains(product.shape)
            return DXFProductBox(key: "fixture:\(product.id)", label: product.model, productID: product.id,
                                 model: "\(product.brand) \(product.model)", size: product.size, zMin: hangs ? -product.height : 0)
        }
        let type = f.gdtf.flatMap { document.fixtureTypes[$0.fixtureTypeID] }
        var size = SIMD3<Double>(0.3, 0.3, 0.3)
        if let models = type?.details?.models, !models.isEmpty {
            // GDTF models: length along X, width along Y, height along Z.
            size = SIMD3(models.map(\.length).max() ?? 0.3, models.map(\.width).max() ?? 0.3, models.map(\.height).max() ?? 0.3)
            if size.x <= 0 || size.y <= 0 || size.z <= 0 { size = SIMD3(0.3, 0.3, 0.3) }
        }
        let label = type.map { $0.name } ?? f.catalogProductID ?? "Fixture"
        let model = type.map { "\($0.manufacturer) \($0.name)" } ?? f.catalogProductID ?? "Fixture"
        return DXFProductBox(key: "gdtf:\(type?.id.uuidString ?? f.catalogProductID ?? "-")", label: label, productID: f.catalogProductID ?? "",
                             model: model, size: size, zMin: -size.z)
    }

    /// The block for a product box (one per product and size), with attribute definitions.
    func productBlock(_ box: DXFProductBox) -> Int {
        var rounded = box
        rounded.size = (box.size * 1e6).rounded(.toNearestOrEven) / 1e6
        rounded.zMin = (box.zMin * 1e6).rounded(.toNearestOrEven) / 1e6
        if let b = productBlocks[rounded] { return b }
        let base = "VS_" + rounded.label
        let variants = productNamesUsed[base.uppercased(), default: 0]
        productNamesUsed[base.uppercased()] = variants + 1
        let name = variants == 0 ? base
            : base + String(format: " %.0fx%.0fx%.0f", rounded.size.x * 1000, rounded.size.y * 1000, rounded.size.z * 1000)
        let index = newBlock(named: name, fallback: "VS_Product", blockHandle: nil)
        productBlocks[rounded] = index
        blocks[index].hasAttributes = true
        let target = DXFTarget(block: index, defaultLayer: "0", depth: 1)
        let saved = (pendingHandle, currentXData, currentInvisible)
        pendingHandle = nil; currentXData = []; currentInvisible = false
        defer { (pendingHandle, currentXData, currentInvisible) = saved }

        let s = rounded.size
        let lo = SIMD3(-s.x / 2, -s.y / 2, rounded.zMin), hi = SIMD3(s.x / 2, s.y / 2, rounded.zMin + s.z)
        let corners = (0..<8).map { i in
            out(SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z))
        }
        if plan {
            let rect = [SIMD2(lo.x, lo.y), SIMD2(hi.x, lo.y), SIMD2(hi.x, hi.y), SIMD2(lo.x, hi.y)]
            writeChain(Chain(points: rect, bulges: [0, 0, 0, 0], closed: true, single: nil),
                       plane: plane(matrix_identity_double4x4), colour: nil, layer: "0", into: target)
        } else {
            extend(target, corners)
            // Six quads, outward normals.
            let quads = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
            let polyline = entity("POLYLINE", layer: "0", colour: nil, in: target) { w in
                w.tag(100, "AcDbPolyFaceMesh"); w.tag(66, 1); w.point(10, SIMD3<Double>.zero); w.tag(70, 64); w.tag(71, 8); w.tag(72, 6)
            }
            var w = DXFTagWriter()
            func sub(_ type: String) { w.tag(0, type); w.tag(5, handles.fresh()); w.tag(330, polyline); w.tag(100, "AcDbEntity"); w.tag(8, "0") }
            for c in corners { sub("VERTEX"); w.tag(100, "AcDbVertex"); w.tag(100, "AcDbPolyFaceMeshVertex"); w.point(10, c); w.tag(70, 192) }
            for (a, b, c, d) in quads {
                sub("VERTEX"); w.tag(100, "AcDbFaceRecord"); w.point(10, SIMD3<Double>.zero); w.tag(70, 128)
                w.tag(71, a + 1); w.tag(72, b + 1); w.tag(73, c + 1); w.tag(74, d + 1)
            }
            sub("SEQEND")
            append(w, to: target)
        }
        // Attribute definitions: visible name, fixture ID and patch below the box; the rest hidden.
        let h = attributeHeight(rounded)
        for (tag, frame, visible) in attributeLayout(rounded) {
            let f = textFrame(frame, height: h, billboard: false)
            entity("ATTDEF", layer: "0", colour: nil, in: target) { w in
                writeTextBody(&w, text: "", frame: f)
                w.tag(100, "AcDbAttributeDefinition"); w.tag(280, 0); w.tag(3, tag.capitalized.replacingOccurrences(of: "_", with: " "))
                w.tag(2, tag); w.tag(70, visible ? 0 : 1)
            }
        }
        return index
    }

    func attributeHeight(_ box: DXFProductBox) -> Double {
        min(max(min(box.size.x, box.size.y) * 0.25, 0.05), 0.2)
    }

    /// Tag, frame in the block (metres) and visibility for each attribute.
    func attributeLayout(_ box: DXFProductBox) -> [(String, simd_double4x4, Bool)] {
        let h = attributeHeight(box)
        let x = -box.size.x / 2, y = -box.size.y / 2, z = box.zMin + box.size.z
        var rows: [String: Double] = ["NAME": 1, "FIXTURE_ID": 2, "PATCH": 3]
        rows["UNIT"] = 4
        return Self.attributeTags.map { tag in
            let row = rows[tag] ?? 0
            let visible = ["NAME", "FIXTURE_ID", "PATCH"].contains(tag)
            return (tag, DXFGeometry.translation(SIMD3(x, y - h * 1.5 * max(row, 1), z)), visible)
        }
    }

    func writeProduct(_ node: StageNode, box: DXFProductBox, transform m: simd_double4x4, layer: String,
                      into target: DXFTarget) throws -> Set<NodeID> {
        let block = productBlock(box)
        var values: [String: String] = ["NAME": node.name, "PRODUCT": box.productID, "MODEL": box.model]
        if case .fixture(let f) = node.kind {
            values["FIXTURE_ID"] = f.fixtureID ?? f.fixtureIDNumeric.map(String.init) ?? ""
            values["UNIT"] = f.unitNumber.map(String.init) ?? ""
            values["MODE"] = f.modeName ?? ""
            values["PATCH"] = f.patch.map { patch in
                patch.addresses.filter { $0.address > 0 }.sorted { $0.dmxBreak < $1.dmxBreak }
                    .map { String(format: "%d.%03d", $0.universe, $0.address) }.joined(separator: ", ")
            } ?? ""
        }
        guard let ins = insertParameters(m) else {
            // A product placed with shear or tilted in plan: draw the box outline in place.
            report.approximated("product", message: "“\(node.name)” could not be placed as a block; its box was drawn in place",
                                source: node.id.uuidString)
            let lo = SIMD3(-box.size.x / 2, -box.size.y / 2, box.zMin), hi = lo + box.size
            let corners = (0..<8).map { i in out((m * SIMD4(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z, 1)).xyz) }
            let edges = [(0, 1), (1, 3), (3, 2), (2, 0), (4, 5), (5, 7), (7, 6), (6, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
            extend(target, corners)
            for (a, b) in edges where simd_distance(corners[a], corners[b]) > 0 {
                entity("LINE", layer: layer, colour: nil, in: target) { w in
                    w.tag(100, "AcDbLine"); w.point(10, corners[a]); w.point(11, corners[b])
                }
            }
            return []
        }
        let attributes = attributeLayout(box).map { tag, frame, visible in
            AttributeOut(tag: tag, value: values[tag] ?? "", visible: visible, frame: m * frame,
                         height: attributeHeight(box), handle: nil)
        }
        writeInsert(block: block, ins, layer: layer, into: target, attributes: attributes, transform: m)
        if node.kind.fixture != nil, box.productID.isEmpty {
            report.approximated("product", message: "Fixture “\(node.name)” drawn as a box from its GDTF size", source: node.id.uuidString)
        }
        return []
    }
}

/// Andrew's monotone chain convex hull (counter-clockwise, no repeated end point).
enum DXFHull {
    static func convex(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let unique: Set<SIMD2<Double>> = Set(points.filter { $0.x.isFinite && $0.y.isFinite })
        let pts: [SIMD2<Double>] = unique.sorted { (a: SIMD2<Double>, b: SIMD2<Double>) -> Bool in
            a.x < b.x || (a.x == b.x && a.y < b.y)
        }
        guard pts.count > 2 else { return pts }
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Double>] = []
        for p in pts {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [SIMD2<Double>] = []
        for p in pts.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}
