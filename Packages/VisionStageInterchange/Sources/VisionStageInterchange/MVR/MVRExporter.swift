import Foundation
import simd
import VisionStageCore

/// Exports a document as MVR 1.6 (DIN SPEC 15801): `GeneralSceneDescription.xml`, one GLB per
/// mesh (and material set) and the GDTF file of every fixture type used.
///
/// Mapping (the inverse of ``MVRImporter``):
/// - Design layer → `Layer` (elevation as its matrix); class → `Class`; hanging position →
///   `Position`; symbol → `Symdef` (its content flattened into `Geometry3D` and `Symbol` items).
/// - Group → `GroupObject`; free geometry and symbol instance → `SceneObject`; focus point →
///   `FocusPoint`; fixture → `Fixture` (a fixture with inline geometry → `SceneObject` with its
///   `GDTFSpec`); parametric truss, support, video screen and projector → `Truss`, `Support`,
///   `VideoScreen`, `Projector`; other parametric objects → `SceneObject`.
/// - Node, layer, class, symbol and position IDs are written as the MVR UUIDs, so a receiving
///   application (and VisionStage on re-import) updates instead of duplicating.
/// - Parametric parameters MVR has no element for go into VisionStage's own `UserData` block
///   (``MVRUserData``), keyed by object UUID, so a re-import restores them; other applications see
///   the plain geometry.
/// - XML the importer kept as opaque data (`foreignData["mvr.<Element>"]`: `Connections`,
///   `Protocols`, `Sources`, `UserData`, unknown elements …) is written back unchanged, in its XSD
///   position where it has one.
/// - Fixtures: GDTF reference and mode, patch (absolute address per DMX break), fixture/custom
///   IDs, unit number, focus, position, colour, gobo, pan/tilt inversion and multipatch.
///
/// Spaces: the scene is millimetres, Z up; numbers are written exactly (``MVRNumber``), so an
/// export re-imports bit for bit. GLB meshes are glTF space (metres, Y up) and carry their
/// document IDs (``GLBVisionStageInfo``). Each GDTF is copied byte for byte from
/// ``ExportOptions/gdtfFiles``; a catalog fixture without GDTF gets a generated placeholder
/// (``GDTFPlaceholder``). Everything MVR cannot hold is listed in the export report.
///
/// Format settings: none yet. `ExportOptions.targetSpace` is ignored (MVR fixes mm, Z up).
public struct MVRExporter: Exporter {
    public var formats: [InterchangeFormat] { [.mvr] }
    public var catalog: ProductCatalog
    /// Written as `providerVersion` (with `provider="VisionStage"`).
    public var providerVersion: String

    public init(catalog: ProductCatalog = .bundled, providerVersion: String = "1.0") {
        self.catalog = catalog; self.providerVersion = providerVersion
    }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        let result = try exportData(document, scope: scope, fileName: url.lastPathComponent, options: options, progress: progress)
        do { try result.data.write(to: url, options: .atomic) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: "could not be written: \(error.localizedDescription)")
        }
        return result.report
    }

    /// The `.mvr` file as bytes. The same document and options always give the same bytes.
    public func exportData(_ document: StageDocument, scope: ExportScope = .document, fileName: String = "Export.mvr",
                           options: ExportOptions = ExportOptions(), progress: ProgressReporter = .none) throws -> (data: Data, report: ExportReport) {
        var writer = MVRSceneWriter(document: document, scope: scope, options: options, exporter: self, progress: progress,
                                    report: ExportReport(formatID: InterchangeFormat.mvr.id, sourceName: fileName))
        return try writer.run()
    }
}

/// Builds one export. One instance per export.
struct MVRSceneWriter {
    let document: StageDocument
    let scope: ExportScope
    let options: ExportOptions
    let exporter: MVRExporter
    let progress: ProgressReporter
    var report: ExportReport

    /// Scene nodes that are written.
    var exported = Set<NodeID>()
    /// Archive files other than the scene description, by name.
    var files: [String: Data] = [:]
    var usedFileNames = Set<String>()
    struct MeshKey: Hashable { var mesh: MeshID; var materials: [MaterialID?] }
    var meshFiles: [MeshKey: String?] = [:]
    /// Fixture type file name → archive entry (or nil if its bytes are missing, already reported).
    var gdtfEntries: [String: String?] = [:]
    /// Catalog product ID → mode name → GDTF breaks, for the placeholder GDTFs.
    var placeholders: [String: [String: Set<Int>]] = [:]
    var nodeCounter = 0
    /// Parametric parameters for VisionStage's `UserData` block (``MVRUserData``).
    var userDataEntries: [MVRUserData.Entry] = []

    static let fallbackLayerID = DeterministicID.make(LayerID.self, "mvr-export", "layer", "unassigned")

    init(document: StageDocument, scope: ExportScope, options: ExportOptions, exporter: MVRExporter, progress: ProgressReporter,
         report: ExportReport) {
        self.document = document; self.scope = scope; self.options = options; self.exporter = exporter
        self.progress = progress; self.report = report
    }

    // MARK: Run

