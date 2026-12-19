import Foundation
import simd
import VisionStageCore

/// Imports an MVR (My Virtual Rig, DIN SPEC 15801) file: the scene graph of
/// `GeneralSceneDescription.xml`, the glTF/GLB geometry it references, and every GDTF it uses.
///
/// Mapping (R-01 §7, as tested in the core's `MVRMappingTests`):
/// - `Layer` → design layer, with its UUID and elevation (a layer matrix with more than a vertical
///   offset is folded into the layer's objects and reported).
/// - `Class` → class; `Position` → hanging position; `Symdef` → symbol definition whose content is
///   one free-geometry node (ID derived from the symdef UUID).
/// - `GroupObject` → group; `SceneObject` → free geometry (or a fixture if it has a `GDTFSpec`);
///   `FocusPoint` → focus point; `Fixture` → fixture; `Truss`, `Support`, `VideoScreen` and
///   `Projector` → parametric objects carrying the file's geometry.
/// - `Geometries` stay inline as geometry items (`Geometry3D` → mesh, `Symbol` → symbol item with
///   its UUID as `sourceID`).
/// - MVR UUIDs are reused as node, layer, class, symbol and position IDs, so a re-import through
///   ``ImportMergeCommand`` updates instead of duplicating. Missing, invalid or repeated UUIDs get
///   a ``DeterministicID`` from the object's path and a report entry.
/// - Elements VisionStage does not interpret (`Connections`, `Protocols`, `Overwrites`, `Sources`,
///   unknown future elements …) are kept as XML in the node's `foreignData` under `mvr.<Element>`.
///
/// Spaces: the scene is millimetres, Z up (``SourceSpace/mvrScene``; the user's unit and axis
/// overrides apply to it). glTF/GLB meshes are glTF space (metres, Y up) unless overridden with the
/// format settings below; 3DS meshes are millimetres, Z up, and need a decoder (I-06), otherwise
/// they are reported as lost.
///
/// Format settings:
/// - `mvr.gltfUnit`: `mm`, `cm`, `m`, `in` or `ft`, for exporters that write glTF in millimetres.
/// - `mvr.gltfUpAxis`: `y` or `z`.
/// - `mvr.loadGDTFGeometry` (default `true`): read the GDTF model meshes.
/// - `mvr.matchCatalog` (default `true`): match fixture types to the product catalog.
public struct MVRImporter: Importer {
    public var formats: [InterchangeFormat] { [.mvr] }
    public var catalog: ProductCatalog
    /// Decoders for mesh formats this package does not read itself, by lowercase extension (`3ds`).
    public var meshDecoders: [String: EmbeddedMeshDecoder]

    public init(catalog: ProductCatalog = .bundled, meshDecoders: [String: EmbeddedMeshDecoder] = [:]) {
        self.catalog = catalog; self.meshDecoders = meshDecoders
    }

    public func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                           progress: ProgressReporter) async throws -> ImportResult {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return try importData(data, fileName: url.lastPathComponent, options: options, progress: progress)
    }

    /// The same from bytes (tests, and MVR received over the network).
    public func importData(_ data: Data, fileName: String, options: ImportOptions = ImportOptions(),
                           progress: ProgressReporter = .none) throws -> ImportResult {
        let zip: ZipArchive
        do { zip = try ZipArchive(data: data) } catch let error as ZipArchive.ZipError {
            switch error {
            case .unsupported(let what): throw InterchangeError.unsupported("\(fileName): \(what)")
            default: throw InterchangeError.malformed(fileName: fileName, reason: error.description)
            }
        }
        guard let sceneEntry = zip.entryIgnoringCase("GeneralSceneDescription.xml") else {
            throw InterchangeError.malformed(fileName: fileName, reason: "the archive has no GeneralSceneDescription.xml")
        }
        let root: XNode
        do { root = try XMLTree.parse(try zip.read(sceneEntry)) } catch {
            throw InterchangeError.malformed(fileName: fileName, reason: "GeneralSceneDescription.xml: \(error)")
        }
        guard root.name == "GeneralSceneDescription" else {
            throw InterchangeError.malformed(fileName: fileName, reason: "the root element is <\(root.name)>, not <GeneralSceneDescription>")
        }
        try progress.report(0.05, phase: "Reading scene")
        var builder = MVRFragmentBuilder(zip: zip, fileName: fileName, options: options, importer: self, progress: progress)
        try builder.build(root)
        return ImportResult(fragment: builder.fragment, report: builder.report, gdtfFiles: builder.gdtfFiles)
    }
}

/// Builds the fragment from the parsed XML. One instance per import.
struct MVRFragmentBuilder {
    let zip: ZipArchive
    let fileName: String
    let options: ImportOptions
    let importer: MVRImporter
    let progress: ProgressReporter

    var fragment = StageDocument()
    var report: ImportReport
    var scene: ResolvedSourceSpace
    var conversion: CoordinateConversion
    var gltfConversion: CoordinateConversion
    var threeDSConversion: CoordinateConversion

    /// Meshes by archive entry name (nil = could not be read; already reported).
    var meshCache: [String: EmbeddedMeshBuilder.Built?] = [:]
    /// Fixture types by `GDTFSpec` text.
    var fixtureTypeCache: [String: FixtureTypeID] = [:]
    var catalogMatches: [FixtureTypeID: String] = [:]
    let matcher: FixtureCatalogMatcher?
    var usedIDs = Set<UUID>()
    /// References resolved after every node exists.
    var pendingFocus: [(node: NodeID, target: String)] = []
    var pendingMultipatch: [(node: NodeID, target: String)] = []
    var nodeCounter = 0
    var symdefXML: [SymbolID: XNode] = [:]
    /// The bytes of every GDTF read without error, by `GDTFSpec` (= ``GDTFFixtureType/fileName``).
    var gdtfFiles: [String: Data] = [:]
    /// True for the plain mm, Z-up scene: matrices are then read straight into metres with an
    /// exact decimal shift (``MVRNumber``) instead of being parsed in mm and scaled.
    let exactMillimetres: Bool
    /// VisionStage parametric parameters from the file's `UserData`, by object UUID (PERF-02).
    var parametricEntries: [NodeID: MVRUserData.Entry] = [:]
    /// The digest of each object's `Geometries` that has such an entry, as read.
    var geometryDigests: [NodeID: String] = [:]

