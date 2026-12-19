import Foundation
import simd

/// Why a sheet edit could not be built.
public enum SheetError: Error, Equatable, Sendable {
    case unknownSheet(SheetID)
    case unknownViewport(SheetViewportID)
    case duplicateSheet(SheetID)
    case duplicateViewport(SheetViewportID)
}

/// Undoable edits of the document's sheets (D3-01). Each builds a ``SetDocumentTablesCommand``
/// that replaces the whole sheet set, so undo restores it exactly, and consecutive edits with one
/// coalescing key (a viewport drag) merge into one undo step. The action names are English
/// defaults; the app passes its own localized names.
extension SetDocumentTablesCommand {
    /// Replaces the sheet set with `sheets`.
    public static func setSheets(_ sheets: SheetSet, actionName: String = "Edit Sheets") -> Self {
        Self(DocumentTablesEdit(sheets: sheets), actionName: actionName)
    }

    /// Edits the shared title-block fields.
    public static func editTitleBlock(in document: StageDocument, actionName: String = "Edit Title Block",
                                      _ body: (inout TitleBlockInfo) -> Void) -> Self {
        var set = document.sheetSet
        body(&set.titleBlock)
        if let logo = set.titleBlock.logo, logo.count > TitleBlockInfo.maxLogoBytes { set.titleBlock.logo = nil }
        return setSheets(set, actionName: actionName)
    }

    // MARK: Sheets

    /// Adds a sheet at `index` (default: last).
    public static func addSheet(_ sheet: Sheet, at index: Int? = nil, in document: StageDocument,
                                actionName: String = "Add Sheet") throws -> Self {
        var set = document.sheetSet
        guard set.sheet(sheet.id) == nil else { throw SheetError.duplicateSheet(sheet.id) }
        let i = min(max(index ?? set.sheets.count, 0), set.sheets.count)
        set.sheets.insert(sheet, at: i)
        return setSheets(set, actionName: actionName)
    }

    /// Edits a sheet in place (paper, title, revision, viewports …). Its ID is kept.
    public static func editSheet(_ id: SheetID, in document: StageDocument, actionName: String = "Edit Sheet",
                                 _ body: (inout Sheet) -> Void) throws -> Self {
        var set = document.sheetSet
        guard let i = set.sheets.firstIndex(where: { $0.id == id }) else { throw SheetError.unknownSheet(id) }
        body(&set.sheets[i])
        set.sheets[i].id = id
        return setSheets(set, actionName: actionName)
    }

    /// Moves a sheet to `index` in the list without it.
    public static func moveSheet(_ id: SheetID, to index: Int, in document: StageDocument,
                                 actionName: String = "Reorder Sheets") throws -> Self {
        var set = document.sheetSet
        guard let i = set.sheets.firstIndex(where: { $0.id == id }) else { throw SheetError.unknownSheet(id) }
        let item = set.sheets.remove(at: i)
        set.sheets.insert(item, at: min(max(index, 0), set.sheets.count))
        return setSheets(set, actionName: actionName)
    }

    public static func removeSheet(_ id: SheetID, in document: StageDocument,
                                   actionName: String = "Delete Sheet") throws -> Self {
        var set = document.sheetSet
        guard set.sheet(id) != nil else { throw SheetError.unknownSheet(id) }
        set.sheets.removeAll { $0.id == id }
        return setSheets(set, actionName: actionName)
    }

    // MARK: Viewports

    /// Adds a viewport to a sheet (on top of the others).
    public static func addViewport(_ viewport: SheetViewport, to sheetID: SheetID, in document: StageDocument,
                                   actionName: String = "Add Viewport") throws -> Self {
        guard let sheet = document.sheetSet.sheet(sheetID) else { throw SheetError.unknownSheet(sheetID) }
        guard sheet.viewport(viewport.id) == nil else { throw SheetError.duplicateViewport(viewport.id) }
        return try editSheet(sheetID, in: document, actionName: actionName) { $0.viewports.append(viewport) }
    }