    mutating func run() throws -> (data: Data, report: ExportReport) {
        report.sourceSpace = ResolvedSourceSpace(space: .mvrScene, unitOrigin: .file, upAxisOrigin: .file)
        if let target = options.targetSpace, target != .mvrScene {
            report.note("MVR is always millimetres, Z up; the requested \(target.unit.name), \(target.upAxis.rawValue.uppercased()) up was not used.")
        }
        try progress.report(0, phase: "Preparing")
        selectNodes()

        var root = XElement("GeneralSceneDescription", [("verMajor", "1"), ("verMinor", "6"), ("provider", "VisionStage"),
                                                        ("providerVersion", exporter.providerVersion)])
        var scene = XElement("Scene")
        scene.children.append(try auxData())
        try progress.report(0.1, phase: "Writing layers")
        scene.children.append(try layers())
        // UserData comes before Scene (XSD): what an import kept from other applications, plus
        // VisionStage's parametric parameters (PERF-02), collected while writing the layers.
        let kept = document.foreignData["mvr.UserData"].flatMap { $0.hasPrefix("<UserData") ? $0 : nil }
        if kept != nil { report.converted("element.UserData") }
        if let userData = MVRUserData.userData(kept: kept, ours: try MVRUserData.dataElement(userDataEntries)) {
            root.children.append(userData)
        }
        root.children.append(scene)
        try addPlaceholderGDTFs()

        var xml = XMLWriter()
        xml.write(root)
        try progress.report(0.9, phase: "Packing")
        var zip = ZipWriter()
        try zip.add("GeneralSceneDescription.xml", xml.data)
        for name in files.keys.sorted() {
            try zip.add(name, files[name]!, method: name.lowercased().hasSuffix(".gdtf") ? .store : .deflate)
        }
        let data = try zip.finish()
        try progress.report(1, phase: "Done")
        return (data, report)
    }

    // MARK: Selection

    /// Fills ``exported``: the scope's nodes that are visible (or all with `includeHidden`), minus
    /// lights, cameras and annotations without written children (MVR has no such objects).
    mutating func selectNodes() {
        var candidates = scope.sceneNodeIDs(in: document)
        if !options.includeHidden {
            let visible = Set(document.visibleSceneNodeIDs())
            let before = candidates.count
            candidates = candidates.filter(visible.contains)
            if before > candidates.count {
                report.note("\(before - candidates.count) hidden object(s) were not exported (hidden objects, layers or classes).")
            }
        }
        let set = Set(candidates)
        var result = Set<NodeID>()
        // Post-order: a node without an MVR form is kept only as a group for written children.
        for id in candidates.reversed() {
            guard let node = document.node(id) else { continue }
            switch node.kind {
            case .lightSource, .camera, .annotation:
                if node.childIDs.contains(where: { set.contains($0) && result.contains($0) }) { result.insert(id) } else {
                    report.lost("object.\(node.kind.tag.rawValue)", message: "“\(node.name)”: MVR has no \(Self.kindName(node.kind)); it was not exported.",
                                source: id.uuidString)
                }
            default:
                result.insert(id)
            }
        }
        exported = result
    }

    static func kindName(_ kind: NodeKind) -> String {
        switch kind {
        case .lightSource: "light source"
        case .camera: "camera"
        case .annotation: "annotation"
        default: kind.tag.rawValue
        }
    }

    // MARK: AUXData

    mutating func auxData() throws -> XElement {
        var aux = XElement("AUXData")
        for c in document.classes.sortedByID where c.id != StageClass.noneID {
            aux.children.append(XElement("Class", [("uuid", c.id.uuidString), ("name", c.name)]))
            report.converted("class")
            if c.color != nil || c.materialID != nil {
                report.lost("class", message: "Class “\(c.name)”: its colour and material are not part of MVR.", source: c.id.uuidString)
            }
        }
        for s in document.symbols.sortedByID {
            aux.children.append(try symdef(s))
        }
        for p in document.hangingPositions.sortedByID {
            aux.children.append(XElement("Position", [("uuid", p.id.uuidString), ("name", p.name)]))
            report.converted("position")
        }
        if let mappings = document.foreignData["mvr.MappingDefinitions"], !mappings.isEmpty {
            aux.children.append(.raw(mappings))
            report.converted("element.MappingDefinition")
        }
        return aux
    }

    /// A `Symdef` whose child list is every geometry item of the symbol's content, placed relative
    /// to the symbol origin. The importer reads it back as one content node.
    mutating func symdef(_ s: SymbolDefinition) throws -> XElement {
        var items: [GeometryItem] = []
        var dropped = 0
        func visit(_ id: NodeID, parent: StageTransform, depth: Int) {
            guard depth < 256, let node = document.node(id) else { return }
            let local = parent * node.transform
            switch node.kind {
            case .symbolInstance(let inst):
                items.append(.symbol(inst.symbolID, transform: local))
            case .geometry(let g):
                if g.curves != nil { dropped += 1 }
            case .group, .parametric, .fixture, .focusPoint:
                break
            case .lightSource, .camera, .annotation:
                dropped += 1
            }
            if case .symbolInstance = node.kind {} else {
                for item in node.kind.geometryItems {
                    var placed = item
                    placed.transform = local * item.transform
                    items.append(placed)
                }
            }
            for child in node.childIDs { visit(child, parent: local, depth: depth + 1) }
        }
        for root in s.rootNodeIDs { visit(root, parent: .identity, depth: 0) }
        if dropped > 0 {
            report.lost("symbol.content", count: dropped, message: "Symbol “\(s.name)”: 2D curves, lights, cameras and annotations inside it are not part of MVR.",
                        source: s.id.uuidString)
        }
        var e = XElement("Symdef", [("uuid", s.id.uuidString), ("name", s.name)])
        var list = try geometryList("ChildList", items: items, owner: s.id.rawValue, label: "Symbol “\(s.name)”")
        list.name = "ChildList"
        e.children = [list]
        report.converted("symbol")
        return e
    }

    // MARK: Layers

