//
//  PlanOverlayDrawing.swift
//  VisionStage
//
//  What the plan view draws with SwiftUI around the Metal strokes (card D2-01): the grid behind
//  them, and in front texts (culled to the view, and skipped when smaller than a few points),
//  object markers, the drafting preview, the snap glyph and the selected object's name. Also a
//  Canvas fallback for the strokes when Metal is unavailable.
//

#if !os(visionOS)
import SwiftUI
import VisionStageCore

/// The page → view mapping of the plan (PlanViewTransform with page coordinates).
struct PlanOverlay {
    let transform: PlanViewTransform
    let size: CGSize

    func view(_ p: SIMD2<Double>) -> CGPoint { transform.viewPoint(p, in: size) }

    /// The page box visible in the view.
    var visible: (min: SIMD2<Double>, max: SIMD2<Double>) {
        let lo = transform.modelPoint(CGPoint(x: 0, y: size.height), in: size)
        let hi = transform.modelPoint(CGPoint(x: size.width, y: 0), in: size)
        return (lo, hi)
    }

    static func color(_ c: StageColor) -> Color {
        let v = PlanColors.display(c)
        return Color(.sRGB, red: Double(v.x), green: Double(v.y), blue: Double(v.z), opacity: Double(v.w))
    }

    /// Grid spacing (metres) for this zoom: lines at least 8 points apart.
    static func gridStep(scale: Double) -> Double {
        for step in [0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 25, 50, 100] where step * scale >= 8 { return step }
        return 250
    }

    func drawGrid(in context: inout GraphicsContext, projection: PlanProjection) {
        let (lo, hi) = visible
        let step = Self.gridStep(scale: transform.scale)
        let major = step < 1 ? 1.0 : step * 5
        var minor = Path(), majorPath = Path()
        var x = (lo.x / step).rounded(.down) * step
        while x <= hi.x {
            let isMajor = abs(x / major - (x / major).rounded()) < 1e-6
            var p = isMajor ? majorPath : minor
            p.move(to: view([x, lo.y])); p.addLine(to: view([x, hi.y]))
            if isMajor { majorPath = p } else { minor = p }
            x += step
        }
        var y = (lo.y / step).rounded(.down) * step
        while y <= hi.y {
            let isMajor = abs(y / major - (y / major).rounded()) < 1e-6
            var p = isMajor ? majorPath : minor
            p.move(to: view([lo.x, y])); p.addLine(to: view([hi.x, y]))
            if isMajor { majorPath = p } else { minor = p }
            y += step
        }
        context.stroke(minor, with: .color(.white.opacity(0.05)), lineWidth: 1)
        context.stroke(majorPath, with: .color(.white.opacity(0.1)), lineWidth: 1)
        var axes = Path()
        axes.move(to: view([lo.x, 0])); axes.addLine(to: view([hi.x, 0]))
        axes.move(to: view([0, lo.y])); axes.addLine(to: view([0, hi.y]))
        // In elevations the horizontal axis is the floor.
        context.stroke(axes, with: .color(.white.opacity(projection == .top ? 0.25 : 0.35)), lineWidth: 1)
    }

