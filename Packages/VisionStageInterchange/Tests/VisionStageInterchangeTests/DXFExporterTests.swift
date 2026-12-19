import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// Writes exported files to `$VISIONSTAGE_DXF_EXPORT_DIR` (when set) so `scripts/audit-dxf-export.py`
/// can audit them with ezdxf. The tests themselves never need Python.
enum DXFExportOutput {
    static let directory: URL? = ProcessInfo.processInfo.environment["VISIONSTAGE_DXF_EXPORT_DIR"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    static func save(_ data: Data, as name: String, expectations: [[String: Any]] = []) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(name))
        if !expectations.isEmpty, let json = try? JSONSerialization.data(withJSONObject: expectations, options: [.prettyPrinted, .sortedKeys]) {
            try? json.write(to: directory.appendingPathComponent(name + ".expect.json"))
        }
    }
}

enum DXFExportHelpers {
    static func export(_ doc: StageDocument, scope: ExportScope = .document, settings: [String: String] = [:],
                       includeHidden: Bool = false, name: String? = nil, expectations: [[String: Any]] = []) throws -> (Data, ExportReport) {
        let result = try DXFExporter.exportData(doc, scope: scope, options: ExportOptions(includeHidden: includeHidden, formatSettings: settings))
        if let name { DXFExportOutput.save(result.0, as: name, expectations: expectations) }
        return result
    }

    static func reimport(_ data: Data, name: String = "roundtrip.dxf") throws -> ImportResult {
        try DXFImporter.importData(data, fileName: name)
    }
}

@Suite("DXF export: demo rig and fixtures")
struct DXFExportSmokeTests {
    @Test func festivalDemoExports() throws {
        let doc = try SampleDocuments.festivalDemo()
        let (data, report) = try DXFExportHelpers.export(doc, name: "festival_demo_3d.dxf")
        #expect(!data.isEmpty)
        #expect(report.tally("entity.INSERT").converted == doc.sceneNodeIDs().count)
        let (planData, _) = try DXFExportHelpers.export(doc, settings: ["dxf.view": "plan"], name: "festival_demo_plan.dxf")
        #expect(!planData.isEmpty)
        let (mData, _) = try DXFExportHelpers.export(doc, settings: ["dxf.unit": "m", "dxf.classLayers": "true"], name: "festival_demo_m_classlayers.dxf")
        #expect(!mData.isEmpty)
    }

    @Test(arguments: ["stage_r2018.dxf", "entities_r2018.dxf", "stage_r12.dxf", "codepage_r2000.dxf"])
    func importedFixtureReExports(_ fixture: String) throws {
        let imported = try DXFFixtures.importFixture(fixture)
        let (data, _) = try DXFExportHelpers.export(imported.fragment, name: "reexport_" + fixture)
        let again = try DXFExportHelpers.reimport(data)
        #expect(again.fragment.layers.count >= imported.fragment.layers.count)
        let (planData, _) = try DXFExportHelpers.export(imported.fragment, settings: ["dxf.view": "plan"], name: "reexport_plan_" + fixture)
        #expect(!planData.isEmpty)
    }
}

// MARK: - Sample document

