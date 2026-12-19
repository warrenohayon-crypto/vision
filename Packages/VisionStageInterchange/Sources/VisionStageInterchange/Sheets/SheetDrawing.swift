import CoreGraphics
import CoreText
import Foundation
import ImageIO
import simd
import VisionStageCore

/// Draws a ``PreparedSheet`` into a Core Graphics context (D3-01): a PDF page, a printer page, or
/// the app's sheet editor. Everything is vector: strokes and fills from the plan display list,
/// text as real text (Core Text, so a PDF is searchable), the title block, scale bars and north
/// arrows.
///
/// Units: the context's user space is PDF points (1/72 in) with the origin at the sheet's
/// bottom-left corner and y up, as in a PDF page. Coordinates are computed in points here (not by
/// scaling the context), so a PDF's path coordinates measure the sheet directly: a 1 m line at
/// 1:50 is 20 mm = 56.69 pt long. A caller drawing into a flipped or zoomed context (a view)
/// sets its transform first.
public enum SheetDrawing {
    public struct Options: Sendable {
        /// Black lines and grey fills instead of the document's colours.
        public var monochrome: Bool
        /// Paper colour behind the sheet (nil: leave the context as it is, as a PDF page does).
        public var paper: CGColor?
        public init(monochrome: Bool = false, paper: CGColor? = nil) { self.monochrome = monochrome; self.paper = paper }
    }

    /// Points per millimetre.
    public static let pointsPerMillimetre = 72 / 25.4
    /// The thinnest pen, millimetres (display-list weight 0).
    public static let hairline = 0.13
    /// Weight of 3D object outlines without a weight of their own, millimetres.
    public static let objectOutline = 0.25

    /// The sheet's size in points.
    public static func pageSize(of sheet: Sheet) -> CGSize {
        let mm = sheet.paperSize
        return CGSize(width: mm.x * pointsPerMillimetre, height: mm.y * pointsPerMillimetre)
    }

    /// Draws the sheet.
    public static func draw(_ prepared: PreparedSheet, in ctx: CGContext, options: Options = Options()) {
        var d = Drawer(ctx: ctx, options: options, strings: prepared.strings)
        d.drawSheet(prepared)
    }
}

// MARK: - Drawer

struct Drawer {
    let ctx: CGContext
    let options: SheetDrawing.Options
    let strings: SheetStrings
    let k = SheetDrawing.pointsPerMillimetre

    init(ctx: CGContext, options: SheetDrawing.Options, strings: SheetStrings) {
        self.ctx = ctx; self.options = options; self.strings = strings
    }

    func pt(_ mm: SIMD2<Double>) -> CGPoint { CGPoint(x: mm.x * k, y: mm.y * k) }
    func rect(_ origin: SIMD2<Double>, _ size: SIMD2<Double>) -> CGRect {
        CGRect(x: origin.x * k, y: origin.y * k, width: size.x * k, height: size.y * k)
    }