    /// Texts and markers of the list, plus the selected node's label.
    func drawAnnotations(_ list: PlanDisplayList, in context: inout GraphicsContext, selected: Set<Int>,
                         dragged: Set<Int>, dragOffset: SIMD2<Double>, maxTexts: Int = 3000) {
        let (lo, hi) = visible
        var drawn = 0
        for (i, item) in list.items.enumerated() {
            if item.kind == .object, item.outline.count < 3, let p = item.outline.first {
                let c = view(p + (dragged.contains(i) ? dragOffset : .zero))
                let r: CGFloat = selected.contains(i) ? 6 : 4
                context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(selected.contains(i) ? .accentColor : Color(red: 0.55, green: 0.65, blue: 0.8)))
            }
        }
        for t in list.texts {
            guard drawn < maxTexts else { break }
            let offset = dragged.contains(t.item) ? dragOffset : .zero
            let p = t.position + offset
            let reach = t.height * Double(max(t.string.count, 1))
            guard p.x + reach >= lo.x, p.x - reach <= hi.x, p.y + reach >= lo.y, p.y - reach <= hi.y else { continue }
            let points = t.height * transform.scale
            guard points >= 3 else { continue }
            drawn += 1
            let fontSize = points / 0.72
            let style = list.styles.indices.contains(t.style) ? list.styles[t.style].color : .white
            let color = selected.contains(t.item) ? Color.accentColor : Self.color(style)
            var ctx = context
            let v = view(p)
            ctx.translateBy(x: v.x, y: v.y)
            ctx.rotate(by: .radians(-t.angle))
            let lines = t.string.split(separator: "\n", omittingEmptySubsequences: false).count
            let text = Text(t.string).font(.system(size: fontSize)).foregroundStyle(color)
            if t.centered {
                ctx.draw(text, at: CGPoint(x: 0, y: fontSize * 0.22), anchor: .bottom)
            } else if lines > 1 {
                ctx.draw(text, at: CGPoint(x: 0, y: -fontSize * 0.95), anchor: .topLeading)
            } else {
                ctx.draw(text, at: CGPoint(x: 0, y: fontSize * 0.22), anchor: .bottomLeading)
            }
        }
    }

    /// Strokes without Metal: the visible items' segments, at most `maxSegments`.
    func drawStrokesFallback(_ list: PlanDisplayList, in context: inout GraphicsContext, maxSegments: Int = 60_000) {
        let (lo, hi) = visible
        var byStyle: [Int: Path] = [:]
        var count = 0
        for i in list.index.items(intersecting: lo, hi) {
            for s in list.items[i].segments {
                guard count < maxSegments else { break }
                let (a, b) = list.segment(s)
                byStyle[Int(list.segments[s].style), default: Path()].move(to: view(a))
                byStyle[Int(list.segments[s].style)]!.addLine(to: view(b))
                count += 1
            }
        }
        for (style, path) in byStyle {
            let st = list.styles[style]
            context.stroke(path, with: .color(Self.color(st.color)), lineWidth: CGFloat(PlanColors.points(forWeight: st.weight)))
        }
    }

    /// The shape being drawn.
    func drawPreview(_ curves: [Curve2D], in context: inout GraphicsContext) {
        var path = Path()
        for curve in curves {
            let pts = curve.flattened(tolerance: 0.5 / max(transform.scale, 1e-6))
            guard let first = pts.first else { continue }
            path.move(to: view(first))
            for p in pts.dropFirst() { path.addLine(to: view(p)) }
        }
        context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [6, 3]))
    }

    /// A glyph showing what the cursor snapped to.
    func drawSnap(_ candidate: SnapCandidate, in context: inout GraphicsContext) {
        let c = view(SIMD2(candidate.point.x, candidate.point.y))
        let r: CGFloat = 6
        var path = Path()
        switch candidate.kind {
        case .endpoint:
            path.addRect(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        case .midpoint:
            path.move(to: CGPoint(x: c.x, y: c.y - r)); path.addLine(to: CGPoint(x: c.x + r, y: c.y + r * 0.8))
            path.addLine(to: CGPoint(x: c.x - r, y: c.y + r * 0.8)); path.closeSubpath()
        case .center:
            path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        case .intersection:
            path.move(to: CGPoint(x: c.x - r, y: c.y - r)); path.addLine(to: CGPoint(x: c.x + r, y: c.y + r))
            path.move(to: CGPoint(x: c.x + r, y: c.y - r)); path.addLine(to: CGPoint(x: c.x - r, y: c.y + r))
        default:
            path.move(to: CGPoint(x: c.x - r, y: c.y)); path.addLine(to: CGPoint(x: c.x + r, y: c.y))
            path.move(to: CGPoint(x: c.x, y: c.y - r)); path.addLine(to: CGPoint(x: c.x, y: c.y + r))
        }
        context.stroke(path, with: .color(.yellow), lineWidth: 1.5)
    }
}

extension SnapKind {
    var title: String {
        switch self {
        case .endpoint: String(localized: "Endpoint", comment: "Snap point kind.")
        case .intersection: String(localized: "Intersection", comment: "Snap point kind.")
        case .midpoint: String(localized: "Midpoint", comment: "Snap point kind.")
        case .center: String(localized: "Centre", comment: "Snap point kind.")
        case .alongLine: String(localized: "On Line", comment: "Snap point kind.")
        case .face: String(localized: "Face", comment: "Snap point kind.")
        case .grid: String(localized: "Grid", comment: "Snap point kind.")
        }
    }
}

extension PlanProjection {
    var title: String {
        switch self {
        case .top: String(localized: "Top", comment: "Plan view: seen from above.")
        case .front: String(localized: "Front", comment: "Elevation seen from the audience.")
        case .side: String(localized: "Side", comment: "Elevation seen from stage left.")
        }
    }
}
#endif