/// A document exercising every export path: tilted, flipped, vertical and mirrored planes; arcs,
/// circles, bulged chains, Béziers, fills and text in each; nested symbols with layer-0 content;
/// a mesh; catalog products and fixtures; hidden and locked layers.
enum DXFExportSample {
    static let frames: [(String, StageTransform)] = [
        ("flat", StageTransform(translation: SIMD3(1, 2, 0.5), rotationAboutZDegrees: 30)),
        ("tilted", StageTransform(translation: SIMD3(1, 2, 3), rotation: simd_quatd(angle: 37 * .pi / 180, axis: simd_normalize(SIMD3(1, 1, 0.3))))),
        ("flipped", StageTransform(translation: SIMD3(-2, 1, 1), rotation: simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) * simd_quatd(angle: 20 * .pi / 180, axis: SIMD3(0, 0, 1)))),
        ("vertical", StageTransform(translation: SIMD3(0, -3, 1), rotation: simd_quatd(angle: .pi / 2, axis: SIMD3(1, 0, 0)))),
        ("mirrored", StageTransform(translation: SIMD3(3, 0, 0.2), rotation: simd_quatd(angle: 25 * .pi / 180, axis: simd_normalize(SIMD3(0.2, 1, 0.5))),
                                    scale: SIMD3(1, -1, 1))),
    ]

    static let curveKinds: [(String, [Curve2D], Bool)] = [
        ("line", [.line(start: SIMD2(0.1, 0.2), end: SIMD2(1.3, -0.4))], false),
        ("arc", [.arc(center: SIMD2(0.3, 0.1), radius: 0.8, startAngle: 20, endAngle: 250)], false),
        ("circle", [.circle(center: SIMD2(0.5, 0.5), radius: 0.4)], false),
        ("chain", [.polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 0.5)], isClosed: false),
                   .arc(center: SIMD2(0.75, 0.5), radius: 0.25, startAngle: 0, endAngle: 180),
                   .line(start: SIMD2(0.5, 0.5), end: SIMD2(0, 0.5))], false),
        ("fill", [.polyline(points: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)], isClosed: true)], true),
        ("bezier", [.cubicBezier(points: [SIMD2(0, 0), SIMD2(0.3, 0.5), SIMD2(0.7, -0.5), SIMD2(1, 0),
                                          SIMD2(1.2, 0.3), SIMD2(1.5, 0.2), SIMD2(1.8, 0)], isClosed: false)], false),
    ]

    static let texts = ["Façade 12% — %%c", "Ligne 1\nLigne {2} \\x"]

    static func id(_ s: String) -> NodeID { DeterministicID.make("test", "dxf-export", s) }

    /// Node handles: 1000 + index (hex), so the ezdxf checks can find each entity.
    static func handle(_ i: Int) -> String { String(0x1000 + i, radix: 16, uppercase: true) }

    static func document() throws -> StageDocument {
        var doc = StageDocument()
        let stage = DesignLayer(id: DeterministicID.make("test", "layer", "stage"), name: "Scène", elevation: 0.25,
                                color: StageColor(red: 0.8, green: 0.1, blue: 0.05))
        let hidden = DesignLayer(id: DeterministicID.make("test", "layer", "hidden"), name: "Hidden", isVisible: false)
        let locked = DesignLayer(id: DeterministicID.make("test", "layer", "locked"), name: "Locked", isLocked: true,
                                 color: StageColor(red: 0, green: 0, blue: 1))
        let odd = DesignLayer(id: DeterministicID.make("test", "layer", "odd"), name: "Bad/Name")
        doc.layers = [stage, hidden, locked, odd]
        let red = StageMaterial(id: DeterministicID.make("test", "material", "red"), name: "Red", baseColor: StageColor(red: 1, green: 0, blue: 0))
        doc.materials.upsert(red)
        let lighting = StageClass(id: DeterministicID.make("test", "class", "light"), name: "Lumière")
        doc.classes.upsert(lighting)

        var n = 0
        func next() -> String { n += 1; return handle(n) }
        for (frameName, frame) in frames {
            for (kind, curves, fill) in curveKinds {
                let set = CurveSet(curves: curves, strokeColor: kind == "circle" ? StageColor(red: 0, green: 1, blue: 0) : nil,
                                   fillColor: fill ? StageColor(red: 0.2, green: 0.2, blue: 0.9) : nil)
                try doc.add(StageNode(id: id("\(frameName).\(kind)"), name: "\(frameName) \(kind)", kind: .geometry(FreeGeometry(curves: set)),
                                      transform: frame, layerID: stage.id, foreignData: ["dxf.handle": next()]))
            }
            for (i, text) in texts.enumerated() {
                try doc.add(StageNode(id: id("\(frameName).text\(i)"), name: "text", kind: .annotation(Annotation(text: text, textHeight: 0.15)),
                                      transform: frame * StageTransform(translation: SIMD3(0.2, -0.3, 0)), layerID: locked.id,
                                      foreignData: ["dxf.handle": next()]))
            }
        }

        // Symbols: Inner (layer-0 circle, a line on "Scène"), Outer (layer-0 rectangle + Inner + mesh).
        var inner = SymbolDefinition(id: DeterministicID.make("test", "symbol", "inner"), name: "Inner")
        inner.foreignData["dxf.handle"] = "2001"
        try doc.addSymbol(inner)
        try doc.insert(StageNode(id: id("inner.circle"), name: "c", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.circle(center: .zero, radius: 0.15)])))),
                       into: .symbol(inner.id))
        try doc.insert(StageNode(id: id("inner.line"), name: "l", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: SIMD2(-0.2, 0), end: SIMD2(0.2, 0))]))),
                                 layerID: stage.id), into: .symbol(inner.id))
        let mesh = cubeMesh()
        doc.meshes.upsert(mesh)
        let outer = SymbolDefinition(id: DeterministicID.make("test", "symbol", "outer"), name: "Outer")
        try doc.addSymbol(outer)
        try doc.insert(StageNode(id: id("outer.rect"), name: "r", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [
            .polyline(points: [SIMD2(-0.5, -0.25), SIMD2(0.5, -0.25), SIMD2(0.5, 0.25), SIMD2(-0.5, 0.25)], isClosed: true)])))),
                       into: .symbol(outer.id))
        try doc.insert(StageNode(id: id("outer.inner"), name: "Inner", kind: .symbolInstance(SymbolInstance(symbolID: inner.id)),
                                 transform: StageTransform(translation: SIMD3(0.3, 0, 0), rotationAboutZDegrees: 45)), into: .symbol(outer.id))
        try doc.insert(StageNode(id: id("outer.mesh"), name: "m", kind: .geometry(.mesh(MeshReference(meshID: mesh.id, materials: [red.id]))),
                                 transform: StageTransform(translation: SIMD3(0, 0, 0.1))), into: .symbol(outer.id))
        let placements: [(String, StageTransform)] = [
            ("flat", frames[0].1), ("flipped", frames[2].1), ("mirrored", frames[4].1),
            ("scaled", StageTransform(translation: SIMD3(-4, -4, 0), rotation: simd_quatd(angle: 0.4, axis: SIMD3(0, 0, 1)), scale: SIMD3(2, 2, 2))),
        ]
        for (name, t) in placements {
            try doc.add(StageNode(id: id("instance.\(name)"), name: "Outer \(name)", kind: .symbolInstance(SymbolInstance(symbolID: outer.id)),
                                  transform: t, layerID: odd.id, foreignData: ["dxf.handle": next()]))
        }
        // A free mesh in a tilted frame.
        try doc.add(StageNode(id: id("mesh"), name: "Cube", kind: .geometry(.mesh(MeshReference(meshID: mesh.id, materials: [red.id]))),
                              transform: frames[1].1, layerID: stage.id, foreignData: ["dxf.handle": next()]))
        // Products: a hanging fixture with a patch, a standing one, a deck with custom size.
        var spot = FixtureData(patch: DMXPatch(universe: 1, address: 101), catalogProductID: "robe-megapointe", fixtureID: "101", unitNumber: 3)
        spot.modeName = "Standard"
        try doc.add(StageNode(id: id("fixture.hung"), name: "Spot 1", kind: .fixture(spot), transform: StageTransform(translation: SIMD3(0, 5, 8)),
                              layerID: stage.id, classID: lighting.id, foreignData: ["dxf.handle": next()]))
        try doc.add(StageNode(id: id("fixture.floor"), name: "Spot 2", kind: .fixture(FixtureData(catalogProductID: "robe-megapointe")),
                              transform: StageTransform(translation: SIMD3(1, 5, 0), rotation: simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0))),
                              layerID: stage.id, classID: lighting.id))
        try doc.add(StageNode(id: id("deck"), name: "Deck", kind: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(4), "depth": .length(2), "height": .length(1)],
                                                                                               catalogProductID: "generique-scene-12-10-m-h150")),
                              transform: StageTransform(translation: SIMD3(0, 8, 0), rotationAboutZDegrees: 90), layerID: stage.id))
        // Hidden content: a node on a hidden layer and a hidden node.
        try doc.add(StageNode(id: id("hidden.layer"), name: "on hidden layer", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(1, 1))]))),
                              layerID: hidden.id))
        try doc.add(StageNode(id: id("hidden.node"), name: "hidden", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(1, 2))]))),
                              layerID: stage.id, isVisible: false))
        // A group with a child, to check that groups are flattened.
        let group = try doc.add(StageNode(id: id("group"), name: "Group", kind: .group, transform: StageTransform(translation: SIMD3(5, 5, 0), rotationAboutZDegrees: 10),
                                          layerID: stage.id))
        try doc.add(StageNode(id: id("group.child"), name: "child", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.arc(center: .zero, radius: 1, startAngle: 0, endAngle: 90)]))),
                              transform: StageTransform(translation: SIMD3(1, 0, 0)), layerID: stage.id), under: group)
        return doc
    }

    static func cubeMesh() -> StageMesh {
        let p: [SIMD3<Float>] = (0..<8).map { i in SIMD3(i & 1 == 0 ? -0.1 : 0.1, i & 2 == 0 ? -0.2 : 0.2, i & 4 == 0 ? 0 : 0.3) }
        let quads: [(UInt32, UInt32, UInt32, UInt32)] = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
        let indices = quads.flatMap { [$0.0, $0.1, $0.2, $0.0, $0.2, $0.3] }
        return StageMesh(id: DeterministicID.make("test", "mesh", "cube"), name: "Cube", positions: p, parts: [StageMesh.Part(indices: indices)])
    }
}