    init(zip: ZipArchive, fileName: String, options: ImportOptions, importer: MVRImporter, progress: ProgressReporter) {
        self.zip = zip; self.fileName = fileName; self.options = options; self.importer = importer; self.progress = progress
        report = ImportReport(formatID: InterchangeFormat.mvr.id, sourceName: fileName)
        scene = options.resolveSourceSpace(fileUnit: .millimetre, fileUpAxis: .z, fallback: .mvrScene)
        conversion = scene.conversion
        exactMillimetres = scene.conversion == CoordinateConversion(from: .mvrScene)
        var gltfSpace = SourceSpace.gltf
        if let u = options.formatSettings["mvr.gltfUnit"].flatMap(Self.unit(named:)) { gltfSpace.unit = u }
        if let a = options.formatSettings["mvr.gltfUpAxis"].flatMap({ UpAxis(rawValue: $0.lowercased()) }) { gltfSpace.upAxis = a }
        gltfConversion = CoordinateConversion(from: gltfSpace, additionalScale: options.additionalScale)
        threeDSConversion = CoordinateConversion(from: .threeDSInMVR, additionalScale: options.additionalScale)
        matcher = options.boolSetting("mvr.matchCatalog") == false ? nil : FixtureCatalogMatcher(catalog: importer.catalog)
        fragment.info.title = (fileName as NSString).deletingPathExtension
        if gltfSpace != .gltf {
            report.note("glTF meshes read as \(gltfSpace.unit.name), \(gltfSpace.upAxis.rawValue.uppercased()) up (format settings).")
        }
    }

    /// A scene matrix (node, geometry or layer) in model space, or nil if unreadable or absurd
    /// (see ``isPlausible(_:)``).
    func sceneMatrix(_ text: String) -> StageTransform? {
        let m = exactMillimetres ? MVRMatrix.parse(text, millimetresToMetres: true) : MVRMatrix.parse(text).map(conversion.transform)
        guard let m, Self.isPlausible(m) else { return nil }
        return m
    }

    /// Finite, an origin within ``EmbeddedMeshBuilder/maximumExtent`` and basis entries within
    /// ±10⁶. Products of such matrices stay finite, so composing a file's nesting cannot overflow
    /// to infinity (which would reach the renderer and trap there).
    static func isPlausible(_ t: StageTransform) -> Bool {
        let c = t.matrix.columns
        for axis in [c.0, c.1, c.2] {
            for i in 0..<3 where !(axis[i].isFinite && abs(axis[i]) <= 1e6) { return false }
        }
        for i in 0..<3 where !(c.3[i].isFinite && abs(c.3[i]) <= EmbeddedMeshBuilder.maximumExtent) { return false }
        return true
    }

    /// A scene length (e.g. `ChainLength`) in metres.
    func sceneLength(_ text: String?) -> Double? {
        guard let text else { return nil }
        if exactMillimetres { return MVRNumber.metres(fromMillimetres: text) }
        return XMLNumber.double(text).map(conversion.length)
    }

    static func unit(named name: String) -> LinearUnit? {
        switch name.lowercased() {
        case "mm": .millimetre
        case "cm": .centimetre
        case "m": .metre
        case "in": .inch
        case "ft": .foot
        default: nil
        }
    }

    // MARK: Top level

    mutating func build(_ root: XNode) throws {
        report.sourceSpace = scene
        report.notes += scene.notes
        let major = XMLNumber.int(root["verMajor"]), minor = XMLNumber.int(root["verMinor"])
        let version = "\(major.map(String.init) ?? "?").\(minor.map(String.init) ?? "?")"
        if let major, major > 1 {
            report.note("MVR version \(version) is newer than this importer (1.x); unknown parts are kept or reported.", severity: .warning)
        }
        let provider = [XMLNumber.text(root["provider"]), XMLNumber.text(root["providerVersion"])].compactMap { $0 }.joined(separator: " ")
        report.note("MVR \(version)\(provider.isEmpty ? " (exporting application not named)" : " from \(provider)").")
        if let userData = root.child("UserData"), !userData.children.isEmpty {
            // VisionStage's own block (PERF-02) is read; other applications' blocks are kept for export.
            let read = MVRUserData.read(userData)
            parametricEntries = read.entries
            if let newer = read.newerVersion {
                report.note("The file's VisionStage data is version \(newer), newer than this version of VisionStage reads; parametric objects keep the file's geometry.", severity: .warning)
            }
            if !read.others.isEmpty {
                fragment.foreignData["mvr.UserData"] = "<UserData>" + read.others.joined() + "</UserData>"
                report.approximated("element.UserData", message: "Application-specific UserData is kept for export, not used.")
            }
        }
        guard let sceneXML = root.child("Scene") else {
            report.note("The file has no <Scene>; nothing to import.", severity: .warning)
            return
        }
        if let aux = sceneXML.child("AUXData") { try readAUXData(aux) }
        let layers = sceneXML.child("Layers")?.children("Layer") ?? []
        for (i, layer) in layers.enumerated() {
            try readLayer(layer, index: i)
            try progress.report(0.1 + 0.8 * Double(i + 1) / Double(max(layers.count, 1)), phase: "Reading layers")
        }
        for unknown in sceneXML.children where !["AUXData", "Layers"].contains(unknown.name) {
            report.lost("element.\(unknown.name)", message: "<\(unknown.name)> in <Scene> is not part of MVR 1.6 and was skipped.")
        }
        resolveReferences()
        try restoreParametricObjects()
        summarizeUnusedFiles()
    }