    mutating func layers() throws -> XElement {
        // Roots of the written tree, by layer, in document order.
        var rootsByLayer: [LayerID: [NodeID]] = [:]
        let knownLayers = Set(document.layers.map(\.id))
        var unassigned = 0
        for id in scope.sceneNodeIDs(in: document) where exported.contains(id) {
            guard let node = document.node(id) else { continue }
            if case .node(let parent) = node.parent, exported.contains(parent) { continue }
            let sceneRoot = document.sceneRootID(of: id) ?? id
            var layer = document.node(sceneRoot)?.layerID ?? Self.fallbackLayerID
            if !knownLayers.contains(layer) { layer = Self.fallbackLayerID; unassigned += 1 }
            rootsByLayer[layer, default: []].append(id)
        }
        var layers = XElement("Layers")
        var all = document.layers
        if rootsByLayer[Self.fallbackLayerID] != nil {
            all.append(DesignLayer(id: Self.fallbackLayerID, name: "Unassigned"))
            report.approximated("layer", message: "\(unassigned) object(s) have no design layer; they were put on a layer named “Unassigned”.")
        }
        for (i, layer) in all.enumerated() {
            if !options.includeHidden && !layer.isVisible { continue }
            var e = XElement("Layer", [("uuid", layer.id.uuidString), ("name", layer.name)])
            if !MVRNumber.isWritable(layer.elevation) {
                report.lost("layer", message: "Layer “\(layer.name)”: its elevation is not a finite number and was not written.", source: layer.id.uuidString)
            } else if layer.elevation != 0 {
                e.children.append(XElement("Matrix", text: MVRMatrix.text(StageTransform(translation: SIMD3(0, 0, layer.elevation)))))
            }
            var list = XElement("ChildList")
            for id in rootsByLayer[layer.id] ?? [] {
                if let child = try nodeElement(id, transform: localToLayer(id), layer: layer.id) { list.children.append(child) }
            }
            e.children.append(list)
            if layer.color != nil {
                report.lost("layer", message: "Layer “\(layer.name)”: its colour is not part of MVR.", source: layer.id.uuidString)
            }
            layers.children.append(e)
            report.converted("layer")
            try progress.report(0.1 + 0.75 * Double(i + 1) / Double(max(all.count, 1)), phase: "Writing layers")
        }
        return layers
    }

    /// A written root's transform in its layer: its own for a scene root; for a node exported
    /// without its parent (a selection), its parents' transforms are folded in.
    func localToLayer(_ id: NodeID) -> StageTransform {
        guard let node = document.node(id) else { return .identity }
        var t = node.transform
        for a in document.ancestorIDs(of: id) { if let n = document.node(a) { t = n.transform * t } }
        return t
    }

    // MARK: Nodes

    enum Element: String {
        case group = "GroupObject", sceneObject = "SceneObject", focusPoint = "FocusPoint", fixture = "Fixture"
        case truss = "Truss", support = "Support", videoScreen = "VideoScreen", projector = "Projector"

        /// Child element order (MVR 1.6 XSD; `xs:all` types in a fixed order too).
        var slots: [String] {
            switch self {
            case .group: ["Matrix", "Classing", "ChildList"]
            case .focusPoint: ["Matrix", "Classing", "Geometries"]
            case .sceneObject:
                ["Matrix", "Classing", "Geometries", "GDTFSpec", "GDTFMode", "CastShadow", "Addresses", "Alignments", "CustomCommands",
                 "Overwrites", "Connections", "FixtureID", "FixtureIDNumeric", "FixtureTypeId", "UnitNumber", "CustomId", "CustomIdType", "ChildList"]
            case .fixture:
                ["Matrix", "Classing", "GDTFSpec", "GDTFMode", "Focus", "CastShadow", "DMXInvertPan", "DMXInvertTilt", "Position", "Function",
                 "FixtureID", "FixtureIDNumeric", "FixtureTypeId", "UnitNumber", "ChildPosition", "Addresses", "Protocols", "Alignments",
                 "CustomCommands", "Overwrites", "Connections", "Color", "CustomIdType", "CustomId", "Mappings", "Gobo", "ChildList"]
            case .truss:
                ["Matrix", "Classing", "Position", "Geometries", "Function", "GDTFSpec", "GDTFMode", "CastShadow", "Addresses", "Alignments",
                 "CustomCommands", "Overwrites", "Connections", "ChildPosition", "ChildList", "FixtureID", "FixtureIDNumeric", "FixtureTypeId",
                 "UnitNumber", "CustomIdType", "CustomId"]
            case .support:
                ["Matrix", "Classing", "Position", "Geometries", "Function", "ChainLength", "GDTFSpec", "GDTFMode", "CastShadow", "Addresses",
                 "Alignments", "CustomCommands", "Overwrites", "Connections", "FixtureID", "FixtureIDNumeric", "FixtureTypeId", "UnitNumber",
                 "CustomIdType", "CustomId", "ChildList"]
            case .videoScreen:
                ["Matrix", "Classing", "Geometries", "Sources", "Function", "GDTFSpec", "GDTFMode", "CastShadow", "Addresses", "Alignments",
                 "CustomCommands", "Overwrites", "Connections", "ChildList", "FixtureID", "FixtureIDNumeric", "FixtureTypeId", "UnitNumber",
                 "CustomIdType", "CustomId"]
            case .projector:
                ["Matrix", "Classing", "Geometries", "Projections", "GDTFSpec", "GDTFMode", "CastShadow", "Addresses", "Alignments",
                 "CustomCommands", "Overwrites", "Connections", "ChildList", "FixtureID", "FixtureIDNumeric", "FixtureTypeId", "UnitNumber",
                 "CustomIdType", "CustomId"]
            }
        }