// MARK: - World geometry (independent of the exporter)

/// Every curve and text of a document's scene in world space, symbols expanded.
struct DXFWorld {
    struct Item {
        var curve: Curve2D
        var world: simd_double4x4
        var layer: String?
        var handle: String?
        var filled: Bool
    }
    struct Text {
        var text: String
        var world: simd_double4x4
        var handle: String?
    }

    var items: [Item] = []
    var texts: [Text] = []
    var meshVertices: [SIMD3<Double>] = []
    var instanceCount = 0

    init(_ doc: StageDocument, includeHidden: Bool = false) {
        let world = doc.worldTransforms()
        let visible = Set(doc.visibleSceneNodeIDs())
        for root in doc.sceneRootIDs {
            visit(root, doc, world[root]!.matrix, layer: nil, handle: nil, topLevel: true, visible: includeHidden ? nil : visible)
        }
    }

    private mutating func visit(_ id: NodeID, _ doc: StageDocument, _ w: simd_double4x4, layer: String?, handle: String?,
                                topLevel: Bool, visible: Set<NodeID>?) {
        guard let node = doc.node(id) else { return }
        if topLevel, let visible, !visible.contains(id) { return }
        let layerName = node.layerID.flatMap { doc.layer($0)?.name } ?? layer
        let h = topLevel ? node.foreignData["dxf.handle"] : handle
        switch node.kind {
        case .geometry(let g):
            for c in g.curves?.curves ?? [] {
                items.append(Item(curve: c, world: w, layer: layerName, handle: h, filled: g.curves?.fillColor != nil))
            }
            for item in g.items {
                if case .mesh(let ref) = item.source, let mesh = doc.meshes[ref.meshID] {
                    let t = w * item.transform.matrix
                    meshVertices += mesh.positions.map { (t * SIMD4(SIMD3<Double>($0), 1)).xyz }
                }
            }
        case .annotation(let a):
            // Visible block attributes come back as annotations; they are checked on their own.
            if node.foreignData["dxf.attributeTag"] == nil { texts.append(Text(text: a.text, world: w, handle: h)) }
        case .symbolInstance(let s):
            instanceCount += 1
            // Product blocks (VS_…) are boxes made by the exporter, not document geometry.
            if doc.symbol(s.symbolID)?.name.hasPrefix("VS_") == true { break }
            for root in doc.symbol(s.symbolID)?.rootNodeIDs ?? [] {
                if let r = doc.node(root) { visit(root, doc, w * r.transform.matrix, layer: layerName, handle: h, topLevel: false, visible: nil) }
            }
        default: break
        }
        for child in node.childIDs {
            if let c = doc.node(child) { visit(child, doc, w * c.transform.matrix, layer: layerName, handle: nil, topLevel: topLevel, visible: visible) }
        }
    }

    /// Points exactly on a curve (local plane coordinates).
    static func samples(_ curve: Curve2D) -> [SIMD2<Double>] {
        switch curve {
        case let .line(a, b): return (0...4).map { a + (b - a) * Double($0) / 4 }
        case let .circle(c, r): return (0..<16).map { i in let t = Double(i) / 16 * 2 * .pi; return c + r * SIMD2(cos(t), sin(t)) }
        case let .arc(c, r, s, e):
            var sweep = (e - s).truncatingRemainder(dividingBy: 360)
            if sweep <= 0 { sweep += 360 }
            return (0...16).map { i in let t = (s + sweep * Double(i) / 16) * .pi / 180; return c + r * SIMD2(cos(t), sin(t)) }
        case let .polyline(pts, closed):
            var out: [SIMD2<Double>] = []
            let n = closed ? pts.count : pts.count - 1
            for i in 0..<max(n, 0) { let a = pts[i], b = pts[(i + 1) % pts.count]; out += [a, (a + b) / 2] }
            if !closed, let last = pts.last { out.append(last) }
            return out
        case let .cubicBezier(pts, _):
            return bezier(pts, steps: 8)
        }
    }