    // MARK: AUXData

    mutating func readAUXData(_ aux: XNode) throws {
        var symdefs: [(SymbolID, XNode)] = []
        var mappings: [String] = []
        for (i, e) in aux.children.enumerated() {
            switch e.name {
            case "Class":
                let id = ClassID(uniqueUUID(e["uuid"], fallback: ["class", e["name"] ?? "", String(i)], what: "Class \(e["name"] ?? "")"))
                fragment.classes.upsert(StageClass(id: id, name: e["name"] ?? "Class"))
                report.converted("class")
            case "Position":
                let id = HangingPositionID(uniqueUUID(e["uuid"], fallback: ["position", e["name"] ?? "", String(i)], what: "Position \(e["name"] ?? "")"))
                fragment.hangingPositions.upsert(HangingPosition(id: id, name: e["name"] ?? "Position"))
                report.converted("position")
            case "Symdef":
                let id = SymbolID(uniqueUUID(e["uuid"], fallback: ["symdef", e["name"] ?? "", String(i)], what: "Symdef \(e["name"] ?? "")"))
                symdefs.append((id, e))
            case "MappingDefinition":
                mappings.append(e.xmlString)
                report.approximated("element.MappingDefinition", message: "MappingDefinition “\(e["name"] ?? "")” is kept for export; pixel mapping is not modelled yet.")
            default:
                report.lost("element.AUXData.\(e.name)", message: "<\(e.name)> in AUXData is not known and was skipped.")
            }
        }
        if !mappings.isEmpty { fragment.foreignData["mvr.MappingDefinitions"] = mappings.joined() }

        // Symbols: definitions first (so nesting can refer to any), then content, cycles removed.
        for (id, e) in symdefs {
            try fragment.addSymbol(SymbolDefinition(id: id, name: e["name"] ?? "Symbol"))
            symdefXML[id] = e
        }
        let known = Set(symdefs.map(\.0))
        var edges: [SymbolID: [SymbolID]] = [:]
        for (id, e) in symdefs {
            edges[id] = (e.child("ChildList")?.children("Symbol") ?? []).compactMap { $0["symdef"].flatMap(SymbolID.init(uuidString:)) }
                .filter(known.contains)
        }
        let cyclic = Self.edgesClosingCycles(edges)
        let tooDeep = Self.edgesNestingTooDeep(edges, excluding: cyclic, maxDepth: Self.maxNestingDepth)
        for (id, e) in symdefs {
            var items: [GeometryItem] = []
            var symbolIndex = 0
            for g in e.child("ChildList")?.children ?? [] {
                if g.name == "Symbol", let target = g["symdef"].flatMap(SymbolID.init(uuidString:)), cyclic.contains(Edge(from: id, to: target)) {
                    report.lost("symbol", message: "Symdef “\(e["name"] ?? "")” contains itself through nested symbols; that reference was dropped.", source: id.uuidString)
                    continue
                }
                if g.name == "Symbol", let target = g["symdef"].flatMap(SymbolID.init(uuidString:)), tooDeep.contains(Edge(from: id, to: target)) {
                    report.lost("symbol.nesting", message: "Symdef “\(e["name"] ?? "")” nests symbols more than \(Self.maxNestingDepth) levels deep; the reference that went deeper was dropped.", source: id.uuidString)
                    continue
                }
                if let item = try geometryItem(g, owner: "Symdef “\(e["name"] ?? "")”", ownerID: id.rawValue, symbolIndex: &symbolIndex) {
                    items.append(item)
                }
            }
            report.converted("symbol")
            guard !items.isEmpty else { continue }
            let content = StageNode(id: DeterministicID.make(NodeID.self, "mvr", "symdef", id.uuidString, "content"),
                                    name: e["name"] ?? "Symbol", kind: .geometry(FreeGeometry(items: items)))
            try fragment.insert(content, into: .symbol(id))
        }
    }

    struct Edge: Hashable { var from: SymbolID; var to: SymbolID }

    /// Edges that close a cycle in the symbol graph (found by depth-first search in a stable order).
    /// Iterative, with an explicit stack: a file can chain thousands of symdefs (FIX-B).
    static func edgesClosingCycles(_ edges: [SymbolID: [SymbolID]]) -> Set<Edge> {
        var state: [SymbolID: Int] = [:]   // 1 = on stack, 2 = done
        var closing = Set<Edge>()
        for root in edges.keys.sorted() where state[root] == nil {
            state[root] = 1
            var stack: [(symbol: SymbolID, next: Int)] = [(root, 0)]
            while let top = stack.last {
                let targets = edges[top.symbol] ?? []
                guard top.next < targets.count else {
                    state[top.symbol] = 2
                    stack.removeLast()
                    continue
                }
                stack[stack.count - 1].next += 1
                let t = targets[top.next]
                switch state[t] {
                case 1?: closing.insert(Edge(from: top.symbol, to: t))
                case nil:
                    state[t] = 1
                    stack.append((t, 0))
                default: break
                }
            }
        }
        return closing
    }

