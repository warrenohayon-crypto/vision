import Foundation
import simd

// Sheets and viewports (card D3-01): construction and pitch drawings laid out on paper, stored in
// the document (`StageDocument.sheets`) and plotted to PDF by the interchange package.
//
// - A **sheet** is one page: a paper size and orientation, margins, a title block and viewports.
//   Paper coordinates are millimetres from the sheet's bottom-left corner, x right, y up.
// - A **viewport** shows part of the model on the sheet: a projection (top, front or side, the
//   same ``PlanProjection`` the 2D views use), a scale (1:`scale`), and a crop rectangle in that
//   projection's page coordinates (metres). Its size on paper follows from the two: a crop 10 m
//   wide at 1:50 is 200 mm wide. Moving a viewport on the sheet moves ``SheetViewport/paperCenter``;
//   resizing it changes the crop (the scale stays); changing the scale keeps the crop.
// - The **title block** has fields shared by every sheet (``SheetSet/titleBlock``: project, venue,
//   date, drawn by, logo) and fields per sheet (number, title, revision). Empty shared fields fall
//   back to the document's event details when plotted.
//
// Encoding: ordered arrays (the user's order is the page order), so the JSON is deterministic.
// An empty set is stored as nil, so documents without sheets save byte for byte as before.

public enum SheetTag {}
public enum SheetViewportTag {}
public typealias SheetID = StageID<SheetTag>
public typealias SheetViewportID = StageID<SheetViewportTag>

/// Millimetres per PDF point (1/72 in).
public let millimetresPerPoint = 25.4 / 72

// MARK: - Paper

/// A paper size, portrait (width ≤ height), in millimetres.
public enum PaperSize: Sendable, Hashable, Codable {
    case iso(ISO)
    case ansi(ANSI)
    /// Any size; stored as given (the orientation is applied on top).
    case custom(width: Double, height: Double)

    public enum ISO: String, Sendable, Hashable, Codable, CaseIterable { case a0, a1, a2, a3, a4 }
    public enum ANSI: String, Sendable, Hashable, Codable, CaseIterable { case a, b, c, d, e }

    /// The standard sizes, for pickers: ISO A0–A4, then ANSI A–E.
    public static let standard: [PaperSize] = ISO.allCases.map(PaperSize.iso) + ANSI.allCases.map(PaperSize.ansi)

    /// Portrait width and height in millimetres.
    public var portraitSize: SIMD2<Double> {
        switch self {
        case .iso(let s):
            switch s {
            case .a0: SIMD2(841, 1189)
            case .a1: SIMD2(594, 841)
            case .a2: SIMD2(420, 594)
            case .a3: SIMD2(297, 420)
            case .a4: SIMD2(210, 297)
            }
        case .ansi(let s):
            switch s {
            case .a: SIMD2(215.9, 279.4)   // 8½ × 11 in (Letter)
            case .b: SIMD2(279.4, 431.8)   // 11 × 17 in (Tabloid)
            case .c: SIMD2(431.8, 558.8)   // 17 × 22 in
            case .d: SIMD2(558.8, 863.6)   // 22 × 34 in
            case .e: SIMD2(863.6, 1117.6)  // 34 × 44 in
            }
        case let .custom(w, h):
            SIMD2(Swift.min(w, h), Swift.max(w, h))
        }
    }

    /// "A3", "ANSI B", "Custom".
    public var name: String {
        switch self {
        case .iso(let s): s.rawValue.uppercased()
        case .ansi(let s): "ANSI " + s.rawValue.uppercased()
        case .custom: "Custom"
        }
    }

    // Encoded as {"type": "iso", "size": "a3"} / {"type": "custom", "width": …, "height": …}.
    private enum CodingKeys: String, CodingKey { case type, size, width, height }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "iso": self = .iso(try c.decode(ISO.self, forKey: .size))
        case "ansi": self = .ansi(try c.decode(ANSI.self, forKey: .size))
        default:
            self = .custom(width: try c.decode(Double.self, forKey: .width), height: try c.decode(Double.self, forKey: .height))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .iso(let s): try c.encode("iso", forKey: .type); try c.encode(s, forKey: .size)
        case .ansi(let s): try c.encode("ansi", forKey: .type); try c.encode(s, forKey: .size)
        case let .custom(w, h):
            try c.encode("custom", forKey: .type); try c.encode(w, forKey: .width); try c.encode(h, forKey: .height)
        }
    }
}

public enum PaperOrientation: String, Sendable, Hashable, Codable, CaseIterable { case portrait, landscape }

/// Margins in millimetres: the drawing area is the paper minus these.
public struct PaperMargins: Sendable, Hashable, Codable {
    public var top: Double, bottom: Double, left: Double, right: Double