    static func bezier(_ pts: [SIMD2<Double>], steps: Int) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = pts.isEmpty ? [] : [pts[0]]
        var i = 0
        while i + 3 < pts.count {
            for k in 1...steps {
                let t = Double(k) / Double(steps), u = 1 - t
                let a: SIMD2<Double> = pts[i] * (u * u * u) + pts[i + 1] * (3 * u * u * t)
                out.append(a + pts[i + 2] * (3 * u * t * t) + pts[i + 3] * (t * t * t))
            }
            i += 3
        }
        return out
    }

    /// World points on an item, in output units (×`k`).
    static func worldSamples(_ item: Item, k: Double = 1, plan: Bool = false) -> [SIMD3<Double>] {
        samples(item.curve).map { q in
            let p = (item.world * SIMD4(q.x, q.y, 0, 1)).xyz * k
            return plan ? SIMD3(p.x, p.y, 0) : p
        }
    }

    /// Distance (world) from a point to an item, exact for lines, arcs, circles and polylines.
    static func distance(_ p: SIMD3<Double>, to item: Item) -> Double {
        let inv = item.world.inverse
        let local = (inv * SIMD4(p, 1)).xyz
        let lin = simd_double3x3(columns: (item.world.columns.0.xyz, item.world.columns.1.xyz, item.world.columns.2.xyz))
        let scale = cbrt(abs(lin.determinant))
        let q = SIMD2(local.x, local.y)
        func seg(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = b - a, l = simd_length_squared(d)
            if l == 0 { return simd_distance(q, a) }
            let t = min(max(simd_dot(q - a, d) / l, 0), 1)
            return simd_distance(q, a + d * t)
        }
        var d2: Double
        switch item.curve {
        case let .line(a, b): d2 = seg(a, b)
        case let .circle(c, r): d2 = abs(simd_distance(q, c) - r)
        case let .arc(c, r, s, e):
            var sweep = (e - s).truncatingRemainder(dividingBy: 360)
            if sweep <= 0 { sweep += 360 }
            var a = atan2(q.y - c.y, q.x - c.x) * 180 / .pi - s
            a = a.truncatingRemainder(dividingBy: 360)
            if a < 0 { a += 360 }
            let ends = [s, s + sweep].map { c + r * SIMD2(cos($0 * .pi / 180), sin($0 * .pi / 180)) }
            d2 = a <= sweep + 1e-9 ? abs(simd_distance(q, c) - r) : min(simd_distance(q, ends[0]), simd_distance(q, ends[1]))
        case let .polyline(pts, closed):
            d2 = .infinity
            let n = closed ? pts.count : pts.count - 1
            for i in 0..<max(n, 0) { d2 = min(d2, seg(pts[i], pts[(i + 1) % pts.count])) }
        case let .cubicBezier(pts, _):
            let dense = bezier(pts, steps: 2048)
            d2 = .infinity
            for i in 0..<(dense.count - 1) { d2 = min(d2, seg(dense[i], dense[i + 1])) }
        }
        return sqrt(d2 * d2 + local.z * local.z) * scale
    }

    func distance(_ p: SIMD3<Double>) -> Double {
        items.reduce(Double.infinity) { min($0, Self.distance(p, to: $1)) }
    }
}

/// The (code, value) pairs of an ASCII DXF.
enum DXFPairs {
    static func parse(_ data: Data) -> [(Int, String)] {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        var out: [(Int, String)] = []
        var i = 0
        while i + 1 < lines.count {
            if let code = Int(lines[i].trimmingCharacters(in: .whitespaces)) { out.append((code, lines[i + 1])) }
            i += 2
        }
        return out
    }

    /// The pairs of the section `name`.
    static func section(_ pairs: [(Int, String)], _ name: String) -> ArraySlice<(Int, String)> {
        guard let start = pairs.indices.first(where: { pairs[$0] == (2, name) && $0 > 0 && pairs[$0 - 1] == (0, "SECTION") }),
              let end = pairs[start...].firstIndex(where: { $0 == (0, "ENDSEC") }) else { return [] }
        return pairs[start..<end]
    }

    static func headerValue(_ pairs: [(Int, String)], _ name: String) -> String? {
        guard let i = pairs.firstIndex(where: { $0 == (9, name) }), i + 1 < pairs.count else { return nil }
        return pairs[i + 1].1
    }
}

// MARK: - Round trip

@Suite("DXF export: round trip through DXFImporter")
struct DXFExportRoundTripTests {
    let doc: StageDocument
    let data: Data
    let report: ExportReport
    let back: StageDocument

    init() throws {
        doc = try DXFExportSample.document()
        (data, report) = try DXFExportHelpers.export(doc, name: "sample_3d.dxf", expectations: Self.expectations(doc, plan: false))
        back = try DXFExportHelpers.reimport(data).fragment
    }

    /// World-space checks for ezdxf (mm): points on each curve entity, text insertion points,
    /// INSERT matrices and polyface vertices, computed from the document's world transforms.
    static func expectations(_ doc: StageDocument, plan: Bool) -> [[String: Any]] {
        let world = DXFWorld(doc)
        let k = 1000.0
        var out: [[String: Any]] = []
        let horizontal: Set<String> = ["flat", "flipped"]
        let curveHandles = Set(doc.nodes.filter { $0.kind.geometry?.curves != nil }.compactMap { $0.foreignData["dxf.handle"] })
        for (i, item) in world.items.enumerated() {
            guard let h = item.handle, curveHandles.contains(h) else { continue }
            // Only the first item of a node has the node's handle (a chain is one entity).
            if i > 0, world.items[i - 1].handle == h { continue }
            if plan {
                let isLine: Bool = { if case .line = item.curve { true } else { false } }()
                let frame = doc.nodes.first { $0.foreignData["dxf.handle"] == h }?.name.components(separatedBy: " ").first ?? ""
                guard isLine || horizontal.contains(frame) else { continue }
            }
            let pts = world.items[i...].prefix { $0.handle == h }.flatMap { DXFWorld.worldSamples($0, k: k, plan: plan) }
            out.append(["handle": h, "kind": "points", "points": pts.map { [$0.x, $0.y, $0.z] }, "tol": 1e-6 * k])
        }
        for text in world.texts {
            guard let h = text.handle else { continue }
            let p = text.world.columns.3.xyz * k
            out.append(["handle": h, "kind": "insert", "point": [p.x, p.y, plan ? 0 : p.z], "tol": 1e-6 * k])
        }
        if !plan {
            for node in doc.nodes where node.kind.symbolInstance != nil && doc.isInScene(node.id) {
                guard let h = node.foreignData["dxf.handle"], var m = doc.worldTransform(of: node.id)?.matrix else { continue }
                m.columns.3 = SIMD4(m.columns.3.xyz * k, 1)
                out.append(["handle": h, "kind": "matrix", "matrix": StageTransform(m).columnMajorValues, "tol": 1e-6 * k])
            }
            if let mesh = doc.nodes.first(where: { $0.name == "Cube" }), let h = mesh.foreignData["dxf.handle"],
               let w = doc.worldTransform(of: mesh.id)?.matrix {
                let pts = DXFExportSample.cubeMesh().positions.map { (w * SIMD4(SIMD3<Double>($0), 1)).xyz * k }
                out.append(["handle": h, "kind": "vertices", "points": pts.map { [$0.x, $0.y, $0.z] }, "tol": 1e-5 * k])
            }
        }
        return out
    }