    /// Edges (not in `excluding`, which must break every cycle) to drop so that no chain of
    /// nested symbols is longer than `maxDepth`. Children are measured first (iterative
    /// post-order); a reference to a symbol whose own chain is already `maxDepth` long is dropped.
    /// Thousands of nested symdefs are legal XML but made the document's validation and bounds
    /// quadratic (minutes for 20,000), so their nesting is capped like objects' (FIX-B).
    static func edgesNestingTooDeep(_ edges: [SymbolID: [SymbolID]], excluding: Set<Edge>, maxDepth: Int) -> Set<Edge> {
        var height: [SymbolID: Int] = [:]   // chain length below and including the symbol, once known
        var dropped = Set<Edge>()
        func targets(_ s: SymbolID) -> [SymbolID] { (edges[s] ?? []).filter { !excluding.contains(Edge(from: s, to: $0)) } }
        for root in edges.keys.sorted() where height[root] == nil {
            var stack: [(symbol: SymbolID, next: Int)] = [(root, 0)]
            var visiting: Set<SymbolID> = [root]
            while let top = stack.last {
                let ts = targets(top.symbol)
                if top.next < ts.count {
                    stack[stack.count - 1].next += 1
                    let t = ts[top.next]
                    // `visiting` only guards against a cycle `excluding` failed to break.
                    if height[t] == nil, visiting.insert(t).inserted { stack.append((t, 0)) }
                    continue
                }
                stack.removeLast()
                var h = 1
                for t in ts {
                    let th = height[t] ?? 0
                    if th >= maxDepth { dropped.insert(Edge(from: top.symbol, to: t)) } else { h = max(h, th + 1) }
                }
                height[top.symbol] = h
            }
        }
        return dropped
    }

    // MARK: Layers

    mutating func readLayer(_ e: XNode, index: Int) throws {
        let name = e["name"] ?? "Layer \(index + 1)"
        let id = LayerID(uniqueUUID(e["uuid"], fallback: ["layer", name, String(index)], what: "Layer “\(name)”"))
        var elevation = 0.0
        var fold = StageTransform.identity
        if let text = e.childText("Matrix") {
            if let m = sceneMatrix(text) {
                if scene.space.upAxis == .z {
                    elevation = m.translation.z
                    var rest = m
                    rest.translation.z = 0
                    if !rest.isApproximatelyEqual(to: .identity, tolerance: 1e-9) {
                        fold = rest
                        report.approximated("layer", message: "Layer “\(name)” has a matrix with more than an elevation; the rest was moved onto its objects.", source: id.uuidString)
                    }
                } else {
                    fold = m
                }
            } else {
                report.approximated("layer", message: "Layer “\(name)” has an unreadable matrix; it was ignored.", source: id.uuidString)
            }
        }
        fragment.layers.append(DesignLayer(id: id, name: name, elevation: elevation))
        report.converted("layer")
        try readChildList(e.child("ChildList"), parent: .scene, layer: id, rootTransform: fold, path: "layer:\(id.uuidString)")
    }

    // MARK: Nodes

    static let nodeElements: Set<String> = ["SceneObject", "GroupObject", "FocusPoint", "Fixture", "Truss", "Support", "VideoScreen", "Projector"]

    /// Elements read into the model; anything else on a node is kept as opaque XML.
    static let interpreted: Set<String> = [
        "Matrix", "Classing", "Geometries", "ChildList", "GDTFSpec", "GDTFMode", "Focus", "Position", "Function", "FixtureID",
        "FixtureIDNumeric", "UnitNumber", "CustomId", "CustomIdType", "Addresses", "Color", "Gobo", "DMXInvertPan", "DMXInvertTilt",
        "CastShadow", "ChildPosition", "ChainLength",
    ]

    /// Elements of MVR 1.4–1.6 kept for export but not interpreted.
    static let specKept: Set<String> = [
        "Protocols", "Alignments", "CustomCommands", "Overwrites", "Connections", "Mappings", "Sources", "Projections",
        "FixtureTypeId", "UserData",
    ]

    /// Deepest object nesting kept (a layer's own objects are depth 1). Deeper objects are moved
    /// up to the last kept level with their world placement, and reported. Real rigs nest a few
    /// levels; a hostile file can nest thousands, which overflowed the stack here and would in
    /// every recursive walk after it (export, rendering).
    static let maxNestingDepth = 32

    /// Reads a child list and everything under it, depth first in file order. Iterative (an
    /// explicit stack of open lists), so nesting depth costs heap, not stack.
    mutating func readChildList(_ list: XNode?, parent: NodeParent, layer: LayerID, rootTransform: StageTransform, path: String) throws {
        guard let list else { return }
        struct OpenList {
            var children: [XNode]
            var next = 0
            var siblingIndex: [String: Int] = [:]
            var parent: NodeParent
            var rootTransform: StageTransform
            var path: String
            var depth: Int
        }
        var stack = [OpenList(children: list.children, parent: parent, rootTransform: rootTransform, path: path, depth: 1)]
        var flattened = 0
        while let top = stack.last {
            guard top.next < top.children.count else { stack.removeLast(); continue }
            let e = top.children[top.next]
            stack[stack.count - 1].next += 1
            guard Self.nodeElements.contains(e.name) else {
                report.lost("element.\(e.name)", message: "<\(e.name)> “\(e["name"] ?? "")” is not an MVR object type and was skipped.", source: e["uuid"])
                continue
            }
            let n = top.siblingIndex[e.name, default: 0]
            stack[stack.count - 1].siblingIndex[e.name] = n + 1
            let nodePath = "\(top.path)/\(e.name)#\(n)"
            let (id, transform) = try readNode(e, parent: top.parent, layer: layer, rootTransform: top.rootTransform, path: nodePath)
            guard let childList = e.child("ChildList") else { continue }
            if top.depth < Self.maxNestingDepth {
                stack.append(OpenList(children: childList.children, parent: .node(id), rootTransform: .identity, path: nodePath, depth: top.depth + 1))
            } else {
                // Too deep: the children become siblings of this object, placed where they were.
                if !childList.children.isEmpty { flattened += 1 }
                stack.append(OpenList(children: childList.children, parent: top.parent, rootTransform: transform, path: nodePath, depth: top.depth))
            }
        }
        if flattened > 0 {
            report.approximated("nesting", count: flattened,
                                message: "Objects nested more than \(Self.maxNestingDepth) levels deep were moved up to level \(Self.maxNestingDepth), keeping their positions.")
        }
    }