    public init(top: Double = 10, bottom: Double = 10, left: Double = 10, right: Double = 10) {
        self.top = top; self.bottom = bottom; self.left = left; self.right = right
    }

    public init(all: Double) { self.init(top: all, bottom: all, left: all, right: all) }
}

// MARK: - Scale

/// Drawing scales offered by the editor (1:n). Any positive n is allowed.
public enum DrawingScale {
    public static let standard: [Double] = [20, 25, 50, 100, 200]

    /// "1:50" (whole numbers without decimals).
    public static func label(_ scale: Double) -> String {
        let rounded = scale.rounded()
        if abs(scale - rounded) < 1e-9 { return "1:\(Int(rounded))" }
        return "1:" + String(format: "%.2f", scale).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    /// The smallest standard scale (or a larger round one) at which `modelSize` metres fit in
    /// `paperSize` millimetres.
    public static func fitting(_ modelSize: SIMD2<Double>, in paperSize: SIMD2<Double>) -> Double {
        let needed = Swift.max(modelSize.x * 1000 / Swift.max(paperSize.x, 1), modelSize.y * 1000 / Swift.max(paperSize.y, 1))
        for s in standard + [250, 500, 1000, 2000, 5000] where s >= needed { return s }
        return (needed / 1000).rounded(.up) * 1000
    }
}

// MARK: - Viewports

/// One view of the model placed on a sheet; see the top of this file.
public struct SheetViewport: Sendable, Equatable, Codable, Identifiable {
    /// What a viewport shows.
    public enum Content: String, Sendable, Hashable, Codable, CaseIterable {
        /// The model through ``projection`` (outlines, curves, text, dimensions).
        case drawing
        /// The equipment list as a table (P1-01 data); scale and crop are ignored.
        case equipmentTable
    }

    public var id: SheetViewportID
    /// Shown under the viewport ("Top plan"); empty draws no label.
    public var name: String
    public var content: Content
    public var projection: PlanProjection
    /// 1:`scale` (50 = 1:50). Always positive.
    public var scale: Double
    /// The part of the model shown, in the projection's page coordinates (metres).
    public var cropMin: SIMD2<Double>
    public var cropMax: SIMD2<Double>
    /// The centre of the viewport on the sheet, millimetres from the bottom-left corner.
    public var paperCenter: SIMD2<Double>
    /// Layer and class visibility in this viewport only (node entries are ignored).
    public var visibility: VisibilityOverrides
    /// Multiplies every line weight (1 = as drawn).
    public var lineWeightScale: Double
    public var showsScaleBar: Bool
    /// Top views only.
    public var showsNorthArrow: Bool
    /// For ``Content/equipmentTable``: the table's size on paper, millimetres.
    public var tableSize: SIMD2<Double>

    public init(id: SheetViewportID = SheetViewportID(), name: String = "", content: Content = .drawing,
                projection: PlanProjection = .top, scale: Double = 50,
                cropMin: SIMD2<Double> = SIMD2(-5, -5), cropMax: SIMD2<Double> = SIMD2(5, 5),
                paperCenter: SIMD2<Double> = SIMD2(150, 150), visibility: VisibilityOverrides = .none,
                lineWeightScale: Double = 1, showsScaleBar: Bool = true, showsNorthArrow: Bool = true,
                tableSize: SIMD2<Double> = SIMD2(160, 120)) {
        self.id = id; self.name = name; self.content = content; self.projection = projection
        self.scale = scale > 0 && scale.isFinite ? scale : 50
        self.cropMin = simd_min(cropMin, cropMax); self.cropMax = simd_max(cropMin, cropMax)
        self.paperCenter = paperCenter
        self.visibility = VisibilityOverrides(layers: visibility.layers, classes: visibility.classes)
        self.lineWeightScale = lineWeightScale > 0 && lineWeightScale.isFinite ? lineWeightScale : 1
        self.showsScaleBar = showsScaleBar; self.showsNorthArrow = showsNorthArrow
        self.tableSize = tableSize
    }

    /// Millimetres on paper per model metre.
    public var paperPerMetre: Double { 1000 / scale }

    /// The crop's size in model metres.
    public var cropSize: SIMD2<Double> { cropMax - cropMin }
    public var cropCenter: SIMD2<Double> { (cropMin + cropMax) / 2 }

    /// The viewport's size on paper, millimetres.
    public var paperSize: SIMD2<Double> {
        content == .drawing ? cropSize * paperPerMetre : tableSize
    }

    /// The viewport's rectangle on paper (bottom-left corner and size), millimetres.
    public var paperRect: (origin: SIMD2<Double>, size: SIMD2<Double>) {
        let size = paperSize
        return (paperCenter - size / 2, size)
    }