    @Test func layersKeepNamesFlagsAndColours() throws {
        let names = back.layers.map(\.name)
        #expect(names.contains("0"))
        for layer in doc.layers {
            let expectedName = layer.name == "Bad/Name" ? "Bad_Name" : layer.name
            let other = try #require(back.layer(named: expectedName), "layer \(expectedName)")
            #expect(other.isVisible == layer.isVisible, "\(layer.name) visibility")
            #expect(other.isLocked == layer.isLocked, "\(layer.name) lock")
            if let c = layer.color {
                let o = try #require(other.color)
                #expect(abs(o.red - c.red) < 0.01 && abs(o.green - c.green) < 0.01 && abs(o.blue - c.blue) < 0.01)
            } else {
                #expect(other.color == nil, "\(layer.name) has no colour")
            }
        }
        #expect(report.tally("layer").converted == doc.layers.count)
    }

    @Test func curvesKeepTheirWorldPositions() throws {
        let ours = DXFWorld(doc), theirs = DXFWorld(back)
        // Every point on every exported curve lies on an imported curve, and the other way round.
        var worst = 0.0
        for item in ours.items {
            for p in DXFWorld.worldSamples(item) { worst = max(worst, theirs.distance(p)) }
        }
        var worstBack = 0.0
        for item in theirs.items {
            for p in DXFWorld.worldSamples(item) { worstBack = max(worstBack, ours.distance(p)) }
        }
        #expect(worst < 1e-6, "export → import: \(worst) m")
        #expect(worstBack < 1e-6, "import → export: \(worstBack) m")
        // The product boxes add footprint-free polyface blocks only; no curves were invented.
        #expect(theirs.items.count >= ours.items.count)
    }

    @Test func nodeCountsAndKinds() {
        func sceneCount(_ d: StageDocument, _ tag: NodeKind.Tag, curvesOnly: Bool = false) -> Int {
            d.sceneNodeIDs().filter { id in
                guard let n = d.node(id), n.kind.tag == tag else { return false }
                return !curvesOnly || n.kind.geometry?.curves != nil
            }.count
        }
        // Visible curve nodes, one entity each (the chain is one LWPOLYLINE; the group is flattened).
        let curveNodes = sceneCount(doc, .geometry, curvesOnly: true) - 2   // two hidden ones are not written
        #expect(sceneCount(back, .geometry, curvesOnly: true) == curveNodes)
        let attributes = back.nodes.filter { $0.foreignData["dxf.attributeTag"] != nil }.count
        #expect(attributes == 5)   // Spot 1: name, fixture ID, patch; Spot 2 and the deck: name
        #expect(sceneCount(back, .annotation) - attributes == sceneCount(doc, .annotation))
        // Symbol instances: the four Outer instances plus the three products.
        #expect(sceneCount(back, .symbolInstance) == 4 + 3)
        #expect(Set(back.symbols.map(\.name)).isSuperset(of: ["Inner", "Outer"]))
        let outer = back.symbols.first { $0.name == "Outer" }!
        let innerID = back.symbols.first { $0.name == "Inner" }!.id
        #expect(outer.rootNodeIDs.contains { back.node($0)?.kind.symbolInstance?.symbolID == innerID })
        // Layer-0 content of the symbol stays layer-less (it takes the instance's layer).
        let inner = back.symbols.first { $0.name == "Inner" }!
        let layers = inner.rootNodeIDs.compactMap { back.node($0) }.map(\.layerID)
        #expect(layers.contains(nil) && layers.contains { $0 != nil })
    }

    @Test func textsKeepContentAndPlace() {
        let ours = DXFWorld(doc).texts, theirs = DXFWorld(back).texts
        #expect(ours.count == theirs.count)
        for t in ours {
            let match = theirs.first { $0.text == t.text && simd_distance($0.world.columns.3.xyz, t.world.columns.3.xyz) < 1e-6 }
            #expect(match != nil, "text “\(t.text)” at \(t.world.columns.3.xyz)")
            if let match {
                // Same plane: the text's normal is kept.
                let a = simd_normalize(simd_cross(t.world.columns.0.xyz, t.world.columns.1.xyz))
                let b = simd_normalize(simd_cross(match.world.columns.0.xyz, match.world.columns.1.xyz))
                #expect(simd_dot(a, b) > 1 - 1e-9, "text normal")
                let da = simd_normalize(t.world.columns.0.xyz), db = simd_normalize(match.world.columns.0.xyz)
                #expect(simd_dot(da, db) > 1 - 1e-9, "text direction")
            }
        }
    }

    @Test func meshesKeepVertices() {
        let ours = DXFWorld(doc).meshVertices, theirs = DXFWorld(back).meshVertices
        #expect(ours.count == theirs.count)
        for p in ours {
            #expect(theirs.contains { simd_distance($0, p) < 1e-6 }, "vertex \(p)")
        }
        let triangles = back.meshes.values.reduce(0) { $0 + $1.triangleCount }
        // The free cube, the cube in Outer, and the three product boxes (6 quads = 12 triangles each).
        #expect(triangles == 12 + 12 + 2 * 12)
    }