        /// Children the XSD requires, with the value written when the document has none.
        var required: [(String, XElement)] {
            switch self {
            case .group: [("ChildList", XElement("ChildList"))]
            case .focusPoint, .sceneObject: [("Geometries", XElement("Geometries"))]
            case .fixture: [("FixtureID", XElement("FixtureID")), ("UnitNumber", XElement("UnitNumber", text: "0"))]
            case .truss, .videoScreen: [("Geometries", XElement("Geometries")), ("FixtureID", XElement("FixtureID"))]
            case .support: [("Geometries", XElement("Geometries")), ("ChainLength", XElement("ChainLength", text: "0")), ("FixtureID", XElement("FixtureID"))]
            case .projector: [("Geometries", XElement("Geometries")), ("Projections", XElement("Projections")), ("FixtureID", XElement("FixtureID"))]
            }
        }
    }

    /// Foreign keys that are not elements of their own.
    static let specialForeignKeys: Set<String> = ["mvr.Addresses.Network", "mvr.multipatch"]

    /// One object and everything under it. Built without recursion (an explicit stack, then the
    /// elements assembled bottom-up), so document depth costs heap, not stack: each level of the
    /// old recursion took kilobytes of stack and 32 levels overflowed a 512 KB thread.
    /// Below ``MVRFragmentBuilder/maxNestingDepth`` levels the descendants are written flat, as
    /// children of the last level with their placement folded in, so the file reads back within
    /// the importer's limit.
    mutating func nodeElement(_ id: NodeID, transform: StageTransform, layer: LayerID) throws -> XElement? {
        struct Built { var element: XElement; var childListIndex: Int?; var children: [Int] = [] }
        var built: [Built?] = []
        var stack: [(id: NodeID, transform: StageTransform, depth: Int, parent: Int?, leaf: Bool)] = [(id, transform, 1, nil, false)]
        while let item = stack.popLast() {
            guard let node = document.node(item.id) else { continue }
            let children = item.leaf ? [] : node.childIDs.filter { exported.contains($0) }
            guard let shell = try nodeShell(item.id, transform: item.transform, layer: layer, hasChildren: !children.isEmpty) else { continue }
            let index = built.count
            built.append(Built(element: shell.element, childListIndex: shell.childListIndex))
            if let parent = item.parent { built[parent]?.children.append(index) }
            if children.isEmpty { continue }
            if item.depth < MVRFragmentBuilder.maxNestingDepth {
                for child in children.reversed() {
                    stack.append((child, document.node(child)?.transform ?? .identity, item.depth + 1, index, false))
                }
            } else {
                // Every descendant, depth first, placed relative to this object, without children of its own.
                var flat: [(NodeID, StageTransform)] = []
                var pending: [(NodeID, StageTransform)] = children.reversed().map { ($0, document.node($0)?.transform ?? .identity) }
                var seen = Set<NodeID>()
                while let (child, t) = pending.popLast() {
                    guard seen.insert(child).inserted, let c = document.node(child) else { continue }
                    flat.append((child, t))
                    for g in c.childIDs.reversed() where exported.contains(g) { pending.append((g, t * (document.node(g)?.transform ?? .identity))) }
                }
                if flat.count > children.count {
                    report.approximated("nesting", count: flat.count - children.count,
                                        message: "“\(node.name)”: objects nested more than \(MVRFragmentBuilder.maxNestingDepth) levels deep were written at level \(MVRFragmentBuilder.maxNestingDepth), keeping their positions.")
                }
                for (child, t) in flat.reversed() { stack.append((child, t, item.depth + 1, index, true)) }
            }
        }
        // Children always come after their parent in `built`, so a reverse pass finishes them first.
        var finished = [XElement?](repeating: nil, count: built.count)
        for i in built.indices.reversed() {
            guard let b = built[i] else { continue }
            var e = b.element
            if let slot = b.childListIndex {
                let kids = b.children.compactMap { finished[$0] }
                if !kids.isEmpty || e.name == Element.group.rawValue {
                    e.children[slot].children = kids   // a group keeps its required, possibly empty, ChildList
                } else {
                    e.children.remove(at: slot)
                }
            }
            finished[i] = e
        }
        return finished.first ?? nil
    }

