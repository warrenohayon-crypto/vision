import Foundation
import simd
import VisionStageCore

/// Prepares sheets for drawing (D3-01): one ``PlanDisplayList`` per distinct projection and
/// visibility, the title-block text and the equipment table, all from a document snapshot and
/// without RealityKit, so the same output feeds the PDF exporter, printing and the app's sheet
/// editor. Build it off the main thread; the result is a value.
///
/// 3D objects are outlined from their boxes, as the plan view does: document meshes by their
/// bounds, catalog products by the geometry of ``products`` (the app passes the renderer's
/// product models; the default is the export box of each product's size).
public struct SheetPlotter: Sendable {
    public let document: StageDocument
    public let strings: SheetStrings
    public let catalog: ProductCatalog
    /// World corners of every 3D object in the scene (the plan list's `objectCorners`).
    public let objectCorners: [NodeID: [SIMD3<Double>]]

    public init(document: StageDocument, products: any ProceduralGeometrySource = BoxProductGeometry(),
                strings: SheetStrings = .english, catalog: ProductCatalog = .bundled) {
        self.document = document
        self.strings = strings
        self.catalog = catalog
        self.objectCorners = Self.objectCorners(of: document, products: products)
    }

    /// Display-list options for white paper: dark default pens.
    public static let paperOptions = PlanDisplayList.Options(
        curveTolerance: 0.002, defaultStroke: .black, defaultObject: StageColor(red: 0.2, green: 0.3, blue: 0.45))

    /// Draws every sheet of `sheets` (default: the document's) from the same display lists.
    public func prepare(_ sheets: [Sheet]? = nil) -> [PreparedSheet] {
        var cache: [ListKey: PlanDisplayList] = [:]
        var equipment: EquipmentTable?
        return (sheets ?? document.sheetSet.sheets).map { prepare($0, cache: &cache, equipment: &equipment) }
    }

    /// Prepares one sheet.
    public func prepare(_ sheet: Sheet) -> PreparedSheet {
        var cache: [ListKey: PlanDisplayList] = [:]
        var equipment: EquipmentTable?
        return prepare(sheet, cache: &cache, equipment: &equipment)
    }

    struct ListKey: Hashable {
        var projection: PlanProjection
        var visibility: VisibilityOverrides
    }

    private func prepare(_ sheet: Sheet, cache: inout [ListKey: PlanDisplayList], equipment: inout EquipmentTable?) -> PreparedSheet {
        var viewports: [PreparedViewport] = []
        for vp in sheet.viewports {
            switch vp.content {
            case .drawing:
                let key = ListKey(projection: vp.projection, visibility: vp.visibility)
                let list: PlanDisplayList
                if let cached = cache[key] {
                    list = cached
                } else {
                    list = PlanDisplayList.build(document.applyingVisibility(vp.visibility), projection: vp.projection,
                                                 objectCorners: objectCorners, options: Self.paperOptions)
                    cache[key] = list
                }
                viewports.append(PreparedViewport(viewport: vp, list: list, table: nil))
            case .equipmentTable:
                if equipment == nil { equipment = EquipmentTable(document: document, catalog: catalog, strings: strings) }
                viewports.append(PreparedViewport(viewport: vp, list: nil, table: equipment))
            }
        }
        return PreparedSheet(sheet: sheet, titleBlock: document.resolvedTitleBlock(for: sheet), viewports: viewports,
                             strings: strings)
    }

    /// The display list of one projection with a viewport's visibility (for callers that cache
    /// lists themselves, such as the app's sheet editor).
    public func displayList(projection: PlanProjection, visibility: VisibilityOverrides = .none) -> PlanDisplayList {
        PlanDisplayList.build(document.applyingVisibility(visibility), projection: projection,
                              objectCorners: objectCorners, options: Self.paperOptions)
    }

    /// The equipment table of the document.
    public func equipmentTable() -> EquipmentTable {
        EquipmentTable(document: document, catalog: catalog, strings: strings)
    }

    /// The page bounds (metres) of everything `projection` shows, for fitting a new viewport.
    public func modelBounds(projection: PlanProjection, visibility: VisibilityOverrides = .none) -> (min: SIMD2<Double>, max: SIMD2<Double>)? {
        PlanDisplayList.build(document.applyingVisibility(visibility), projection: projection,
                              objectCorners: objectCorners, options: Self.paperOptions).bounds
    }

    /// A sheet showing the whole top plan, for documents without sheets (and the "New Sheet" command).
    public func automaticSheet(paper: PaperSize = .iso(.a3), orientation: PaperOrientation = .landscape) -> Sheet {
        Sheet.fitting(modelBounds: modelBounds(projection: .top), projection: .top, number: "1",
                      title: strings.automaticSheetTitle, viewportName: strings.automaticViewportName,
                      paper: paper, orientation: orientation)
    }

    // MARK: Object outlines