    /// Reads one object (not its children: ``readChildList`` walks those) and returns its ID and
    /// its transform relative to `parent`.
    @discardableResult
    mutating func readNode(_ e: XNode, parent: NodeParent, layer: LayerID, rootTransform: StageTransform, path: String) throws -> (NodeID, StageTransform) {
        nodeCounter += 1
        if nodeCounter % 500 == 0 { try progress.checkCancellation() }
        let name = e["name"] ?? e.name
        let id = NodeID(uniqueUUID(e["uuid"], fallback: ["node", path], what: "\(e.name) “\(name)”"))
        let label = "\(e.name) “\(name)”"

        var transform = StageTransform.identity
        if let text = e.childText("Matrix") {
            if let m = sceneMatrix(text) { transform = m } else {
                report.approximated("matrix", message: "\(label) has an unreadable matrix; placed at its parent's origin.", source: id.uuidString)
            }
        }
        transform = rootTransform * transform

        var items: [GeometryItem] = []
        var symbolIndex = 0
        for g in e.child("Geometries")?.children ?? [] {
            if let item = try geometryItem(g, owner: label, ownerID: id.rawValue, symbolIndex: &symbolIndex) { items.append(item) }
        }
        if parametricEntries[id] != nil { geometryDigests[id] = MVRUserData.digest(e.child("Geometries")) }

        let spec = e.childText("GDTFSpec")
        let mode = e.childText("GDTFMode")
        let position = e.childText("Position").flatMap { resolvePosition($0, label: label) }
        let function = e.childText("Function")
        let kind: NodeKind
        switch e.name {
        case "GroupObject":
            kind = .group
            if !items.isEmpty { report.lost("geometryItem", count: items.count, message: "\(label): a group cannot carry geometry; it was dropped.", source: id.uuidString) }
        case "FocusPoint":
            kind = .focusPoint(FocusPoint(geometry: items))
        case "Fixture":
            kind = .fixture(try fixtureData(e, id: id, label: label, spec: spec, mode: mode, position: position, function: function, items: items))
        case "SceneObject" where spec != nil:
            kind = .fixture(try fixtureData(e, id: id, label: label, spec: spec, mode: mode, position: position, function: function, items: items))
        case "SceneObject" where items.count == 1 && items[0].sourceID == nil && items[0].transform == .identity:
            // VisionStage's own symbol instance: one Symbol at the origin whose uuid the exporter
            // derived from the node (``MVRIDs/generatedSymbolUUID(owner:index:)``).
            if case .symbol(let symbolID) = items[0].source { kind = .symbolInstance(SymbolInstance(symbolID: symbolID)) } else {
                kind = .geometry(FreeGeometry(items: items))
            }
        case "SceneObject":
            kind = .geometry(FreeGeometry(items: items))
        default:
            let typeID: ParametricTypeID = switch e.name {
            case "Truss": .truss
            case "Support": .support
            case "VideoScreen": .videoScreen
            default: .projector
            }
            var p = ParametricObject(typeID: typeID, hangingPositionID: position, function: function, modeName: mode, importedGeometry: items)
            if let spec { p.gdtf = GDTFReference(fixtureTypeID: try fixtureType(for: spec, label: label)) }
            if e.name == "Support", let chain = sceneLength(e.childText("ChainLength")) {
                p[parameter: "chainLength"] = .length(chain)
            }
            kind = .parametric(p)
        }

        var node = StageNode(id: id, name: name, kind: kind, transform: transform, layerID: layer)
        if let c = e.childText("Classing") {
            if let cid = ClassID(uuidString: c), fragment.classes[cid] != nil { node.classID = cid } else {
                report.lost("classing", message: "\(label) refers to an unknown class \(c); it uses None.", source: id.uuidString)
            }
        }
        node.attachmentPoint = e.childText("ChildPosition")
        if let target = XMLNumber.text(e["multipatch"]) {
            if case .fixture = kind { pendingMultipatch.append((id, target)) } else {
                node.foreignData["mvr.multipatch"] = target
            }
        }
        keepUninterpreted(e, into: &node, label: label)
        try fragment.insert(node, into: parent)
        report.converted("object.\(e.name)")
        return (id, transform)
    }

    mutating func keepUninterpreted(_ e: XNode, into node: inout StageNode, label: String) {
        var kept: [String: String] = [:]
        for c in e.children where !Self.interpreted.contains(c.name) {
            kept["mvr.\(c.name)", default: ""] += c.xmlString
            if Self.specKept.contains(c.name) {
                report.approximated("element.\(c.name)", message: "\(label): <\(c.name)> is kept for export, not used.", source: node.id.uuidString)
            } else {
                report.approximated("element.\(c.name)", message: "\(label): unknown element <\(c.name)> is kept for export.", source: node.id.uuidString)
            }
        }
        node.foreignData.merge(kept) { _, new in new }
        if let addresses = e.child("Addresses") {
            let extra = addresses.children.filter { $0.name != "Address" }
            if !extra.isEmpty {
                node.foreignData["mvr.Addresses.Network"] = extra.map(\.xmlString).joined()
                report.approximated("element.Network", message: "\(label): network settings are kept for export, not used.", source: node.id.uuidString)
            }
        }
    }

    func resolvePosition(_ text: String, label: String) -> HangingPositionID? {
        guard let id = HangingPositionID(uuidString: text), fragment.hangingPositions[id] != nil else { return nil }
        return id
    }

    // MARK: Fixtures