    /// One object's element. With `hasChildren`, an empty `ChildList` holds the children's place
    /// (at `childListIndex`) for ``nodeElement(_:transform:layer:)`` to fill.
    mutating func nodeShell(_ id: NodeID, transform: StageTransform, layer: LayerID,
                            hasChildren: Bool) throws -> (element: XElement, childListIndex: Int?)? {
        guard let node = document.node(id) else { return nil }
        nodeCounter += 1
        if nodeCounter % 500 == 0 { try progress.checkCancellation() }
        let label = "“\(node.name)”"
        var slots: [String: [XElement]] = [:]
        var attributes: [(String, String)] = [("uuid", id.uuidString), ("name", node.name)]
        func put(_ slot: String, _ e: XElement) { slots[slot, default: []].append(e) }
        func leaf(_ slot: String, _ text: String?) { if let text { put(slot, XElement(slot, text: text)) } }

        if MVRMatrix.isWritable(transform) {
            put("Matrix", XElement("Matrix", text: MVRMatrix.text(transform)))
        } else {
            report.lost("matrix", message: "\(label): its placement is not a finite number; it was written at its parent's origin.", source: id.uuidString)
        }
        if node.classID != StageClass.noneID, document.classes[node.classID] != nil {
            put("Classing", XElement("Classing", text: node.classID.uuidString))
        }
        var attachmentWritten = false
        let element: Element
        switch node.kind {
        case .group:
            element = .group
        case .lightSource, .camera, .annotation:
            element = .group
            report.approximated("object.\(node.kind.tag.rawValue)", message: "\(label): MVR has no \(Self.kindName(node.kind)); written as a group for its children.",
                                source: id.uuidString)
        case .geometry(let g):
            element = .sceneObject
            put("Geometries", try geometryList("Geometries", items: g.items, owner: id.rawValue, label: label))
            if g.curves != nil {
                report.lost("curves", message: "\(label): 2D curves are not part of MVR.", source: id.uuidString)
            }
        case .symbolInstance(let inst):
            element = .sceneObject
            put("Geometries", try geometryList("Geometries", items: [.symbol(inst.symbolID)], owner: id.rawValue, label: label))
        case .focusPoint(let f):
            element = .focusPoint
            put("Geometries", try geometryList("Geometries", items: f.geometry, owner: id.rawValue, label: label))
        case .parametric(let p):
            element = Self.element(for: p.typeID)
            var items = p.importedGeometry
            if items.isEmpty, let deck = DeckParameters(p), let item = try deckItem(DeckLayout(deck), nodeID: id) {
                items = [item]   // the deck's own platforms, legs, skirts and rails
            } else if items.isEmpty, ParametricModel.isD1_02Object(p), let model = ParametricModel.model(for: p),
                      let item = try parametricItem(model, nodeID: id) {
                items = [item]   // an LED wall's cabinets and rigging, a line array's boxes and frame (D1-02)
            } else if items.isEmpty, let box = try boxItem(for: p, nodeID: id) {
                items = [box]
                report.approximated("parametric.geometry", message: "\(label): drawn as a box from its size (the parametric shape is not part of MVR).",
                                    source: id.uuidString)
            }
            let geometries = try geometryList("Geometries", items: items, owner: id.rawValue, label: label)
            put("Geometries", geometries)
            userDataEntries.append(MVRUserData.Entry(id: id, geometryDigest: MVRUserData.digest(geometries), payload: MVRUserData.Payload(p)))
            let others = p.parameters.keys.filter { !(element == .support && $0 == "chainLength") }
            if !others.isEmpty || p.catalogProductID != nil {
                report.approximated("parametric", message: "\(label): its parameters\(p.catalogProductID.map { " and catalog product \($0)" } ?? "") are kept for VisionStage in the file's UserData; other applications see only its geometry.",
                                    source: id.uuidString)
            }
            if let position = p.hangingPositionID, document.hangingPositions[position] != nil {
                if element.slots.contains("Position") { leaf("Position", position.uuidString) } else {
                    report.lost("position", message: "\(label): a \(element.rawValue) cannot name a position in MVR.", source: id.uuidString)
                }
            }
            if let function = p.function {
                if element.slots.contains("Function") { leaf("Function", function) } else {
                    report.lost("function", message: "\(label): a \(element.rawValue) has no Function in MVR.", source: id.uuidString)
                }
            }
            if let ref = p.gdtf { leaf("GDTFSpec", gdtfSpec(for: ref, label: label, nodeID: id)) }
            leaf("GDTFMode", p.modeName)
            if element == .support {
                if let chain = p.parameters["chainLength"]?.doubleValue, chain.isFinite {
                    leaf("ChainLength", MVRNumber.millimetres(chain))
                } else {
                    report.approximated("support", message: "\(label) has no chain length; 0 was written (MVR requires one).", source: id.uuidString)
                }
            }
            if element == .truss, let a = node.attachmentPoint { leaf("ChildPosition", a); attachmentWritten = true }
            report.converted("parametric")
        case .fixture(let f):
            element = f.geometry.isEmpty ? .fixture : .sceneObject
            if element == .sceneObject {
                put("Geometries", try geometryList("Geometries", items: f.geometry, owner: id.rawValue, label: label))
            }
            try fixtureContent(f, node: node, element: element, label: label, put: &slots, attributes: &attributes)
            if element == .fixture, let a = node.attachmentPoint { leaf("ChildPosition", a); attachmentWritten = true }
        }
        if node.attachmentPoint != nil && !attachmentWritten {
            report.lost("childPosition", message: "\(label): a \(element.rawValue) cannot be attached to a GDTF geometry in MVR.", source: id.uuidString)
        }
        if let multipatch = node.foreignData["mvr.multipatch"], !attributes.contains(where: { $0.0 == "multipatch" }) {
            attributes.append(("multipatch", multipatch))
        }
        if node.layerID != layer {
            report.approximated("layer.child", message: "\(label) is on another layer than its parent; MVR puts it on the parent's layer.", source: id.uuidString)
        }
        if !node.records.isEmpty {
            report.lost("records", count: node.records.count, message: "\(label): record fields are not part of MVR.", source: id.uuidString)
        }

        // Children: their place only (see nodeElement).
        if hasChildren { put("ChildList", XElement("ChildList")) }

        // Kept XML: in its XSD place, or after everything else.
        var trailing: [XElement] = []
        for key in node.foreignData.keys.sorted() where key.hasPrefix("mvr.") && !Self.specialForeignKeys.contains(key) {
            let name = String(key.dropFirst(4))
            let xml = node.foreignData[key]!
            if element.slots.contains(name) && slots[name] == nil {
                slots[name] = [.raw(xml)]
            } else {
                trailing.append(.raw(xml))
            }
            report.converted("element.\(name)")
        }
        for (slot, value) in element.required where slots[slot] == nil { slots[slot] = [value] }

        var e = XElement(element.rawValue, attributes)
        var childListIndex: Int?
        for slot in element.slots {
            if slot == "ChildList", hasChildren { childListIndex = e.children.count }
            e.children += slots[slot] ?? []
        }
        e.children += trailing
        report.converted("object.\(element.rawValue)")
        return (e, childListIndex)
    }