    /// Paper millimetres of a page point of the projection (metres).
    @inline(__always)
    public func paperPoint(_ model: SIMD2<Double>) -> SIMD2<Double> {
        paperCenter + (model - cropCenter) * paperPerMetre
    }

    /// The page point (metres) under a paper point (millimetres).
    public func modelPoint(_ paper: SIMD2<Double>) -> SIMD2<Double> {
        cropCenter + (paper - paperCenter) / paperPerMetre
    }

    /// Sets the crop to `size` metres around its current centre (resizing on paper).
    public mutating func setCrop(center: SIMD2<Double>, size: SIMD2<Double>) {
        let half = simd_max(size, SIMD2(repeating: 0.01)) / 2
        cropMin = center - half; cropMax = center + half
    }

    /// The label drawn under the viewport: "Top plan — 1:50".
    public var label: String {
        guard content == .drawing else { return name }
        return name.isEmpty ? DrawingScale.label(scale) : "\(name) — \(DrawingScale.label(scale))"
    }

    // Decoding tolerates missing fields added later.
    private enum CodingKeys: String, CodingKey {
        case id, name, content, projection, scale, cropMin, cropMax, paperCenter, visibility
        case lineWeightScale, showsScaleBar, showsNorthArrow, tableSize
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(SheetViewportID.self, forKey: .id),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  content: try c.decodeIfPresent(Content.self, forKey: .content) ?? .drawing,
                  projection: try c.decodeIfPresent(PlanProjection.self, forKey: .projection) ?? .top,
                  scale: try c.decodeIfPresent(Double.self, forKey: .scale) ?? 50,
                  cropMin: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .cropMin) ?? SIMD2(-5, -5),
                  cropMax: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .cropMax) ?? SIMD2(5, 5),
                  paperCenter: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .paperCenter) ?? SIMD2(150, 150),
                  visibility: try c.decodeIfPresent(VisibilityOverrides.self, forKey: .visibility) ?? .none,
                  lineWeightScale: try c.decodeIfPresent(Double.self, forKey: .lineWeightScale) ?? 1,
                  showsScaleBar: try c.decodeIfPresent(Bool.self, forKey: .showsScaleBar) ?? true,
                  showsNorthArrow: try c.decodeIfPresent(Bool.self, forKey: .showsNorthArrow) ?? true,
                  tableSize: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .tableSize) ?? SIMD2(160, 120))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(content, forKey: .content)
        try c.encode(projection, forKey: .projection)
        try c.encode(scale, forKey: .scale)
        try c.encode(cropMin, forKey: .cropMin)
        try c.encode(cropMax, forKey: .cropMax)
        try c.encode(paperCenter, forKey: .paperCenter)
        if !visibility.isEmpty { try c.encode(visibility, forKey: .visibility) }
        try c.encode(lineWeightScale, forKey: .lineWeightScale)
        try c.encode(showsScaleBar, forKey: .showsScaleBar)
        try c.encode(showsNorthArrow, forKey: .showsNorthArrow)
        if content == .equipmentTable { try c.encode(tableSize, forKey: .tableSize) }
    }
}

// MARK: - Title block and sheets

/// Title-block fields shared by every sheet. Empty text falls back to the document (see
/// ``StageDocument/resolvedTitleBlock(for:)``).
public struct TitleBlockInfo: Sendable, Equatable, Codable {
    public var project: String
    public var venue: String
    /// Free text ("12 July 2027"); empty = the event date, or the plot date.
    public var date: String
    public var drawnBy: String
    /// PNG or JPEG bytes, at most ``maxLogoBytes``.
    public var logo: Data?

    public static let maxLogoBytes = 512 * 1024

    public init(project: String = "", venue: String = "", date: String = "", drawnBy: String = "", logo: Data? = nil) {
        self.project = project; self.venue = venue; self.date = date; self.drawnBy = drawnBy
        self.logo = logo.flatMap { $0.count <= Self.maxLogoBytes ? $0 : nil }
    }
}

/// One page; see the top of this file.
public struct Sheet: Sendable, Equatable, Codable, Identifiable {
    public var id: SheetID
    /// "A-101".
    public var number: String
    /// "Stage plan".
    public var title: String
    public var revision: String
    public var paper: PaperSize
    public var orientation: PaperOrientation
    public var margins: PaperMargins
    public var showsTitleBlock: Bool
    /// In drawing order (later on top).
    public var viewports: [SheetViewport]

    public init(id: SheetID = SheetID(), number: String = "", title: String = "", revision: String = "",
                paper: PaperSize = .iso(.a3), orientation: PaperOrientation = .landscape, margins: PaperMargins = PaperMargins(),
                showsTitleBlock: Bool = true, viewports: [SheetViewport] = []) {
        self.id = id; self.number = number; self.title = title; self.revision = revision
        self.paper = paper; self.orientation = orientation; self.margins = margins
        self.showsTitleBlock = showsTitleBlock; self.viewports = viewports
    }