    @Test func productsBecomeBlocksWithAttributes() throws {
        let spot = try #require(back.nodes.first { $0.foreignData["dxf.attribute.NAME"] == "Spot 1" })
        #expect(spot.foreignData["dxf.attribute.PATCH"] == "1.101")
        #expect(spot.foreignData["dxf.attribute.FIXTURE_ID"] == "101")
        #expect(spot.foreignData["dxf.attribute.UNIT"] == "3")
        #expect(spot.foreignData["dxf.attribute.MODE"] == "Standard")
        #expect(spot.foreignData["dxf.attribute.PRODUCT"] == "robe-megapointe")
        let spot2 = try #require(back.nodes.first { $0.foreignData["dxf.attribute.NAME"] == "Spot 2" })
        // Both spots use one block (same product, same size).
        #expect(spot.kind.symbolInstance?.symbolID == spot2.kind.symbolInstance?.symbolID)
        #expect(back.symbol(spot.kind.symbolInstance!.symbolID)?.name.hasPrefix("VS_") == true)
        // The standing spot is turned 180° about X: its box sits above the floor.
        let deck = try #require(back.nodes.first { $0.foreignData["dxf.attribute.NAME"] == "Deck" })
        #expect(back.symbol(deck.kind.symbolInstance!.symbolID)!.id != spot.kind.symbolInstance!.symbolID)
        let w = try #require(back.worldTransform(of: spot2.id))
        #expect(simd_distance(w.translation, SIMD3(1, 5, 0.25)) < 1e-6)   // layer elevation 0.25 applied
        // Visible attributes come back as annotations under the instance; the name is one of them.
        #expect(back.children(of: spot.id).contains { if case .annotation(let a) = $0.kind { a.text == "Spot 1" } else { false } })
    }

    @Test func handlesAreKeptAndUnique() throws {
        let pairs = DXFPairs.parse(data)
        var handles: [String] = []
        for (i, p) in pairs.enumerated() where p.0 == 5 || p.0 == 105 {
            // 5 is a handle in entities, tables and objects (not inside $HANDSEED).
            if i > 0, pairs[i - 1] == (9, "$HANDSEED") { continue }
            handles.append(p.1)
        }
        #expect(Set(handles).count == handles.count, "duplicate handles")
        let seed = try #require(DXFPairs.headerValue(pairs, "$HANDSEED").flatMap { UInt64($0, radix: 16) })
        #expect(handles.compactMap { UInt64($0, radix: 16) }.allSatisfy { $0 < seed })
        // Every node handle from the document is on an entity, and the symbol's on its BLOCK.
        let entityHandles = Set(handles)
        for node in doc.nodes where doc.isEffectivelyVisible(node.id) {
            if let h = node.foreignData["dxf.handle"] { #expect(entityHandles.contains(h), "handle \(h) of \(node.name)") }
        }
        let imported = Dictionary(back.nodes.compactMap { n in n.foreignData["dxf.handle"].map { ($0, n) } }, uniquingKeysWith: { a, _ in a })
        #expect(imported["1001"]?.name == "Line")
        #expect(back.symbols.first { $0.name == "Inner" }?.foreignData["dxf.handle"] == "2001")
    }

    @Test func hiddenContentFollowsTheOption() throws {
        #expect(!back.nodes.contains { $0.name == "Line" && $0.isVisible == false })
        let (all, _) = try DXFExportHelpers.export(doc, includeHidden: true)
        let backAll = try DXFExportHelpers.reimport(all).fragment
        let invisible = backAll.nodes.filter { !$0.isVisible }
        #expect(invisible.count == 1, "the hidden node is written invisible")
        let layer = try #require(backAll.layer(named: "Hidden"))
        #expect(!layer.isVisible)
        #expect(backAll.nodeIDs(onLayer: layer.id).count == 1)
    }

    @Test func classesInXDataOrLayerNames() throws {
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("1001\nVISIONSTAGE\n1000\nid=\(DXFExportSample.id("fixture.hung").uuidString)\n1000\nclass=Lumière\n"))
        let (layered, _) = try DXFExportHelpers.export(doc, settings: ["dxf.classLayers": "true", "dxf.xdata": "false"], name: "sample_classlayers.dxf")
        let back2 = try DXFExportHelpers.reimport(layered).fragment
        #expect(back2.layer(named: "Scène-Lumière") != nil)
        #expect(!String(decoding: layered, as: UTF8.self).contains("VISIONSTAGE\n1000"))
    }

    @Test func reportListsWhatWasNotWritten() throws {
        var d = doc
        try d.add(StageNode(name: "Work light", kind: .lightSource(LightSource()), layerID: d.layers[0].id))
        try d.add(StageNode(name: "View", kind: .camera(CameraSettings()), layerID: d.layers[0].id))
        let (_, r) = try DXFExportHelpers.export(d)
        #expect(r.tally("node.lightSource").lost == 1)
        #expect(r.tally("node.camera").lost == 1)
        #expect(r.tally("entity.HATCH").converted == DXFExportSample.frames.count)
    }
}

// MARK: - Options

@Suite("DXF export: options")
struct DXFExportOptionTests {
    @Test func unitsScaleCoordinatesAndSetINSUNITS() throws {
        let doc = try DXFExportSample.document()
        for (unit, code) in [("mm", "4"), ("cm", "5"), ("m", "6"), ("in", "1"), ("ft", "2")] {
            let (data, _) = try DXFExportHelpers.export(doc, settings: ["dxf.unit": unit])
            let pairs = DXFPairs.parse(data)
            #expect(DXFPairs.headerValue(pairs, "$INSUNITS") == code)
            let back = try DXFExportHelpers.reimport(data).fragment
            let w = try #require(back.nodes.first { $0.foreignData["dxf.attribute.NAME"] == "Spot 1" }.flatMap { back.worldTransform(of: $0.id) })
            #expect(simd_distance(w.translation, SIMD3(0, 5, 8.25)) < 1e-9, "\(unit)")
        }
        // targetSpace's unit is used when no format setting is given.
        let result = try DXFExporter.exportData(doc, options: ExportOptions(targetSpace: SourceSpace(unit: .metre, upAxis: .z)))
        #expect(DXFPairs.headerValue(DXFPairs.parse(result.0), "$INSUNITS") == "6")
        #expect(throws: InterchangeError.self) { try DXFExportHelpers.export(doc, settings: ["dxf.unit": "parsec"]) }
    }