    static func element(for type: ParametricTypeID) -> Element {
        switch type {
        case .truss: .truss
        case .support: .support
        case .videoScreen: .videoScreen
        case .projector: .projector
        default: .sceneObject
        }
    }

    // MARK: Fixtures

    mutating func fixtureContent(_ f: FixtureData, node: StageNode, element: Element, label: String,
                                 put slots: inout [String: [XElement]], attributes: inout [(String, String)]) throws {
        let id = node.id
        func leaf(_ slot: String, _ text: String?) { if let text { slots[slot, default: []].append(XElement(slot, text: text)) } }
        func fixtureOnly(_ what: String, _ present: Bool) {
            if present && element != .fixture {
                report.lost("fixture.\(what)", message: "\(label): a fixture with its own geometry is written as a SceneObject, which has no \(what).",
                            source: id.uuidString)
            }
        }

        // Fixture type: its GDTF, or a placeholder for a catalog product.
        var mode = f.modeName
        if let ref = f.gdtf {
            leaf("GDTFSpec", gdtfSpec(for: ref, label: label, nodeID: id))
        } else if let productID = f.catalogProductID, let product = exporter.catalog.product(id: productID) {
            mode = mode ?? "Default"
            let breaks = Set((f.patch?.addresses ?? []).map { $0.dmxBreak + 1 })
            placeholders[product.id, default: [:]][mode!, default: []].formUnion(breaks.isEmpty ? [1] : breaks)
            leaf("GDTFSpec", GDTFPlaceholder.fileName(for: product))
            report.approximated("fixture.placeholderGDTF", message: "\(label): catalog product \(product.brand) \(product.model) has no GDTF; a placeholder GDTF (size only, one dimmer channel per break) was written. Replace it with the manufacturer's file.",
                                source: id.uuidString)
        } else {
            report.approximated("fixture.noType", message: "\(label) has no fixture type; it is written without a GDTF.", source: id.uuidString)
        }
        leaf("GDTFMode", mode)

        if let focus = f.focusPointID {
            if element == .fixture, exported.contains(focus), case .focusPoint? = document.node(focus)?.kind {
                leaf("Focus", focus.uuidString)
            } else if element == .fixture {
                report.lost("focus", message: "\(label) aims at a focus point that is not exported.", source: id.uuidString)
            } else {
                fixtureOnly("Focus", true)
            }
        }
        if f.castsShadows { leaf("CastShadow", "true") }
        if element == .fixture {
            if f.invertPan { leaf("DMXInvertPan", "true") }
            if f.invertTilt { leaf("DMXInvertTilt", "true") }
            if let position = f.hangingPositionID, document.hangingPositions[position] != nil { leaf("Position", position.uuidString) }
            leaf("Function", f.function)
            if let c = f.color {
                if [c.x, c.y, c.luminance].allSatisfy(MVRNumber.isWritable) {
                    leaf("Color", "\(MVRNumber.decimal(c.x)),\(MVRNumber.decimal(c.y)),\(MVRNumber.decimal(c.luminance))")
                } else {
                    report.lost("fixture.color", message: "\(label): its colour is not a finite number and was not written.", source: id.uuidString)
                }
            }
            leaf("Gobo", f.gobo)
        } else {
            fixtureOnly("DMXInvertPan", f.invertPan)
            fixtureOnly("DMXInvertTilt", f.invertTilt)
            fixtureOnly("Position", f.hangingPositionID != nil)
            fixtureOnly("Function", f.function != nil)
            fixtureOnly("Color", f.color != nil)
            fixtureOnly("Gobo", f.gobo != nil)
        }
        leaf("FixtureID", f.fixtureID)
        leaf("FixtureIDNumeric", f.fixtureIDNumeric.map(String.init))
        leaf("UnitNumber", f.unitNumber.map(String.init))
        leaf("CustomId", f.customID.map(String.init))
        leaf("CustomIdType", f.customIDType.map(String.init))

        // Patch: the absolute address (an `xs:integer` in the XSD) per break.
        var addresses = XElement("Addresses")
        for a in (f.patch?.addresses ?? []).sorted(by: { $0.dmxBreak < $1.dmxBreak }) {
            guard a.isValid else {
                report.lost("patch", message: "\(label): DMX address \(a.universe).\(a.address) (break \(a.dmxBreak)) is invalid and was not written.",
                            source: id.uuidString)
                continue
            }
            addresses.children.append(XElement("Address", [("break", String(a.dmxBreak))], text: String(a.absolute)))
            report.converted("patch")
        }
        if let network = node.foreignData["mvr.Addresses.Network"] { addresses.children.append(.raw(network)) }
        if !addresses.children.isEmpty { slots["Addresses", default: []].append(addresses) }

        if let parent = f.multipatchParentID {
            if exported.contains(parent), case .fixture? = document.node(parent)?.kind {
                attributes.append(("multipatch", parent.uuidString))
            } else {
                report.lost("multipatch", message: "\(label) repeats a fixture that is not exported.", source: id.uuidString)
            }
        }
        report.converted("fixture")
    }