    /// Edits a viewport in place (move, crop, scale, projection, visibility …). Its ID is kept.
    public static func editViewport(_ id: SheetViewportID, on sheetID: SheetID, in document: StageDocument,
                                    actionName: String = "Edit Viewport", _ body: (inout SheetViewport) -> Void) throws -> Self {
        guard let sheet = document.sheetSet.sheet(sheetID) else { throw SheetError.unknownSheet(sheetID) }
        guard let i = sheet.viewports.firstIndex(where: { $0.id == id }) else { throw SheetError.unknownViewport(id) }
        var viewport = sheet.viewports[i]
        body(&viewport)
        // Re-run the initializer's checks (positive scale, ordered crop).
        viewport = SheetViewport(id: id, name: viewport.name, content: viewport.content, projection: viewport.projection,
                                 scale: viewport.scale, cropMin: viewport.cropMin, cropMax: viewport.cropMax,
                                 paperCenter: viewport.paperCenter, visibility: viewport.visibility,
                                 lineWeightScale: viewport.lineWeightScale, showsScaleBar: viewport.showsScaleBar,
                                 showsNorthArrow: viewport.showsNorthArrow, tableSize: viewport.tableSize)
        return try editSheet(sheetID, in: document, actionName: actionName) { $0.viewports[i] = viewport }
    }

    public static func removeViewport(_ id: SheetViewportID, from sheetID: SheetID, in document: StageDocument,
                                      actionName: String = "Delete Viewport") throws -> Self {
        guard let sheet = document.sheetSet.sheet(sheetID) else { throw SheetError.unknownSheet(sheetID) }
        guard sheet.viewport(id) != nil else { throw SheetError.unknownViewport(id) }
        return try editSheet(sheetID, in: document, actionName: actionName) { $0.viewports.removeAll { $0.id == id } }
    }
}

// MARK: - Layout helpers

extension Sheet {
    /// A sheet with one drawing viewport showing `modelBounds` (page coordinates of `projection`,
    /// metres) at the smallest standard scale that fits the viewport area, centred in it. Without
    /// bounds the viewport shows 10 m around the origin.
    public static func fitting(modelBounds: (min: SIMD2<Double>, max: SIMD2<Double>)?, projection: PlanProjection = .top,
                               number: String = "", title: String = "", viewportName: String = "",
                               paper: PaperSize = .iso(.a3), orientation: PaperOrientation = .landscape) -> Sheet {
        var sheet = Sheet(number: number, title: title, paper: paper, orientation: orientation)
        sheet.viewports = [SheetViewport.fitting(modelBounds: modelBounds, projection: projection, name: viewportName,
                                                 in: sheet.viewportArea)]
        return sheet
    }
}

extension SheetViewport {
    /// A drawing viewport showing `modelBounds` (with a 5 % border) at the smallest standard scale
    /// that fits `area` (paper millimetres, less 12 mm for the label and scale bar), centred in it.
    public static func fitting(modelBounds: (min: SIMD2<Double>, max: SIMD2<Double>)?, projection: PlanProjection,
                               name: String = "", in area: (origin: SIMD2<Double>, size: SIMD2<Double>)) -> SheetViewport {
        let bounds = modelBounds ?? (SIMD2(-5, -5), SIMD2(5, 5))
        var size = simd_max(bounds.max - bounds.min, SIMD2(repeating: 1))
        size *= 1.1
        let room = simd_max(area.size - SIMD2(8, 20), SIMD2(repeating: 10))
        let scale = DrawingScale.fitting(size, in: room)
        // Use the whole room at that scale so the crop is generous.
        let crop = room * scale / 1000
        let center = (bounds.min + bounds.max) / 2
        let paperCenter = area.origin + SIMD2(area.size.x / 2, area.size.y / 2 + 6)
        return SheetViewport(name: name, projection: projection, scale: scale,
                             cropMin: center - crop / 2, cropMax: center + crop / 2, paperCenter: paperCenter,
                             showsNorthArrow: projection == .top)
    }
}