    @Test func extentsCoverTheDrawing() throws {
        let doc = try DXFExportSample.document()
        let (data, _) = try DXFExportHelpers.export(doc, settings: ["dxf.unit": "m"])
        let pairs = DXFPairs.parse(data)
        func point(_ name: String) -> SIMD3<Double> {
            let i = pairs.firstIndex { $0 == (9, name) }!
            return SIMD3(Double(pairs[i + 1].1)!, Double(pairs[i + 2].1)!, Double(pairs[i + 3].1)!)
        }
        let lo = point("$EXTMIN"), hi = point("$EXTMAX")
        let bounds = try #require(DocumentBounds.sceneBounds(of: try DXFExportHelpers.reimport(data).fragment))
        #expect(simd_reduce_max(simd_abs(lo - bounds.min)) < 0.5 && simd_reduce_max(simd_abs(hi - bounds.max)) < 0.5, "\(lo) \(hi) vs \(bounds)")
        #expect(lo.x < -3.9 && hi.z > 8)
    }

    @Test func selectionExportsOnlyTheSelectedNodes() throws {
        let doc = try DXFExportSample.document()
        let group = DXFExportSample.id("group")
        let spot = DXFExportSample.id("fixture.hung")
        let (data, _) = try DXFExportHelpers.export(doc, scope: .nodes([group, spot]), name: "sample_selection.dxf")
        let back = try DXFExportHelpers.reimport(data).fragment
        let world = DXFWorld(back)
        #expect(world.items.filter { if case .arc = $0.curve { true } else { false } }.count == 1)
        // The group's child keeps its world position (group transform and layer elevation applied).
        let arc = try #require(world.items.first { if case .arc = $0.curve { true } else { false } })
        let original = DXFWorld(doc).items.first { $0.handle == nil && { if case .arc(_, 1, 0, 90) = $0.curve { true } else { false } }($0) }!
        for p in DXFWorld.worldSamples(original) { #expect(DXFWorld.distance(p, to: arc) < 1e-6) }
        #expect(back.nodes.filter { $0.foreignData["dxf.attribute.NAME"] != nil }.count == 1)
        #expect(back.symbols.count == 1)
    }

    @Test func planViewProjectsEverythingFlat() throws {
        let doc = try DXFExportSample.document()
        let (data, report) = try DXFExportHelpers.export(doc, settings: ["dxf.view": "plan"], name: "sample_plan.dxf",
                                                         expectations: DXFExportRoundTripTests.expectations(doc, plan: true))
        let pairs = DXFPairs.parse(data)
        let entities = DXFPairs.section(pairs, "ENTITIES") + DXFPairs.section(pairs, "BLOCKS")
        // No Z coordinate other than 0, no extrusion other than +Z.
        for (code, value) in entities where [30, 31, 32, 33].contains(code) || code == 38 {
            #expect(Double(value) == 0, "code \(code) = \(value)")
        }
        for (i, p) in entities.enumerated() where p.0 == 230 { #expect(Double(p.1)! > 0, "extrusion at \(i)") }
        #expect(!entities.contains { $0 == (0, "POLYLINE") || $0 == (0, "3DFACE") }, "meshes become outlines in plan")
        let back = try DXFExportHelpers.reimport(data).fragment
        let world = DXFWorld(back)
        for item in world.items {
            for p in DXFWorld.worldSamples(item) { #expect(abs(p.z) < 1e-9) }
        }
        // Horizontal curves keep their exact shape (projected).
        let ours = DXFWorld(doc)
        for item in ours.items where item.handle.map({ h in doc.nodes.first { $0.foreignData["dxf.handle"] == h }?.name.hasPrefix("flat") ?? false }) == true {
            for p in DXFWorld.worldSamples(item, plan: true) { #expect(world.distance(p) < 1e-6, "\(p)") }
        }
        #expect(report.tally("mesh").approximated > 0)
        // Products are still blocks with attributes.
        #expect(back.nodes.contains { $0.foreignData["dxf.attribute.NAME"] == "Spot 2" })
    }

    @Test func threeDFaceOption() throws {
        let doc = try DXFExportSample.document()
        let (data, _) = try DXFExportHelpers.export(doc, settings: ["dxf.meshes": "3dface"], name: "sample_3dface.dxf")
        let pairs = DXFPairs.parse(data)
        #expect(pairs.filter { $0 == (0, "3DFACE") }.count == 24)   // the two cubes; product boxes stay polyfaces
        let back = try DXFExportHelpers.reimport(data).fragment
        #expect(DXFWorld(back).meshVertices.count >= 2 * 8)
    }

    @Test func largeMeshesAreSplit() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Venue")
        doc.layers = [layer]
        // A 200 × 200 grid: 40,000 vertices, 79,202 triangles.
        let n = 200
        var positions: [SIMD3<Float>] = []
        for j in 0..<n { for i in 0..<n { positions.append(SIMD3(Float(i) * 0.1, Float(j) * 0.1, Float((i * j) % 7) * 0.01)) } }
        var indices: [UInt32] = []
        for j in 0..<(n - 1) {
            for i in 0..<(n - 1) {
                let a = UInt32(j * n + i), b = a + 1, c = a + UInt32(n), d = c + 1
                indices += [a, b, d, a, d, c]
            }
        }
        let mesh = StageMesh(name: "Grid", positions: positions, parts: [StageMesh.Part(indices: indices)])
        doc.meshes.upsert(mesh)
        try doc.add(StageNode(name: "Grid", kind: .geometry(.mesh(MeshReference(meshID: mesh.id))), layerID: layer.id))
        let (data, report) = try DXFExportHelpers.export(doc, name: "large_mesh.dxf")
        let pairs = DXFPairs.parse(data)
        let polyfaces = pairs.filter { $0 == (0, "POLYLINE") }.count
        #expect(polyfaces >= 3)
        for (i, p) in pairs.enumerated() where p == (100, "AcDbPolyFaceMesh") {
            #expect(Int(pairs[i + 6].1)! <= 32767 && Int(pairs[i + 7].1)! <= 32767)
        }
        #expect(report.tally("mesh").approximated == 1)
        let back = try DXFExportHelpers.reimport(data).fragment
        #expect(back.meshes.values.reduce(0) { $0 + $1.triangleCount } == mesh.triangleCount)
    }

    @Test func duplicateAndInvalidHandlesGetNewOnes() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "L")
        doc.layers = [layer]
        for (i, h) in ["1A", "1a", "zz", "0", "FFFFF"].enumerated() {
            try doc.add(StageNode(name: "n\(i)", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(Double(i) + 1, 0))]))),
                                  layerID: layer.id, foreignData: ["dxf.handle": h]))
        }
        let (data, _) = try DXFExportHelpers.export(doc, name: "handles.dxf")
        let pairs = DXFPairs.parse(data)
        var handles: [String] = []
        for (i, p) in pairs.enumerated() where p.0 == 5 && !(i > 0 && pairs[i - 1] == (9, "$HANDSEED")) { handles.append(p.1) }
        #expect(Set(handles).count == handles.count)
        #expect(handles.contains("1A") && handles.contains("FFFFF"))
        #expect(DXFPairs.headerValue(pairs, "$HANDSEED") == "100000")
    }

    @Test func namesAndTextAreEscaped() throws {
        var doc = StageDocument()
        doc.layers = [DesignLayer(name: "a"), DesignLayer(name: "A"), DesignLayer(name: "x:y*z")]
        let texts = ["100%% sure %%d", "{brace}\\back\nslash", "tab\there", String(repeating: "long é ", count: 80) + "\nend"]
        for (i, t) in texts.enumerated() {
            try doc.add(StageNode(name: "t\(i)", kind: .annotation(Annotation(text: t, textHeight: 0.2)),
                                  transform: StageTransform(translation: SIMD3(0, Double(i), 0)), layerID: doc.layers[0].id))
        }
        let (data, report) = try DXFExportHelpers.export(doc, name: "escaping.dxf")
        let back = try DXFExportHelpers.reimport(data).fragment
        #expect(Set(back.layers.map(\.name)) == ["0", "a", "A_2", "x_y_z"])
        #expect(report.warnings.contains { $0.text.contains("A_2") })
        let got = DXFWorld(back).texts.map(\.text)
        #expect(got.contains("100%% sure %%d"))
        #expect(got.contains("{brace}\\back\nslash"))
        #expect(got.contains("tab here"))
        #expect(got.contains(texts[3]))
    }

    @Test func registeredExporterWritesAFile() async throws {
        var registry = FormatRegistry(importers: [DXFImporter()])
        registry.register(DXFExporter())
        #expect(registry.exportableFormats.map(\.id).contains("dxf"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("visionstage-dxf-\(UUID().uuidString).dxf")
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try await registry.exportFile(try SampleDocuments.festivalDemo(), to: url)
        #expect(report.formatID == "dxf")
        let result = try await registry.importFile(at: url)
        #expect(result.fragment.layers.map(\.name).contains("Stage"))
    }
}