    /// The 8 world corners of each scene node's box (its meshes, symbol content or product model),
    /// or its origin for objects without a box and without children, as the app's plan view does.
    /// Nodes that draw only 2D content are left out. Layer elevation is applied to scene roots.
    public static func objectCorners(of document: StageDocument,
                                     products: any ProceduralGeometrySource) -> [NodeID: [SIMD3<Double>]] {
        var result: [NodeID: [SIMD3<Double>]] = [:]
        var productBoxes: [String: ModelBounds?] = [:]
        var visited = Set<NodeID>()
        func visit(_ id: NodeID, parent: StageTransform) {
            guard visited.insert(id).inserted, let node = document.node(id) else { return }
            let world = parent * node.transform
            if let local = localBox(of: node) {
                result[id] = local.corners.map { world.apply(toPoint: $0) }
            } else if node.childIDs.isEmpty, !PlanDisplayList.isPurely2D(node, in: document) {
                switch node.kind {
                case .geometry, .group: break
                default: result[id] = [world.translation]
                }
            }
            for child in node.childIDs { visit(child, parent: world) }
        }
        func localBox(of node: StageNode) -> ModelBounds? {
            guard !PlanDisplayList.isPurely2D(node, in: document) else { return nil }
            var box: ModelBounds?
            func add(_ b: ModelBounds?) { if let b { box = box.map { $0.union(b) } ?? b } }
            for item in node.kind.geometryItems {
                switch item.source {
                case .mesh(let ref):
                    guard let mb = document.meshes[ref.meshID]?.bounds else { continue }
                    add(DocumentBounds.transformed(ModelBounds(min: SIMD3<Double>(mb.min), max: SIMD3<Double>(mb.max)),
                                                   by: item.transform))
                case .symbol(let symbolID):
                    add(DocumentBounds.symbolBounds(symbolID, in: document, depth: 1).map { DocumentBounds.transformed($0, by: item.transform) })
                }
            }
            if case .symbolInstance(let s) = node.kind {
                add(DocumentBounds.symbolBounds(s.symbolID, in: document, depth: 1))
            }
            if box == nil, let key = products.geometryKey(for: node, in: document) {
                if let cached = productBoxes[key] {
                    add(cached)
                } else {
                    var b: ModelBounds?
                    if let geometry = products.geometry(for: node, in: document) {
                        let points = geometry.parts.flatMap { $0.positions.map { SIMD3<Double>($0) } }
                        b = ModelBounds(points: points)
                    }
                    productBoxes[key] = b
                    add(b)
                }
            }
            return box
        }
        for root in document.sceneRootIDs {
            let elevation = document.node(root)?.layerID.flatMap { document.layer($0)?.elevation } ?? 0
            visit(root, parent: StageTransform(translation: SIMD3(0, 0, elevation)))
        }
        return result
    }
}

/// One sheet ready to draw: its display lists, title-block text and tables.
public struct PreparedSheet: Sendable {
    public var sheet: Sheet
    public var titleBlock: ResolvedTitleBlock
    public var viewports: [PreparedViewport]
    public var strings: SheetStrings

    public init(sheet: Sheet, titleBlock: ResolvedTitleBlock, viewports: [PreparedViewport], strings: SheetStrings) {
        self.sheet = sheet; self.titleBlock = titleBlock; self.viewports = viewports; self.strings = strings
    }
}

public struct PreparedViewport: Sendable {
    public var viewport: SheetViewport
    /// Drawing viewports.
    public var list: PlanDisplayList?
    /// Equipment-table viewports.
    public var table: EquipmentTable?

    public init(viewport: SheetViewport, list: PlanDisplayList?, table: EquipmentTable?) {
        self.viewport = viewport; self.list = list; self.table = table
    }
}

/// The equipment list (P1-01) as table rows for a sheet: products, fixture types without a
/// product, truss and deck pieces, then a total.
public struct EquipmentTable: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public var quantity: String
        public var item: String
        public var brand: String
        public var weight: String
        public var isTotal = false
    }

    public var headers: [String]
    public var rows: [Row]
    /// A note under the table (weights incomplete), or empty.
    public var note: String
    /// "… and %d more".
    var moreRows: String

    /// Height of one row on paper, millimetres.
    public static let rowHeight = 5.0

    /// The rows that fit in `height` millimetres (the header included): the first rows, then a
    /// "… and N more" row when some don't fit, and always the total. `hidden` counts the rows left out.
    public func rows(fitting height: Double) -> (rows: [Row], hidden: Int) {
        let capacity = Int((height - (note.isEmpty ? 0 : Self.rowHeight)) / Self.rowHeight) - 1   // less the header
        guard capacity < rows.count else { return (rows, 0) }
        guard capacity >= 2, let total = rows.last else { return (Array(rows.suffix(max(capacity, 0))), rows.count - max(capacity, 0)) }
        let shown = capacity - 2
        let hidden = rows.count - 1 - shown
        let more = Row(quantity: "", item: String(format: moreRows, hidden), brand: "", weight: "")
        return (Array(rows.prefix(shown)) + [more, total], hidden)
    }

    public init(document: StageDocument, catalog: ProductCatalog, strings: SheetStrings) {
        let list = EquipmentList(document: document, catalog: catalog)
        func kg(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
        var rows: [Row] = []
        for p in list.products {
            rows.append(Row(quantity: "\(p.counts.quantity)", item: p.product.model, brand: p.product.brand, weight: kg(p.totalWeight)))
        }
        for f in list.fixtureTypes where f.source != .catalog {
            rows.append(Row(quantity: "\(f.counts.quantity)", item: f.typeName + (f.modeName.map { " (\($0))" } ?? ""),
                            brand: f.manufacturer, weight: ""))
        }
        for t in list.truss where t.product == nil {
            let length = t.length.map { String(format: " %.2f m", $0) } ?? ""
            rows.append(Row(quantity: "\(t.counts.quantity)", item: t.typeName + length, brand: "", weight: ""))
        }
        for d in list.deckPieces {
            rows.append(Row(quantity: "\(d.count)", item: d.sizeLabel, brand: d.system, weight: ""))
        }
        rows.append(Row(quantity: "\(list.totals.counts.quantity)", item: strings.equipmentTotal, brand: "",
                        weight: kg(list.totals.totalWeight > 0 ? list.totals.totalWeight : nil), isTotal: true))
        self.headers = [strings.equipmentQuantity, strings.equipmentItem, strings.equipmentBrand, strings.equipmentWeight]
        self.rows = rows
        self.note = list.weightsAreEstimates ? strings.weightEstimate : ""
        self.moreRows = strings.moreRows
    }
}