    /// The `GDTFSpec` for a fixture type, embedding its file the first time.
    mutating func gdtfSpec(for ref: GDTFReference, label: String, nodeID: NodeID) -> String? {
        guard let type = document.fixtureTypes[ref.fixtureTypeID], !type.fileName.isEmpty else {
            report.lost("gdtf", message: "\(label) refers to a fixture type that is not in the document.", source: nodeID.uuidString)
            return nil
        }
        if gdtfEntries[type.fileName] == nil {
            if let bytes = options.gdtfFiles[type.fileName] {
                let entry = type.fileName.lowercased().hasSuffix(".gdtf") ? type.fileName : type.fileName + ".gdtf"
                files[entry] = bytes
                usedFileNames.insert(entry.lowercased())
                gdtfEntries[type.fileName] = .some(entry)
                report.converted("gdtf", message: "\(type.fileName) embedded unchanged.", source: type.fileName)
            } else {
                gdtfEntries[type.fileName] = .some(nil)
                report.lost("gdtf", message: "\(type.fileName) is not in the document's files; receiving applications will ask for it or use their own copy.",
                            source: type.fileName)
            }
        }
        return type.fileName
    }

    mutating func addPlaceholderGDTFs() throws {
        for productID in placeholders.keys.sorted() {
            guard let product = exporter.catalog.product(id: productID) else { continue }
            let name = GDTFPlaceholder.fileName(for: product)
            files[name] = try GDTFPlaceholder.make(for: product, modes: placeholders[productID]!)
            usedFileNames.insert(name.lowercased())
            report.approximated("gdtf.placeholder", message: "\(name): generated from the catalog.", source: name)
        }
    }

    // MARK: Geometry

    /// A `Geometries` (or symdef `ChildList`) element: `Geometry3D` items first, then `Symbol`
    /// items (the XSD's order), each with its matrix.
    mutating func geometryList(_ name: String, items: [GeometryItem], owner: UUID, label: String) throws -> XElement {
        var meshes: [XElement] = []
        var symbols: [XElement] = []
        for item in items {
            switch item.source {
            case .mesh(let ref):
                guard let file = try meshFile(ref, label: label) else { continue }
                meshes.append(XElement("Geometry3D", [("fileName", file)], children: matrix(item.transform, label: label)))
                report.converted("geometryItem")
            case .symbol(let symbolID):
                guard document.symbol(symbolID) != nil else {
                    report.lost("geometryItem", message: "\(label) places a symbol that is not in the document.", source: symbolID.uuidString)
                    continue
                }
                let uuid = item.sourceID ?? MVRIDs.generatedSymbolUUID(owner: owner, index: symbols.count)
                symbols.append(XElement("Symbol", [("uuid", uuid.uuidString), ("symdef", symbolID.uuidString)],
                                        children: matrix(item.transform, label: label)))
                report.converted("geometryItem")
            }
        }
        return XElement(name, children: meshes + symbols)
    }

    /// A geometry item's `Matrix`, left out when it is the identity (the MVR default) or not
    /// finite (reported).
    mutating func matrix(_ t: StageTransform, label: String) -> [XElement] {
        guard MVRMatrix.isWritable(t) else {
            report.lost("matrix", message: "\(label): a geometry's placement is not a finite number; identity was written.")
            return []
        }
        return t == .identity ? [] : [XElement("Matrix", text: MVRMatrix.text(t))]
    }

    /// The GLB file for a mesh with a material assignment, written the first time.
    mutating func meshFile(_ ref: MeshReference, label: String) throws -> String? {
        let key = MeshKey(mesh: ref.meshID, materials: ref.materials)
        if let cached = meshFiles[key] { return cached }
        guard let mesh = document.meshes[ref.meshID] else {
            report.lost("mesh", message: "\(label) uses a mesh that is not in the document.", source: ref.meshID.uuidString)
            meshFiles[key] = .some(nil)
            return nil
        }
        let slotCount = max(mesh.materialSlotCount, ref.materials.count)
        var slotMaterials: [StageMaterial?] = []
        var materialIDs: [MaterialID?] = []
        for slot in 0..<slotCount {
            let id = slot < ref.materials.count ? ref.materials[slot] : nil
            let material = id.flatMap { document.materials[$0] }
            if id != nil && material == nil {
                report.lost("material", message: "\(label): a material is not in the document; the default is used.", source: id!.uuidString)
            }
            if let m = material, m.baseColorTexture != nil || m.normalTexture != nil {
                report.lost("material.texture", message: "Material “\(m.name)”: textures are not exported yet.", source: m.id.uuidString)
            }
            slotMaterials.append(material)
            materialIDs.append(material?.id)
        }
        let data: Data
        do {
            data = try GLBWriter.write(mesh, slotMaterials: slotMaterials,
                                       identity: GLBVisionStageInfo(meshID: mesh.id, name: mesh.name, source: mesh.source, materials: materialIDs))
        } catch {
            report.lost("mesh", message: "Mesh “\(mesh.name)” is empty and was not written.", source: mesh.id.uuidString)
            meshFiles[key] = .some(nil)
            return nil
        }
        let name = uniqueFileName(Self.glbBaseName(name: mesh.name, sourceFile: mesh.source?.fileName))
        files[name] = data
        meshFiles[key] = .some(name)
        report.converted("mesh", message: "“\(name)”: \(mesh.triangleCount) triangles.", source: name)
        return name
    }

    /// The mesh's original file name if it was a root GLB, else its name; always `.glb`.
    static func glbBaseName(name: String, sourceFile: String?) -> String {
        var base = name
        if let file = sourceFile, !file.contains("/"), !file.contains("\\") { base = file }
        let lower = base.lowercased()
        for ext in [".glb", ".gltf", ".3ds", ".obj", ".fbx", ".stl", ".dae", ".usdz", ".usd"] where lower.hasSuffix(ext) {
            base = String(base.dropLast(ext.count))
            break
        }
        let bad: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        base = String(base.map { bad.contains($0) || $0.isNewline ? "_" : $0 }).trimmingCharacters(in: .whitespaces)
        if base.isEmpty || base.hasPrefix(".") { base = "mesh" + base }
        return base + ".glb"
    }