    static let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    static let grey = CGColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1)
    static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

    /// A document colour made readable on white paper: near-white pens (meant for a dark screen)
    /// become dark grey; monochrome turns strokes black and fills grey.
    func paperColor(_ c: StageColor, fill: Bool) -> CGColor {
        if options.monochrome {
            return fill ? CGColor(red: 0, green: 0, blue: 0, alpha: min(c.alpha, 0.15)) : CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        }
        var r = c.red, g = c.green, b = c.blue
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if luminance > 0.72 {
            let f = 0.25 / max(luminance, 1e-6)
            r *= f; g *= f; b *= f
        }
        return CGColor(red: r, green: g, blue: b, alpha: c.alpha)
    }

    mutating func drawSheet(_ prepared: PreparedSheet) {
        let sheet = prepared.sheet
        if let paper = options.paper {
            ctx.setFillColor(paper)
            ctx.fill(rect(.zero, sheet.paperSize))
        }
        for vp in prepared.viewports {
            if let list = vp.list { drawViewport(vp.viewport, list: list) }
            if let table = vp.table { drawTable(table, in: vp.viewport) }
        }
        // Frame around the drawing area.
        let area = sheet.drawingArea
        ctx.setStrokeColor(Self.black)
        ctx.setLineWidth(0.5 * k)
        ctx.stroke(rect(area.origin, area.size))
        if sheet.showsTitleBlock { drawTitleBlock(prepared.titleBlock, sheet: sheet) }
    }

    // MARK: Viewports

    mutating func drawViewport(_ vp: SheetViewport, list: PlanDisplayList) {
        let r = vp.paperRect
        ctx.saveGState()
        ctx.clip(to: rect(r.origin, r.size))
        drawList(list, viewport: vp)
        ctx.restoreGState()
        if vp.showsNorthArrow, vp.projection == .top { drawNorthArrow(at: r.origin + r.size - SIMD2(8, 8)) }
        drawViewportLabel(vp)
    }

    /// The list's items inside the crop, in list order (objects first, then 2D content).
    mutating func drawList(_ list: PlanDisplayList, viewport vp: SheetViewport) {
        guard !list.isEmpty else { return }
        let items = list.index.items(intersecting: vp.cropMin, vp.cropMax).sorted()
        let scale = vp.paperPerMetre * k
        let origin = list.origin
        func page(_ p: SIMD2<Float>) -> CGPoint {
            let q = vp.paperPoint(origin + SIMD2<Double>(p))
            return CGPoint(x: q.x * k, y: q.y * k)
        }
        // Consecutive strokes (fills) of one style go into one path.
        var strokeStyle = -1, strokeWidth = 0.0
        var fillStyle = -1
        var strokePath = CGMutablePath(), fillPath = CGMutablePath()
        func flushStroke() {
            guard strokeStyle >= 0, !strokePath.isEmpty else { strokePath = CGMutablePath(); return }
            ctx.setStrokeColor(paperColor(list.styles[strokeStyle].color, fill: false))
            ctx.setLineWidth(strokeWidth)
            ctx.addPath(strokePath)
            ctx.strokePath()
            strokePath = CGMutablePath()
        }
        func flushFill() {
            guard fillStyle >= 0, !fillPath.isEmpty else { fillPath = CGMutablePath(); return }
            ctx.setFillColor(paperColor(list.styles[fillStyle].color, fill: true))
            ctx.addPath(fillPath)
            ctx.fillPath()
            fillPath = CGMutablePath()
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        var textItems: [Int] = []
        for i in items {
            let item = list.items[i]
            guard !item.isRemoved else { continue }
            // Fills first (below this item's strokes).
            var f = item.fills.lowerBound
            if !item.fills.isEmpty { flushStroke() }
            while f + 2 < item.fills.upperBound {
                let a = list.fillVertices[f], b = list.fillVertices[f + 1], c = list.fillVertices[f + 2]
                f += 3
                guard a.p != b.p || b.p != c.p else { continue }
                let style = Int(a.style)
                if style != fillStyle { flushFill(); fillStyle = style }
                fillPath.move(to: page(a.p)); fillPath.addLine(to: page(b.p)); fillPath.addLine(to: page(c.p)); fillPath.closeSubpath()
            }
            flushFill()
            for s in item.segments {
                let seg = list.segments[s]
                guard seg.a != seg.b else { continue }
                let style = Int(seg.style)
                if style != strokeStyle {
                    flushStroke()
                    strokeStyle = style
                    let weight = list.styles[style].weight
                    let base = weight > 0 ? weight : (item.kind == .object ? SheetDrawing.objectOutline : SheetDrawing.hairline)
                    strokeWidth = base * vp.lineWeightScale * k
                }
                strokePath.move(to: page(seg.a))
                strokePath.addLine(to: page(seg.b))
            }
            if !item.texts.isEmpty { textItems.append(i) }
        }
        flushStroke()
        // Text on top of the linework.
        for i in textItems {
            for t in list.items[i].texts {
                let text = list.texts[t]
                guard !PlanDisplayList.isHole(text: text), text.item == i else { continue }
                let paper = vp.paperPoint(text.position)
                let color = list.styles.indices.contains(text.style) ? list.styles[text.style].color : .black
                drawText(text.string, at: CGPoint(x: paper.x * k, y: paper.y * k), capHeight: text.height * scale,
                         angle: text.angle, centered: text.centered, color: paperColor(color, fill: false))
            }
        }
    }

    mutating func drawViewportLabel(_ vp: SheetViewport) {
        let r = vp.paperRect
        let label = vp.label
        let baseline = r.origin.y - 6
        if !label.isEmpty {
            drawText(label, at: pt(SIMD2(r.origin.x, baseline)), capHeight: 2.5 * k, bold: true)
        }
        if vp.showsScaleBar, vp.content == .drawing {
            drawScaleBar(vp, rightEnd: r.origin.x + r.size.x, baseline: baseline)
        }
    }

    /// A bar of four alternating divisions with a round length (about a quarter of the viewport
    /// or less), right-aligned under the viewport.
    mutating func drawScaleBar(_ vp: SheetViewport, rightEnd: Double, baseline: Double) {
        let target = max(vp.paperSize.x / 4, 10) / vp.paperPerMetre // metres
        let candidates: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000]
        let length = candidates.last { $0 <= target } ?? candidates[0]
        let width = length * vp.paperPerMetre
        let height = 1.5
        let x0 = rightEnd - width - 8, y0 = baseline
        ctx.setLineWidth(0.18 * k)
        ctx.setStrokeColor(Self.black)
        for i in 0..<4 {
            let r = rect(SIMD2(x0 + width * Double(i) / 4, y0), SIMD2(width / 4, height))
            ctx.setFillColor(i % 2 == 0 ? Self.black : Self.white)
            ctx.fill(r)
            ctx.stroke(r)
        }
        func number(_ v: Double) -> String {
            v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
        }
        drawText("0", at: pt(SIMD2(x0, y0 + height + 1)), capHeight: 1.6 * k, centered: true)
        drawText(number(length / 2), at: pt(SIMD2(x0 + width / 2, y0 + height + 1)), capHeight: 1.6 * k, centered: true)
        drawText(number(length) + " " + strings.metres, at: pt(SIMD2(x0 + width, y0 + height + 1)), capHeight: 1.6 * k, centered: true)
    }

    mutating func drawNorthArrow(at centre: SIMD2<Double>) {
        let radius = 5.0
        let c = pt(centre)
        ctx.setStrokeColor(Self.black)
        ctx.setLineWidth(0.25 * k)
        ctx.strokeEllipse(in: CGRect(x: c.x - radius * k, y: c.y - radius * k, width: 2 * radius * k, height: 2 * radius * k))
        let arrow = CGMutablePath()
        arrow.move(to: pt(centre + SIMD2(0, radius * 0.8)))
        arrow.addLine(to: pt(centre + SIMD2(radius * 0.45, -radius * 0.6)))
        arrow.addLine(to: pt(centre + SIMD2(0, -radius * 0.25)))
        arrow.addLine(to: pt(centre + SIMD2(-radius * 0.45, -radius * 0.6)))
        arrow.closeSubpath()
        ctx.setFillColor(Self.black)
        ctx.addPath(arrow)
        ctx.fillPath()
        drawText(strings.north, at: pt(centre + SIMD2(0, radius + 1.2)), capHeight: 2 * k, centered: true, bold: true)
    }

    // MARK: Equipment table

    mutating func drawTable(_ table: EquipmentTable, in vp: SheetViewport) {
        let r = vp.paperRect
        let rowHeight = 5.0, capHeight = 2.0
        let widths: [Double] = [0.12, 0.48, 0.24, 0.16].map { $0 * r.size.x }
        let maxRows = max(Int((r.size.y - (table.note.isEmpty ? 0 : rowHeight)) / rowHeight) - 1, 0)
        let rows = Array(table.rows.prefix(maxRows))
        var y = r.origin.y + r.size.y
        ctx.setStrokeColor(Self.black)
        func line(_ cells: [String], bold: Bool) {
            y -= rowHeight
            var x = r.origin.x
            for (i, cell) in cells.enumerated() {
                let right = i == 0 || i == 3
                let tx = right ? x + widths[i] - 1.5 : x + 1.5
                drawText(cell, at: pt(SIMD2(tx, y + (rowHeight - capHeight) / 2)), capHeight: capHeight * k, bold: bold,
                         alignRight: right, maxWidth: (widths[i] - 3) * k)
                x += widths[i]
            }
            ctx.setLineWidth(0.13 * k)
            ctx.move(to: pt(SIMD2(r.origin.x, y))); ctx.addLine(to: pt(SIMD2(r.origin.x + r.size.x, y))); ctx.strokePath()
        }
        line(table.headers, bold: true)
        for row in rows { line([row.quantity, row.item, row.brand, row.weight], bold: row.isTotal) }
        // Frame and column lines over the rows drawn.
        let top = r.origin.y + r.size.y
        ctx.setLineWidth(0.25 * k)
        ctx.stroke(rect(SIMD2(r.origin.x, y), SIMD2(r.size.x, top - y)))
        var x = r.origin.x
        for w in widths.dropLast() {
            x += w
            ctx.move(to: pt(SIMD2(x, y))); ctx.addLine(to: pt(SIMD2(x, top))); ctx.strokePath()
        }
        if !table.note.isEmpty {
            drawText(table.note, at: pt(SIMD2(r.origin.x, y - rowHeight + 1.5)), capHeight: 1.6 * k, color: Self.grey,
                     maxWidth: r.size.x * k)
        }
        if !vp.name.isEmpty {
            drawText(vp.name, at: pt(SIMD2(r.origin.x, top + 2)), capHeight: 2.5 * k, bold: true)
        }
    }

    // MARK: Title block

    mutating func drawTitleBlock(_ block: ResolvedTitleBlock, sheet: Sheet) {
        let area = sheet.drawingArea
        let h = Sheet.titleBlockHeight
        let x0 = area.origin.x, y0 = area.origin.y, w = area.size.x
        ctx.setStrokeColor(Self.black)
        ctx.setLineWidth(0.5 * k)
        ctx.move(to: pt(SIMD2(x0, y0 + h))); ctx.addLine(to: pt(SIMD2(x0 + w, y0 + h))); ctx.strokePath()

        // Columns: logo | project / venue | drawn by / date | revision / scale | title / sheet number.
        let fractions: [Double] = block.logo == nil ? [0, 0.34, 0.2, 0.14, 0.32] : [0.12, 0.28, 0.18, 0.12, 0.30]
        var xs: [Double] = [x0]
        for f in fractions { xs.append(xs.last! + f * w) }
        ctx.setLineWidth(0.25 * k)
        for x in xs.dropFirst().dropLast() where x > x0 + 0.01 {
            ctx.move(to: pt(SIMD2(x, y0))); ctx.addLine(to: pt(SIMD2(x, y0 + h))); ctx.strokePath()
        }
        let mid = y0 + h / 2
        for c in 1...3 where xs[c + 1] - xs[c] > 0.01 {
            ctx.move(to: pt(SIMD2(xs[c], mid))); ctx.addLine(to: pt(SIMD2(xs[c + 1], mid))); ctx.strokePath()
        }

        if let logo = block.logo, fractions[0] > 0 {
            drawLogo(logo, in: CGRect(x: (xs[0] + 2) * k, y: (y0 + 2) * k, width: (xs[1] - xs[0] - 4) * k, height: (h - 4) * k))
        }
        func cell(_ column: Int, top: Bool, label: String, value: String, valueHeight: Double = 3.2) {
            let x = xs[column] + 2
            let cellTop = top ? y0 + h : mid
            drawText(label, at: pt(SIMD2(x, cellTop - 3.6)), capHeight: 1.5 * k, color: Self.grey)
            drawText(value, at: pt(SIMD2(x, cellTop - 4.4 - valueHeight - 3)), capHeight: valueHeight * k,
                     maxWidth: (xs[column + 1] - xs[column] - 4) * k)
        }
        cell(1, top: true, label: strings.project, value: block.project, valueHeight: 4)
        cell(1, top: false, label: strings.venue, value: block.venue)
        cell(2, top: true, label: strings.drawnBy, value: block.drawnBy)
        cell(2, top: false, label: strings.date, value: block.date)
        cell(3, top: true, label: strings.revision, value: block.revision)
        cell(3, top: false, label: strings.scale, value: strings.scaleText(block.scale))
        // Title (top) and a large sheet number (bottom right).
        let x4 = xs[4] + 2
        drawText(strings.title, at: pt(SIMD2(x4, y0 + h - 3.6)), capHeight: 1.5 * k, color: Self.grey)
        drawText(block.sheetTitle, at: pt(SIMD2(x4, y0 + h - 11)), capHeight: 4 * k, bold: true, maxWidth: (xs[5] - xs[4] - 4) * k)
        drawText(strings.sheet, at: pt(SIMD2(x4, mid - 3.6)), capHeight: 1.5 * k, color: Self.grey)
        drawText(block.sheetNumber, at: pt(SIMD2(xs[5] - 3, y0 + 3)), capHeight: 8 * k, bold: true, alignRight: true)
    }

    func drawLogo(_ data: Data, in box: CGRect) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else { return }
        let aspect = Double(image.width) / Double(image.height)
        var w = box.width, h = box.width / aspect
        if h > box.height { h = box.height; w = h * aspect }
        ctx.draw(image, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
    }

    // MARK: Text

    /// Draws one line of text (several for "\n") with its baseline start at `point` (or its
    /// baseline centre when `centered`, or its end when `alignRight`); `capHeight` in points.
    /// Text wider than `maxWidth` is squeezed horizontally to fit.
    func drawText(_ string: String, at point: CGPoint, capHeight: Double, angle: Double = 0, centered: Bool = false,
                  bold: Bool = false, alignRight: Bool = false, color: CGColor = Drawer.black, maxWidth: Double? = nil) {
        guard !string.isEmpty, capHeight > 0.05, capHeight.isFinite else { return }
        let name = (bold ? "Helvetica-Bold" : "Helvetica") as CFString
        let probe = CTFontCreateWithName(name, 100, nil)
        let ratio = max(CTFontGetCapHeight(probe) / 100, 0.5)
        let font = CTFontCreateWithName(name, capHeight / ratio, nil)
        let lines = string.split(separator: "\n", omittingEmptySubsequences: false)
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y)
        ctx.rotate(by: angle)
        ctx.textMatrix = .identity
        for (i, lineText) in lines.enumerated() where !lineText.isEmpty {
            let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
            let attributed = CFAttributedStringCreate(nil, String(lineText) as CFString, attributes as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attributed)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            var squeeze = 1.0
            if let maxWidth, width > maxWidth, width > 0 { squeeze = maxWidth / width }
            let drawn = width * squeeze
            let x = centered ? -drawn / 2 : (alignRight ? -drawn : 0)
            ctx.saveGState()
            ctx.translateBy(x: x, y: -Double(i) * capHeight * 1.4)
            ctx.scaleBy(x: squeeze, y: 1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}