// MARK: - Drafting (D2-01)

@Suite("DXF export: dimensions and line weights")
struct DXFExportDraftingTests {
    /// A 4 m wall line, a horizontal dimension attached to its ends, and a weighted circle.
    static func document() throws -> (StageDocument, wall: NodeID, dim: NodeID) {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Drafting")
        doc.layers = [layer]
        let wall = try doc.add(StageNode(name: "Wall", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(4, 0))]))),
                                         transform: StageTransform(translation: SIMD3(1, 2, 0)), layerID: layer.id))
        let d = LinearDimension(orientation: .horizontal, start: .zero, end: SIMD2(4, 0), offset: 1,
                                startAnchor: .init(nodeID: wall, curveIndex: 0, handle: .start),
                                endAnchor: .init(nodeID: wall, curveIndex: 0, handle: .end))
        let dim = try doc.add(StageNode(name: "Dim", kind: .annotation(Annotation(text: "4000 mm", textHeight: 0.2, dimension: d)),
                                        transform: StageTransform(translation: SIMD3(1, 2, 0)), layerID: layer.id))
        try doc.add(StageNode(name: "Circle", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [.circle(center: .zero, radius: 1)], lineWeight: 0.5))),
                              transform: StageTransform(translation: SIMD3(10, 0, 0)), layerID: layer.id))
        return (doc, wall, dim)
    }

    @Test func dimensionIsWrittenAsLinesAndCentredText() throws {
        var (doc, wall, _) = try Self.document()
        // Stretch the wall after dimensioning: the file shows the live value.
        try doc.updateNode(wall) { $0.kind = .geometry(FreeGeometry(curves: CurveSet(curves: [.line(start: .zero, end: SIMD2(5, 0))]))) }
        let (data, report) = try DXFExportHelpers.export(doc, settings: ["dxf.unit": "mm"], name: "dimensions.dxf")
        #expect(report.tally("node.dimension").converted == 1)
        let entities = DXFPairs.section(DXFPairs.parse(data), "ENTITIES")
        // Wall + dimension line, two extension lines, two ticks.
        #expect(entities.filter { $0 == (0, "LINE") }.count == 6)
        let texts = entities.filter { $0.0 == 1 }.map(\.1)
        #expect(texts == ["5000 mm"])
        #expect(entities.contains { $0 == (72, "1") })
        let back = try DXFExportHelpers.reimport(data).fragment
        let annotations = back.nodes.values.compactMap { n -> Annotation? in if case .annotation(let a) = n.kind { a } else { nil } }
        #expect(annotations.map(\.text) == ["5000 mm"])
        #expect(abs((annotations.first?.textHeight ?? 0) - 0.2) < 1e-9)
    }

    @Test func lineWeightsRoundTrip() throws {
        let (doc, _, _) = try Self.document()
        let (data, _) = try DXFExportHelpers.export(doc)
        let pairs = DXFPairs.section(DXFPairs.parse(data), "ENTITIES")
        #expect(pairs.filter { $0.0 == 370 }.map(\.1) == ["50"])
        let back = try DXFExportHelpers.reimport(data).fragment
        let weights = back.nodes.values.compactMap { $0.kind.geometry?.curves?.lineWeight }
        #expect(weights == [0.5])
        #expect(DXFLineWeight.nearest(0.33) == 35 && DXFLineWeight.nearest(nil) == nil && DXFLineWeight.nearest(0) == nil)
    }
}