    mutating func fixtureData(_ e: XNode, id: NodeID, label: String, spec: String?, mode: String?, position: HangingPositionID?,
                              function: String?, items: [GeometryItem]) throws -> FixtureData {
        var f = FixtureData(modeName: mode, function: function, hangingPositionID: position, geometry: items)
        if let spec {
            let typeID = try fixtureType(for: spec, label: label)
            f.gdtf = GDTFReference(fixtureTypeID: typeID)
            f.catalogProductID = catalogMatches[typeID]
            if let mode, let type = fragment.fixtureTypes[typeID], type.details != nil, !type.modes.contains(where: { $0.name == mode }) {
                report.approximated("fixture.mode", message: "\(label): mode “\(mode)” is not in \(type.fileName).", source: id.uuidString)
            }
        } else {
            report.approximated("fixture", message: "\(label) has no GDTFSpec; it has no fixture type.", source: id.uuidString)
        }
        if e.childText("Position") != nil, position == nil {
            report.lost("position", message: "\(label) refers to an unknown position \(e.childText("Position")!).", source: id.uuidString)
        }
        f.fixtureID = e.childText("FixtureID")
        f.fixtureIDNumeric = XMLNumber.int(e.childText("FixtureIDNumeric"))
        // 0 is the XSD's required placeholder (real files write it for "no unit number").
        f.unitNumber = XMLNumber.int(e.childText("UnitNumber")).flatMap { $0 == 0 ? nil : $0 }
        f.customID = XMLNumber.int(e.childText("CustomId"))
        f.customIDType = XMLNumber.int(e.childText("CustomIdType"))
        if let c = e.childText("Color") {
            let v = c.split(separator: ",").compactMap { XMLNumber.double(String($0)) }
            if v.count == 3 { f.color = CIEColor(x: v[0], y: v[1], luminance: v[2]) } else {
                report.lost("fixture.color", message: "\(label): colour “\(c)” is not CIE x,y,Y.", source: id.uuidString)
            }
        }
        f.gobo = e.childText("Gobo")
        f.invertPan = XMLNumber.bool(e.childText("DMXInvertPan")) ?? false
        f.invertTilt = XMLNumber.bool(e.childText("DMXInvertTilt")) ?? false
        f.castsShadows = XMLNumber.bool(e.childText("CastShadow")) ?? false
        if let focus = e.childText("Focus") { pendingFocus.append((id, focus)) }
        f.patch = patch(e.child("Addresses"), id: id, label: label)
        report.converted("fixture")
        return f
    }

    /// DMX addresses per break. Address 0 means unpatched and is skipped (R-01 §5); a fixture whose
    /// addresses are all 0 has no patch.
    mutating func patch(_ addresses: XNode?, id: NodeID, label: String) -> DMXPatch? {
        guard let addresses else { return nil }
        var result: [DMXAddress] = []
        for a in addresses.children("Address") {
            let brk = XMLNumber.int(a["break"]) ?? 0
            let text = a.trimmedText
            switch MVRMatrix.dmxAddress(text, dmxBreak: brk) {
            case .unpatched:
                continue
            case .address(let address):
                if result.contains(where: { $0.dmxBreak == brk }) {
                    report.lost("patch", message: "\(label): break \(brk) is patched twice; the first address is kept.", source: id.uuidString)
                    continue
                }
                result.append(address)
            case .invalid:
                report.lost("patch", message: "\(label): DMX address “\(text)” (break \(brk)) cannot be read.", source: id.uuidString)
            }
        }
        guard !result.isEmpty else { return nil }
        report.converted("patch", count: result.count)
        return DMXPatch(addresses: result.sorted { $0.dmxBreak < $1.dmxBreak })
    }

    /// The fixture type for a `GDTFSpec`, read from the archive once. A missing or unreadable GDTF
    /// gives a stub type (name from the file name) so the fixture keeps its reference.
    mutating func fixtureType(for spec: String, label: String) throws -> FixtureTypeID {
        if let id = fixtureTypeCache[spec] { return id }
        try progress.checkCancellation()
        let entry = gdtfEntry(spec)
        var type: GDTFFixtureType?
        if let entry {
            do {
                let data = try zip.read(entry)
                let reader = GDTFReader(loadGeometry: options.boolSetting("mvr.loadGDTFGeometry") ?? true,
                                        meshDecoders: importer.meshDecoders)
                let result = try reader.read(data, fileName: spec)
                report.merge(result.report, categoryPrefix: "gdtf.")
                for m in result.meshes { fragment.meshes.upsert(m) }
                for m in result.materials { fragment.materials.upsert(m) }
                type = result.fixtureType
                gdtfFiles[spec] = data
            } catch {
                report.lost("gdtf", message: "\(spec) could not be read (\(error)); its fixtures keep a placeholder type.", source: spec)
            }
        } else {
            report.lost("gdtf", message: "\(spec) is not in the archive; its fixtures keep a placeholder type.", source: spec)
        }
        let resolved = type ?? Self.placeholderType(spec: spec)
        fragment.fixtureTypes.upsert(resolved)
        fixtureTypeCache[spec] = resolved.id
        if let matcher {
            if let match = matcher.match(resolved) {
                catalogMatches[resolved.id] = match.productID
                report.converted("catalog.matched", message: "\(resolved.manufacturer) \(resolved.name) → \(match.productID)\(match.isExact ? "" : " (partial name)").", source: spec)
            } else {
                report.approximated("catalog.unmatched", message: "\(resolved.manufacturer) \(resolved.name) has no catalog product; it is drawn from its GDTF.", source: spec)
            }
        }
        return resolved.id
    }

    func gdtfEntry(_ spec: String) -> ZipArchive.Entry? {
        if let e = zip.entryIgnoringCase(spec) { return e }
        return spec.lowercased().hasSuffix(".gdtf") ? nil : zip.entryIgnoringCase(spec + ".gdtf")
    }