    /// Paper width and height in millimetres, with the orientation applied.
    public var paperSize: SIMD2<Double> {
        let p = paper.portraitSize
        return orientation == .portrait ? p : SIMD2(p.y, p.x)
    }

    /// The drawing area inside the margins: bottom-left corner and size, millimetres.
    public var drawingArea: (origin: SIMD2<Double>, size: SIMD2<Double>) {
        let size = paperSize
        return (SIMD2(margins.left, margins.bottom),
                simd_max(SIMD2(size.x - margins.left - margins.right, size.y - margins.top - margins.bottom), .zero))
    }

    /// Height of the title block strip along the bottom of the drawing area, millimetres.
    public static let titleBlockHeight = 32.0

    /// The drawing area above the title block (where viewports normally go).
    public var viewportArea: (origin: SIMD2<Double>, size: SIMD2<Double>) {
        var area = drawingArea
        if showsTitleBlock {
            area.origin.y += Self.titleBlockHeight
            area.size.y = Swift.max(area.size.y - Self.titleBlockHeight, 0)
        }
        return area
    }

    public func viewport(_ id: SheetViewportID) -> SheetViewport? { viewports.first { $0.id == id } }

    /// The scale shown in the title block: the drawing viewports' common scale, "As shown" when
    /// they differ, empty without drawing viewports.
    public var scaleText: String {
        let scales = Set(viewports.filter { $0.content == .drawing }.map(\.scale))
        if scales.count == 1, let s = scales.first { return DrawingScale.label(s) }
        return scales.isEmpty ? "" : "As shown"
    }
}

/// The document's sheets, in page order, and the shared title-block fields.
public struct SheetSet: Sendable, Equatable, Codable {
    public var sheets: [Sheet]
    public var titleBlock: TitleBlockInfo

    public init(sheets: [Sheet] = [], titleBlock: TitleBlockInfo = TitleBlockInfo()) {
        self.sheets = sheets; self.titleBlock = titleBlock
    }

    /// No sheets and no title-block text: stored as nil.
    public var isEmpty: Bool { sheets.isEmpty && titleBlock == TitleBlockInfo() }

    public func sheet(_ id: SheetID) -> Sheet? { sheets.first { $0.id == id } }
}

// MARK: - Document queries

/// The title-block text of one sheet, with the document's fallbacks applied.
public struct ResolvedTitleBlock: Sendable, Equatable {
    public var project: String
    public var venue: String
    public var date: String
    public var drawnBy: String
    public var revision: String
    public var sheetNumber: String
    public var sheetTitle: String
    public var scale: String
    public var logo: Data?
}

extension StageDocument {
    /// The document's sheets (empty when it has none).
    public var sheetSet: SheetSet { sheets ?? SheetSet() }

    /// Foreign-data keys of the event details the app stores (F-08).
    public static let eventVenueKey = "visionstage.event.venue"
    public static let eventDateKey = "visionstage.event.date"

    /// `sheet`'s title block: empty shared fields take the document title, the event venue and
    /// the event date (`yyyy-MM-dd`); an empty sheet number takes its page number.
    public func resolvedTitleBlock(for sheet: Sheet) -> ResolvedTitleBlock {
        let shared = sheetSet.titleBlock
        func or(_ s: String, _ fallback: @autoclosure () -> String) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? fallback() : s
        }
        let eventDate = foreignData[Self.eventDateKey].map { String($0.prefix(10)) } ?? ""
        let index = sheetSet.sheets.firstIndex { $0.id == sheet.id }
        return ResolvedTitleBlock(project: or(shared.project, info.title),
                                  venue: or(shared.venue, foreignData[Self.eventVenueKey] ?? ""),
                                  date: or(shared.date, eventDate),
                                  drawnBy: shared.drawnBy, revision: sheet.revision,
                                  sheetNumber: or(sheet.number, index.map { String($0 + 1) } ?? ""),
                                  sheetTitle: sheet.title, scale: sheet.scaleText, logo: shared.logo)
    }

    /// A copy whose layer and class visibility follows `overrides` (for drawing one viewport).
    public func applyingVisibility(_ overrides: VisibilityOverrides) -> StageDocument {
        guard !overrides.layers.isEmpty || !overrides.classes.isEmpty else { return self }
        var copy = self
        for i in copy.layers.indices {
            if let shown = overrides.layers[copy.layers[i].id] { copy.layers[i].isVisible = shown }
        }
        if !overrides.classes.isEmpty {
            var classes = copy.classes
            for (id, shown) in overrides.classes {
                guard var cls = classes[id] else { continue }
                cls.isVisible = shown
                classes.upsert(cls)
            }
            copy.classes = classes
        }
        return copy
    }
}