    /// `name`, or `name-2`, `name-3` … so no two archive files differ only by case (MVR rule).
    mutating func uniqueFileName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 2
        while usedFileNames.contains(candidate.lowercased()) || candidate.caseInsensitiveCompare("GeneralSceneDescription.xml") == .orderedSame {
            candidate = "\(stem)-\(n).\(ext)"
            n += 1
        }
        usedFileNames.insert(candidate.lowercased())
        return candidate
    }

    /// A box for a parametric object without imported geometry, sized like the renderer sizes it
    /// (parameters, then the catalog product, then the type's default); nil if no size is known.
    mutating func boxItem(for p: ParametricObject, nodeID: NodeID) throws -> GeometryItem? {
        var size: SIMD3<Double>? = Self.defaultSize(p.typeID)
        if let product = p.catalogProductID.flatMap({ exporter.catalog.product(id: $0) }) { size = product.size }
        func length(_ key: String) -> Double? { p.parameters[key]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        if var s = size ?? (length("width") != nil ? SIMD3(1, 1, 1) : nil) {
            if let w = length("width") { s.x = w }
            if let d = length("depth") { s.y = d }
            if let h = length("height") { s.z = h }
            if let c = length("clearance") { s.z = c }
            if p.typeID == .truss {
                if let l = length("length") { s.x = l }
                if let profile = p.parameters["profile"]?.stringValue, let t = Self.trussProfileSize(profile) { s.y = t; s.z = t }
                if let t = length("size") { s.y = t; s.z = t }
            }
            size = s
        }
        guard let size else { return nil }
        let meshID = DeterministicID.make(MeshID.self, "mvr-export", "box", nodeID.uuidString)
        let mesh = SampleDocuments.boxMesh(id: meshID, name: "Box", size: SIMD3<Float>(size))
        guard let data = try? GLBWriter.write(mesh) else { return nil }
        let name = uniqueFileName(Self.glbBaseName(name: "\(document.node(nodeID)?.name ?? "Object") box", sourceFile: nil))
        files[name] = data
        meshFiles[MeshKey(mesh: meshID, materials: [])] = .some(name)
        return .mesh(MeshReference(meshID: meshID))
    }

    /// A parametric deck's geometry (D1-01) as a GLB mesh, one material per surface.
    mutating func deckItem(_ layout: DeckLayout, nodeID: NodeID) throws -> GeometryItem? {
        let meshID = DeterministicID.make(MeshID.self, "mvr-export", "deck", nodeID.uuidString)
        let mesh = layout.mesh(id: meshID, name: "Deck")
        let materials: [StageMaterial?] = layout.surfaces.map { surface in
            let m = layout.material(for: surface)
            return StageMaterial(id: DeterministicID.make(MaterialID.self, "mvr-export", "deck", surface.rawValue),
                                 name: "Deck \(surface.rawValue)", baseColor: m.color, metallic: m.metallic, roughness: m.roughness)
        }
        guard let data = try? GLBWriter.write(mesh, slotMaterials: materials) else { return nil }
        let name = uniqueFileName(Self.glbBaseName(name: document.node(nodeID)?.name ?? "Deck", sourceFile: nil))
        files[name] = data
        meshFiles[MeshKey(mesh: meshID, materials: [])] = .some(name)
        return .mesh(MeshReference(meshID: meshID))
    }

    /// A parametric LED wall's or line array's solids (D1-02) as a GLB mesh, one material per
    /// surface (the coverage preview is not exported).
    mutating func parametricItem(_ model: ParametricModel, nodeID: NodeID) throws -> GeometryItem? {
        let meshID = DeterministicID.make(MeshID.self, "mvr-export", "parametric", nodeID.uuidString)
        let mesh = model.mesh(id: meshID, name: document.node(nodeID)?.name ?? "Object")
        let materials: [StageMaterial?] = model.solidMaterials.map { index in
            let m = model.materials[index]
            return StageMaterial(id: DeterministicID.make(MaterialID.self, "mvr-export", "parametric", m.name),
                                 name: m.name, baseColor: m.color, metallic: m.metallic, roughness: m.roughness)
        }
        guard let data = try? GLBWriter.write(mesh, slotMaterials: materials) else { return nil }
        let name = uniqueFileName(Self.glbBaseName(name: document.node(nodeID)?.name ?? "Object", sourceFile: nil))
        files[name] = data
        meshFiles[MeshKey(mesh: meshID, materials: [])] = .some(name)
        return .mesh(MeshReference(meshID: meshID))
    }

    /// Default sizes (X width, Y depth, Z height) of parametric types (the renderer's defaults).
    static func defaultSize(_ type: ParametricTypeID) -> SIMD3<Double>? {
        switch type {
        case .deck: SIMD3(2, 1, 0.4)
        case .stairs: SIMD3(1, 1.2, 1)
        case .truss: SIMD3(3, 0.29, 0.29)
        case .roof: SIMD3(14, 12, 9)
        case .tent: SIMD3(3, 3, 3)
        case .support: SIMD3(0.3, 0.3, 0.55)
        case .videoScreen: SIMD3(3, 0.1, 2)
        case .projector: SIMD3(0.5, 0.6, 0.25)
        case "barrier": SIMD3(1.2, 1, 1.2)
        case "mobileStage": SIMD3(10, 8, 8)
        default: nil
        }
    }

    static func trussProfileSize(_ name: String) -> Double? {
        switch name.uppercased() {
        case "F14", "F24": 0.22
        case "F23", "F33", "F32", "F34": 0.29
        case "F42", "F43", "F44": 0.39
        case "F52", "F53", "F54": 0.52
        default: nil
        }
    }
}