    /// A type named from a `Manufacturer@Name@Revision.gdtf` file name.
    static func placeholderType(spec: String) -> GDTFFixtureType {
        let base = spec.lowercased().hasSuffix(".gdtf") ? String(spec.dropLast(5)) : spec
        let parts = base.split(separator: "@", omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "_", with: " ") }
        let manufacturer = parts.count >= 2 ? parts[0] : ""
        let name = parts.count >= 2 ? parts[1] : base
        let revision = parts.count >= 3 ? parts[2] : nil
        return GDTFFixtureType(id: GDTFReader.fixtureTypeID(gdtfFixtureTypeID: nil, fileName: spec), revision: revision, name: name,
                               manufacturer: manufacturer, fileName: spec)
    }

    // MARK: Geometry

    /// A `Geometry3D` or `Symbol` element as a geometry item, or nil (reported) if it cannot be used.
    /// `ownerID` and `symbolIndex` (counted across the owner's `Symbol` elements) recognise the
    /// `uuid` a VisionStage export made up for an item without one (``MVRIDs``).
    mutating func geometryItem(_ g: XNode, owner: String, ownerID: UUID, symbolIndex: inout Int) throws -> GeometryItem? {
        var transform = StageTransform.identity
        if let text = g.childText("Matrix") {
            if let m = sceneMatrix(text) { transform = m } else {
                report.approximated("matrix", message: "\(owner): a geometry has an unreadable matrix; identity used.")
            }
        }
        switch g.name {
        case "Geometry3D":
            guard let file = g["fileName"] else {
                report.lost("geometryItem", message: "\(owner): Geometry3D without fileName.")
                return nil
            }
            guard let built = try mesh(file, owner: owner) else {
                report.lost("geometryItem")
                return nil
            }
            report.converted("geometryItem")
            return .mesh(built.reference, transform: transform * StageTransform(translation: built.offset))
        case "Symbol":
            let index = symbolIndex
            symbolIndex += 1
            guard let target = g["symdef"].flatMap(SymbolID.init(uuidString:)), fragment.symbol(target) != nil else {
                report.lost("geometryItem", message: "\(owner): Symbol refers to an unknown symdef \(g["symdef"] ?? "(none)").")
                return nil
            }
            report.converted("geometryItem")
            var sourceID = g["uuid"].flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
            if sourceID == MVRIDs.generatedSymbolUUID(owner: ownerID, index: index) { sourceID = nil }
            return .symbol(target, transform: transform, sourceID: sourceID)
        default:
            report.lost("element.\(g.name)", message: "\(owner): <\(g.name)> is not a geometry type and was skipped.")
            return nil
        }
    }

    /// Finds a referenced file: exact name, then the MVR rule "no extension means .3ds", then any case.
    func entry(for file: String) -> (ZipArchive.Entry, ext: String)? {
        if let e = zip.entry(named: file) { return (e, Self.fileExtension(file) ?? "3ds") }
        if Self.fileExtension(file) == nil, let e = zip.entryIgnoringCase(file + ".3ds") { return (e, "3ds") }
        if let e = zip.entryIgnoringCase(file) { return (e, Self.fileExtension(file) ?? "3ds") }
        return nil
    }

    /// The extension after the last dot, lowercased; `.3ds` (a file literally named so) gives `3ds`.
    static func fileExtension(_ name: String) -> String? {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        guard let dot = last.lastIndex(of: ".") else { return nil }
        let ext = last[last.index(after: dot)...].lowercased()
        return ext.isEmpty ? nil : ext
    }

    mutating func mesh(_ file: String, owner: String) throws -> EmbeddedMeshBuilder.Built? {
        if let cached = meshCache[file] { return cached }
        try progress.checkCancellation()
        var built: EmbeddedMeshBuilder.Built?
        defer { meshCache[file] = built }
        guard let (entry, ext) = entry(for: file) else {
            report.lost("mesh", message: "\(owner): geometry file “\(file)” is not in the archive.", source: file)
            return nil
        }
        do {
            let data = try zip.read(entry)
            let asset: MeshAsset
            let meshConversion: CoordinateConversion
            switch ext {
            case "glb", "gltf":
                let archive = zip
                asset = try MeshAsset(gltf: data) { uri in try archive.read(named: uri) }
                meshConversion = gltfConversion
            default:
                guard let decoder = importer.meshDecoders[ext] else {
                    report.lost("mesh", message: "“\(entry.name)” is a \(ext.uppercased()) mesh; \(ext.uppercased()) is not read yet (needs the I-06 decoder).", source: entry.name)
                    return nil
                }
                asset = try decoder(data, entry.name)
                meshConversion = ext == "3ds" ? threeDSConversion : gltfConversion
            }
            for w in asset.warnings { report.approximated("mesh", message: "“\(entry.name)”: \(w).", source: entry.name) }
            let b = EmbeddedMeshBuilder.build(asset, key: ["mvr", "file", entry.name, EmbeddedMeshBuilder.contentHash(entry)], name: entry.name,
                                              fileName: entry.name, contentHash: EmbeddedMeshBuilder.contentHash(entry), conversion: meshConversion,
                                              recentreThreshold: options.meshRecentringThreshold, identity: asset.visionStage)
            if let why = EmbeddedMeshBuilder.implausibility(b) {
                report.lost("mesh", message: "“\(entry.name)” was not imported: \(why).", source: entry.name)
                return nil
            }
            fragment.meshes.upsert(b.mesh)
            for m in b.materials { fragment.materials.upsert(m) }
            report.converted("mesh", message: "“\(entry.name)”: \(asset.triangleCount) triangles.", source: entry.name)
            if let bounds = b.mesh.bounds {
                // In Double: a Float difference can overflow to infinity (FIX-B).
                let size = simd_reduce_max(SIMD3<Double>(bounds.max) - SIMD3<Double>(bounds.min))
                if size > 200 && (ext == "glb" || ext == "gltf") {
                    report.note("Mesh “\(entry.name)” is \(Int(size.rounded())) m across. If the exporter wrote glTF in millimetres, set the format setting mvr.gltfUnit to mm.", severity: .warning)
                }
            }
            built = b
            return b
        } catch let error as CancellationError {
            throw error
        } catch {
            report.lost("mesh", message: "“\(entry.name)” could not be read (\(error)).", source: entry.name)
            return nil
        }
    }

    // MARK: References

    mutating func resolveReferences() {
        for (node, target) in pendingFocus {
            if let t = NodeID(uuidString: target), case .focusPoint? = fragment.node(t)?.kind {
                try? fragment.updateNode(node) { n in
                    if case .fixture(var f) = n.kind { f.focusPointID = t; n.kind = .fixture(f) }
                }
                report.converted("focus")
            } else {
                report.lost("focus", message: "A fixture aims at \(target), which is not a FocusPoint in this file.", source: node.uuidString)
            }
        }
        for (node, target) in pendingMultipatch {
            if let t = NodeID(uuidString: target), t != node, case .fixture? = fragment.node(t)?.kind {
                try? fragment.updateNode(node) { n in
                    if case .fixture(var f) = n.kind { f.multipatchParentID = t; n.kind = .fixture(f) }
                }
                report.converted("multipatch")
            } else {
                report.lost("multipatch", message: "A fixture repeats \(target), which is not a fixture in this file.", source: node.uuidString)
            }
        }
    }

    /// Lists archive files nothing referenced (R-01: real files carry stray copies of fixture meshes).
    // MARK: VisionStage parametric objects (PERF-02)

    /// Gives objects VisionStage exported their parametric parameters back from the file's
    /// `UserData` (``MVRUserData``): name, matrix, layer, class, GDTF, position and function stay
    /// what the file says; type, parameters and catalog product come from the block. Geometry the
    /// exporter generated from the parameters (deck layout, box) is dropped with its meshes, so the
    /// object is drawn from its parameters again. An object whose geometry another application
    /// changed keeps the file's geometry.
    mutating func restoreParametricObjects() throws {
        guard !parametricEntries.isEmpty else { return }
        var restored = 0
        var droppedMeshes = Set<MeshID>()
        for entry in parametricEntries.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            guard let node = fragment.node(entry.id), fragment.isInScene(entry.id) else { continue }
            let label = "“\(node.name)”"
            let imported: [GeometryItem]
            var base = ParametricObject(typeID: entry.payload.typeID)
            switch node.kind {
            case .geometry(let g) where g.curves == nil: imported = g.items
            case .symbolInstance(let s): imported = [.symbol(s.symbolID)]
            case .parametric(let p):
                imported = p.importedGeometry
                base = p
            default:
                continue   // a fixture, focus point or group now: not the object VisionStage wrote
            }
            guard geometryDigests[entry.id] == entry.geometryDigest else {
                report.approximated("parametric.userData", message: "\(label) was changed in another application; it keeps the file's geometry, without its VisionStage parameters.",
                                    source: entry.id.uuidString)
                continue
            }
            let payload = entry.payload
            var p = base
            p.typeID = payload.typeID
            p.parameters = payload.parameters
            p.catalogProductID = payload.catalogProductID
            p.function = p.function ?? payload.function
            p.modeName = p.modeName ?? payload.modeName
            if p.hangingPositionID == nil, let position = payload.hangingPositionID, fragment.hangingPositions[position] != nil {
                p.hangingPositionID = position
            }
            if payload.generatedGeometry {
                for item in imported { if case .mesh(let ref) = item.source { droppedMeshes.insert(ref.meshID) } }
                p.importedGeometry = []
            } else {
                p.importedGeometry = imported
            }
            try fragment.updateNode(entry.id) { $0.kind = .parametric(p) }
            report.converted("parametric.userData")
            restored += 1
        }
        if restored > 0 {
            report.note("\(restored) parametric object(s) got their VisionStage parameters back from the file.")
        }
        // Meshes only the dropped geometry used (the box or deck mesh the export generated).
        guard !droppedMeshes.isEmpty else { return }
        var used = Set<MeshID>()
        for node in fragment.nodes.values {
            let items: [GeometryItem]
            switch node.kind {
            case .geometry(let g): items = g.items
            case .parametric(let p): items = p.importedGeometry
            case .fixture(let f): items = f.geometry
            case .focusPoint(let f): items = f.geometry
            default: items = []
            }
            for item in items { if case .mesh(let ref) = item.source { used.insert(ref.meshID) } }
        }
        for type in fragment.fixtureTypes.values {
            for model in type.details?.models ?? [] { if let id = model.meshID { used.insert(id) } }
        }
        for id in droppedMeshes.sorted() where !used.contains(id) { fragment.meshes.remove(id) }
    }

    mutating func summarizeUnusedFiles() {
        let used = Set(meshCache.keys.compactMap { entry(for: $0)?.0.name })
            .union(fixtureTypeCache.keys.compactMap { gdtfEntry($0)?.name })
        let unused = zip.entries.filter { !$0.isDirectory && $0.name.caseInsensitiveCompare("GeneralSceneDescription.xml") != .orderedSame && !used.contains($0.name) }
        if !unused.isEmpty {
            let names = unused.prefix(10).map(\.name).joined(separator: ", ")
            report.note("\(unused.count) file(s) in the archive are not used by the scene: \(names)\(unused.count > 10 ? " …" : "").")
        }
    }

    // MARK: IDs

    /// The file's UUID if it is valid and not yet used, else a deterministic one from `fallback`.
    mutating func uniqueUUID(_ text: String?, fallback: [String], what: String) -> UUID {
        if let text, let uuid = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)), usedIDs.insert(uuid).inserted {
            return uuid
        }
        var key = ["mvr", fileName] + fallback
        if let text { key.append(text) }
        var uuid = DeterministicID.uuid(name: key.joined(separator: "\u{1F}"))
        while !usedIDs.insert(uuid).inserted { key.append("+"); uuid = DeterministicID.uuid(name: key.joined(separator: "\u{1F}")) }
        let reason = text == nil ? "has no UUID" : (UUID(uuidString: text!) == nil ? "has an invalid UUID “\(text!)”" : "repeats UUID \(text!)")
        report.approximated("uuid", message: "\(what) \(reason); a stable ID was derived from its place in the file.")
        return uuid
    }
}
