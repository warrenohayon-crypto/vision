import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

@Suite("DXF import: samples against ezdxf")
struct DXFSampleTests {
    /// LINE entities after block expansion, compared with ezdxf's `virtual_entities` (ends and
    /// layer). ezdxf keeps layer `0` on block content; we apply AutoCAD's layer-0 rule (content
    /// takes the insert's layer), so a truth layer of `0` accepts any layer.
    func checkFlatLines(_ result: ImportResult, truth: [String: Any], scale: Double) {
        let flat = FlatGeometry(result.fragment)
        let ours = flat.polylines.filter { $0.isLine && $0.nodeName == "Line" }
        let expected = truth["flat_lines"] as! [[String: Any]]
        #expect(ours.count == expected.count, "LINE count after expansion")
        let layerNames = Dictionary(uniqueKeysWithValues: result.fragment.layers.map { ($0.id, $0.name) })
        var unmatched = ours
        for line in expected {
            let a = (line["start"] as! [Any]).vector * scale, b = (line["end"] as! [Any]).vector * scale
            let layer = line["layer"] as! String
            let tol = 1e-6
            if let i = unmatched.firstIndex(where: { o in
                let p = o.points
                let ends = (simd_distance(p[0], a) < tol && simd_distance(p[1], b) < tol) || (simd_distance(p[0], b) < tol && simd_distance(p[1], a) < tol)
                return ends && (layer == "0" || o.layer.flatMap { layerNames[$0] }?.uppercased() == layer.uppercased())
            }) {
                unmatched.remove(at: i)
            } else {
                Issue.record("No imported line on \(layer) from \(a) to \(b)")
            }
        }
    }

    @Test func stageR2018MatchesEzdxf() throws {
        let result = try DXFFixtures.importFixture("stage_r2018.dxf")
        let truth = try DXFFixtures.truth("stage_r2018.dxf")
        let doc = result.fragment
        #expect(doc.validate().isEmpty)
        #expect(Set(doc.layers.map(\.name)) == Set(truth["layers"] as! [String]))
        #expect(Set(doc.symbols.values.map(\.name)) == Set(truth["blocks"] as! [String]))
        #expect(result.report.sourceSpace?.space.unit == .millimetre)
        #expect(result.report.sourceSpace?.unitOrigin == .file)
        // Every model-space entity is reported (types that also occur in blocks count those too).
        let msp = truth["msp"] as! [String: Int]
        for (type, count) in msp {
            let category = type == "POLYLINE" ? "entity.POLYFACE" : "entity.\(type)"
            let inBlocks = ["LINE": 4, "CIRCLE": 1, "INSERT": 1][type] ?? 0
            #expect(result.report.tally(category).converted == count + inBlocks, "\(type)")
        }
        #expect(result.report.totals.lost == 0)
        checkFlatLines(result, truth: truth, scale: 0.001)

        // R-02 checks: the rotated, scaled fixture line end, and the layer-0 rule.
        let flat = FlatGeometry(doc)
        let target = SIMD3(2282.67, 1941.77, 0) * 0.001
        #expect(flat.polylines.contains { $0.points.contains { simd_distance($0, target) < 1e-5 } })
        let lighting = doc.layers.first { $0.name == "LIGHTING" }!.id
        // 6 fixtures × (circle + 2 lines) on LIGHTING; the 4 nested fixtures in truss bays are on TRUSS.
        #expect(flat.polylines.filter { $0.layer == lighting }.count == 18)
        let truss = doc.layers.first { $0.name == "TRUSS" }!.id
        #expect(flat.polylines.filter { $0.layer == truss }.count == 20)
    }

    @Test func boundsMatchEzdxfExtents() throws {
        var result = try DXFFixtures.importFixture("stage_r2018.dxf")
        try ImportFinisher.finish(&result, options: ImportOptions())
        let truth = try DXFFixtures.truth("stage_r2018.dxf")
        let ext = truth["extents"] as! [[Any]]
        let b = try #require(result.report.bounds)
        #expect(simd_distance(b.min, ext[0].vector * 0.001) < 1e-3)
        #expect(simd_distance(b.max, ext[1].vector * 0.001) < 1e-3)
    }

    @Test func stageR12AssumesUnitsAndMatches() throws {
        let result = try DXFFixtures.importFixture("stage_r12.dxf")
        let truth = try DXFFixtures.truth("stage_r12.dxf")
        #expect(result.fragment.validate().isEmpty)
        #expect(result.report.sourceSpace?.unitOrigin == .assumed)
        #expect(result.report.warnings.contains { $0.text.contains("Units") })
        #expect(result.report.notes.contains { $0.text.contains("AC1009") })
        checkFlatLines(result, truth: truth, scale: 0.001)
        // R12 bulged POLYLINE (0.5 bulge) becomes an arc + straight run.
        let curves = result.fragment.nodes.values.compactMap { $0.kind.geometry?.curves?.curves }.flatMap { $0 }
        #expect(curves.contains { if case .arc = $0 { true } else { false } })
    }

    @Test(arguments: [("stage_r2018_binary.dxf", "stage_r2018.dxf"), ("stage_r12_binary.dxf", "stage_r12.dxf")])
    func binaryDXFEqualsASCII(binary: String, ascii: String) throws {
        let options = ImportOptions(formatSettings: [DXFImporter.sourceKeySetting: "same"])
        let b = try DXFImporter.importData(DXFFixtures.data(binary), fileName: "x.dxf", options: options)
        let a = try DXFImporter.importData(DXFFixtures.data(ascii), fileName: "x.dxf", options: options)
        #expect(b.report.notes.contains { $0.text.contains("binary") })
        #expect(b.fragment.nodeCount == a.fragment.nodeCount)
        #expect(b.fragment == a.fragment)
    }

    @Test func legacyCodePage() throws {
        let result = try DXFFixtures.importFixture("codepage_r2000.dxf")
        #expect(result.fragment.layers.contains { $0.name == "Bühne" })
        let texts = result.fragment.nodes.values.compactMap { n -> String? in if case .annotation(let a) = n.kind { a.text } else { nil } }
        #expect(texts == ["Bühne Größe"])
    }
}

@Suite("DXF import: entities against ezdxf")
struct DXFEntityTests {
    static let result: ImportResult = try! DXFFixtures.importFixture("entities_r2018.dxf")
    nonisolated(unsafe) static let truth: [String: Any] = try! DXFFixtures.truth("entities_r2018.dxf")

    var doc: StageDocument { Self.result.fragment }
    var report: ImportReport { Self.result.report }

    func node(handle: String) -> StageNode? {
        doc.nodes.values.first { $0.foreignData["dxf.handle"] == handle && doc.container(of: $0.id) == .scene }
    }

    @Test func fragmentIsValid() {
        #expect(doc.validate().isEmpty)
    }

    /// Every curve entity lies on ezdxf's path for it, and vice versa (both within 1.5 mm).
    @Test func curvesMatchEzdxfPaths() throws {
        let flat = FlatGeometry(doc)
        let paths = Self.truth["paths"] as! [String: [String: Any]]
        #expect(paths.count >= 20)
        for (handle, entry) in paths.sorted(by: { $0.key < $1.key }) {
            let type = entry["type"] as! String
            let oracle = (entry["points"] as! [[Any]]).map { $0.vector * 0.001 }
            let ours = flat.polylines.filter { $0.handle == handle }.map(\.points)
            guard !ours.isEmpty else { Issue.record("\(type) \(handle) was not imported"); continue }
            let tolerance = 0.0015
            let worstOracle = oracle.map { FlatGeometry.distance($0, to: ours) }.max() ?? 0
            #expect(worstOracle < tolerance, "\(type) \(handle): ezdxf point \(worstOracle * 1000) mm from ours")
            if entry["fit_only"] as? Bool == true { continue }
            let worstOurs = ours.flatMap { $0 }.map { FlatGeometry.distance($0, to: [oracle]) }.max() ?? 0
            // Hatch paths in ezdxf are one path per boundary; distance to the union is enough.
            #expect(worstOurs < tolerance, "\(type) \(handle): our point \(worstOurs * 1000) mm from ezdxf's path")
        }
    }

    @Test func blockExpansionMatchesEzdxf() {
        DXFSampleTests().checkFlatLines(Self.result, truth: Self.truth, scale: 0.001)
    }

    @Test func layersKeepFlagsAndColours() {
        let info = Self.truth["layer_info"] as! [String: [String: Any]]
        for layer in doc.layers {
            guard let t = info[layer.name] else { Issue.record("unexpected layer \(layer.name)"); continue }
            #expect(layer.isVisible == ((t["on"] as! Bool) && !(t["frozen"] as! Bool)), "\(layer.name)")
            #expect(layer.isLocked == (t["locked"] as! Bool), "\(layer.name)")
        }
        let tc = doc.layers.first { $0.name == "TRUECOLOUR" }!
        #expect(tc.color == DXFColourTable.stageColor(rgb: 0x0AC81E))
        #expect(doc.layers.first { $0.name == "CURVES" }!.color == DXFColourTable.stageColor(rgb: 0xFF0000))
    }

    @Test func textsMatch() throws {
        let texts = Self.truth["texts"] as! [String: [String: Any]]
        let world = doc.worldTransforms()
        for (handle, t) in texts {
            let n = try #require(node(handle: handle))
            guard case .annotation(let a) = n.kind else { Issue.record("\(handle) is not an annotation"); continue }
            #expect(abs(a.textHeight - (t["height"] as! Double) * 0.001) < 1e-12)
            let origin = world[n.id]!.translation
            #expect(simd_distance(origin, (t["insert"] as! [Any]).vector * 0.001) < 1e-9, "\(handle) position")
        }
        // Orientation: TEXT rotated 30°, MTEXT 45° (group 50 is degrees in practice).
        for (handle, degrees) in [("B6", 30.0), ("B8", 45.0)] {
            let n = try #require(node(handle: handle))
            let x = world[n.id]!.apply(toVector: SIMD3(1, 0, 0))
            #expect(simd_distance(simd_normalize(x), SIMD3(cos(degrees * .pi / 180), sin(degrees * .pi / 180), 0)) < 1e-9, "\(handle) rotation")
        }
        let annotations = doc.nodes.values.compactMap { n -> String? in if case .annotation(let a) = n.kind { a.text } else { nil } }
        #expect(annotations.contains("Bühne 12° ☀"))
        #expect(annotations.contains("Line one\nLine two/three red"))
    }

    @Test func meshesMatchTriangleCounts() {
        let flat = FlatGeometry(doc)
        let meshes = Self.truth["meshes"] as! [String: [String: Any]]
        for (handle, m) in meshes {
            #expect(flat.meshTriangles[handle] == m["triangles"] as? Int, "mesh \(handle)")
        }
        // Two 3DFACEs on MESHES with different colours: two batches; 1 + 2 triangles.
        let faces = doc.nodes.values.filter { $0.name.hasPrefix("3D faces") }
        #expect(faces.count == 2)
        #expect(faces.compactMap { $0.kind.geometry?.items.first }.compactMap { item -> Int? in
            if case .mesh(let r) = item.source { doc.meshes[r.meshID]?.triangleCount } else { nil }
        }.sorted() == [1, 2])
        // The true-colour face batch has its own material.
        #expect(doc.materials.values.contains { $0.baseColor == DXFColourTable.stageColor(rgb: 0xFF8000) })
    }

    @Test func insertsAttributesAndMinsert() throws {
        let inserts = Self.truth["inserts"] as! [String: [String: Any]]
        for (handle, info) in inserts {
            let n = try #require(node(handle: handle))
            for (tag, value) in info["attribs"] as! [String: String] {
                #expect(n.foreignData["dxf.attribute.\(tag)"] == value)
                // Visible attributes also appear as child annotations.
                #expect(n.childIDs.contains { id in
                    if case .annotation(let a)? = doc.node(id)?.kind { a.text == value } else { false }
                })
            }
        }
        let array = try #require(doc.nodes.values.first { $0.name == "INNER array" })
        #expect(array.childIDs.count == 6)
        // OUTER, INNER, and the arrow block the dimension uses.
        #expect(Set(doc.symbols.values.map(\.name)).isSuperset(of: ["OUTER", "INNER"]))
        #expect(report.tally("block").converted == doc.symbols.count)
        // OUTER has an ATTDEF, which is not drawn.
        let outer = try #require(doc.symbols.values.first { $0.name == "OUTER" })
        #expect(outer.rootNodeIDs.count == 2)
    }

    @Test func dimensionIsItsGeometry() throws {
        let dim = try #require(doc.nodes.values.first { $0.name == "Dimension" })
        #expect(dim.kind == .group)
        #expect(dim.childIDs.count >= 3)
        #expect(report.tally("entity.DIMENSION").approximated == 2)
        // Their lines (including the mirrored one) are checked against ezdxf in blockExpansionMatchesEzdxf.
        // Content on layer 0 takes the dimension's layer.
        let curves = doc.layers.first { $0.name == "CURVES" }!.id
        #expect(dim.childIDs.allSatisfy { doc.node($0)?.layerID != nil })
        #expect(dim.layerID == curves)
    }

    @Test func reportListsWhatWasSkipped() {
        #expect(report.tally("entity.POINT").lost == 1)   // a dimension's definition points are not reported
        #expect(report.tally("entity.XLINE").lost == 1)
        #expect(report.tally("paperSpace").lost >= 1)
        #expect(report.tally("entity.ELLIPSE").approximated == 2)
        #expect(report.tally("entity.HATCH").converted == 1)
        #expect(report.tally("entity.HATCH").lost == 0)
        #expect(report.tally("entity.HATCH").approximated == 1)
        #expect(report.tally("entity.SPLINE").converted == 4)
        #expect(report.tally("entity.SPLINE").approximated == 2)   // the rational and the non-planar one
        #expect(report.tally("entity.MESH").converted == 1)
        #expect(report.tally("entity.POLYGONMESH").converted == 1)
        // Non-planar 3D polyline: a group of segments.
        #expect(doc.nodes.values.contains { $0.name == "3D polyline" && $0.kind == .group && $0.childIDs.count == 3 })
    }

    @Test func solidHatchIsFilled() throws {
        let fills = doc.nodes.values.compactMap { $0.kind.geometry?.curves }.filter { $0.fillColor != nil }
        #expect(fills.count == 2)   // the solid hatch and the SOLID
    }
}

@Suite("DXF import: units, OCS and structure")
struct DXFUnitTests {
    func line(_ length: Double) -> String {
        DXFBuilder.record("LINE", [(5, "A1"), (8, "0"), (10, 0), (20, 0), (30, 0), (11, length), (21, 0), (31, 0)])
    }

    func lineLength(_ r: ImportResult) throws -> Double {
        let flat = FlatGeometry(r.fragment)
        let p = try #require(flat.polylines.first).points
        return simd_distance(p[0], p[1])
    }

    @Test(arguments: [(1, 0.254), (2, 3.048), (4, 0.01), (5, 0.1), (6, 10.0), (14, 1.0)])
    func insunits(code: Int, metres: Double) throws {
        let r = try DXFBuilder.importText(DXFBuilder.file(header: [("$INSUNITS", 70, "\(code)")], entities: line(10)))
        #expect(abs(try lineLength(r) - metres) < 1e-12)
        #expect(r.report.sourceSpace?.unitOrigin == .file)
    }

    @Test func unitlessFallsBackAndWarns() throws {
        let metric = try DXFBuilder.importText(DXFBuilder.file(header: [("$INSUNITS", 70, "0")], entities: line(1000)))
        #expect(metric.report.sourceSpace?.unitOrigin == .assumed)
        #expect(abs(try lineLength(metric) - 1) < 1e-12)
        let imperial = try DXFBuilder.importText(DXFBuilder.file(header: [("$MEASUREMENT", 70, "0")], entities: line(10)))
        #expect(imperial.report.sourceSpace?.space.unit == .inch)
        #expect(imperial.report.sourceSpace?.unitOrigin == .assumed)
        let overridden = try DXFBuilder.importText(DXFBuilder.file(header: [("$INSUNITS", 70, "4")], entities: line(10)),
                                                   options: ImportOptions(unitOverride: .metre))
        #expect(abs(try lineLength(overridden) - 10) < 1e-12)
        #expect(overridden.report.sourceSpace?.unitOrigin == .override)
    }

    @Test func ocsMirroredCircleAndArbitraryAxis() throws {
        // Extrusion (0,0,-1): OCS X is world −X, so OCS (10, 0, 5) is world (−10, 0, −5).
        let text = DXFBuilder.file(header: [("$INSUNITS", 70, "6")], entities:
            DXFBuilder.record("CIRCLE", [(5, "C1"), (8, "0"), (10, 10), (20, 0), (30, 5), (40, 2), (210, 0), (220, 0), (230, -1)]))
        let r = try DXFBuilder.importText(text)
        let n = try #require(r.fragment.nodes.values.first)
        let w = r.fragment.worldTransforms()[n.id]!
        guard case .circle(let c, let radius)? = n.kind.geometry?.curves?.curves.first else { Issue.record("not a circle"); return }
        #expect(simd_distance(w.apply(toPoint: SIMD3(c, 0)), SIMD3(-10, 0, -5)) < 1e-12)
        #expect(radius == 2)
        // Arbitrary axis algorithm, DXF reference example: N = (0,0,1) gives the identity.
        #expect(DXFGeometry.ocsBasis(SIMD3(0, 0, 1)) == matrix_identity_double3x3)
        let b = DXFGeometry.ocsBasis(SIMD3(1, 0, 0))
        #expect(simd_distance(b.columns.0, SIMD3(0, 1, 0)) < 1e-12)   // Wz × N
        #expect(simd_distance(b.columns.1, SIMD3(0, 0, 1)) < 1e-12)
    }

    @Test func bulgeArcGeometry() {
        // Bulge 1 from (0,0) to (2,0): a counter-clockwise semicircle centred at (1,0), below the chord.
        guard case let .arc(c, r, s, e) = DXFGeometry.arc(from: SIMD2(0, 0), to: SIMD2(2, 0), bulge: 1) else { Issue.record("no arc"); return }
        #expect(simd_distance(c, SIMD2(1, 0)) < 1e-12)
        #expect(abs(r - 1) < 1e-12)
        #expect(abs(abs(s) - 180) < 1e-9 && abs(e) < 1e-9)
    }

    @Test func blockBasePointNestingAndLayerZero() throws {
        let tables = DXFBuilder.layer("0") + DXFBuilder.layer("RIG", colour: 3)
        let blocks = DXFBuilder.record("BLOCK", [(2, "CHILD"), (70, 0), (10, 5), (20, 0), (30, 0)])
            + DXFBuilder.record("LINE", [(5, "10"), (8, "0"), (10, 5), (20, 0), (30, 0), (11, 6), (21, 0), (31, 0)])
            + DXFBuilder.record("ENDBLK", [])
            + DXFBuilder.record("BLOCK", [(2, "PARENT"), (70, 0), (10, 0), (20, 0), (30, 0)])
            + DXFBuilder.record("INSERT", [(5, "11"), (8, "0"), (2, "CHILD"), (10, 100), (20, 0), (30, 0)])
            + DXFBuilder.record("ENDBLK", [])
        let entities = DXFBuilder.record("INSERT", [(5, "20"), (8, "RIG"), (2, "PARENT"), (10, 0), (20, 50), (30, 0), (50, 90)])
        let r = try DXFBuilder.importText(DXFBuilder.file(header: [("$INSUNITS", 70, "6")], tables: tables, blocks: blocks, entities: entities))
        #expect(r.fragment.validate().isEmpty)
        #expect(r.fragment.symbols.count == 2)
        let flat = FlatGeometry(r.fragment)
        let l = try #require(flat.polylines.first)
        // CHILD's line runs from its base point (5,0) → (0,0) local, so at PARENT (100,0), rotated 90° at (0,50).
        #expect(simd_distance(l.points[0], SIMD3(0, 150, 0)) < 1e-9)
        #expect(simd_distance(l.points[1], SIMD3(0, 151, 0)) < 1e-9)
        #expect(l.layer == r.fragment.layers.first { $0.name == "RIG" }?.id)
        // In the symbol, layer-0 content has no layer of its own.
        let child = r.fragment.symbols.values.first { $0.name == "CHILD" }!
        #expect(r.fragment.node(child.rootNodeIDs[0])?.layerID == nil)
    }

    @Test func polyfaceAndPolygonMesh() throws {
        func vertex(_ x: Double, _ y: Double, _ z: Double, flags: Int) -> String {
            DXFBuilder.record("VERTEX", [(8, "0"), (10, x), (20, y), (30, z), (70, flags)])
        }
        func face(_ i: [Int]) -> String {
            DXFBuilder.record("VERTEX", [(8, "0"), (10, 0), (20, 0), (30, 0), (70, 128)] + i.enumerated().map { (71 + $0.offset, $0.element) })
        }
        let polyface = DXFBuilder.record("POLYLINE", [(5, "P1"), (8, "0"), (66, 1), (70, 64), (71, 4), (72, 2)])
            + vertex(0, 0, 0, flags: 192) + vertex(1, 0, 0, flags: 192) + vertex(1, 1, 0, flags: 192) + vertex(0, 1, 1, flags: 192)
            + face([1, 2, 3, -4]) + face([1, 2, 4]) + DXFBuilder.record("SEQEND", [])
        let grid = DXFBuilder.record("POLYLINE", [(5, "P2"), (8, "0"), (66, 1), (70, 16), (71, 2), (72, 3)])
            + (0..<6).map { vertex(Double($0 / 3), Double($0 % 3), 0, flags: 64) }.joined() + DXFBuilder.record("SEQEND", [])
        let r = try DXFBuilder.importText(DXFBuilder.file(entities: polyface + grid))
        let flat = FlatGeometry(r.fragment)
        #expect(flat.meshTriangles["P1"] == 3)
        #expect(flat.meshTriangles["P2"] == 4)
        #expect(r.fragment.validate().isEmpty)
    }
}

@Suite("DXF import: re-import and the registry")
struct DXFMergeTests {
    @Test func reimportIsIdempotentAndUpdatesInPlace() throws {
        let data = try DXFFixtures.data("stage_r2018.dxf")
        let first = try DXFImporter.importData(data, fileName: "stage.dxf")
        var doc = StageDocument()
        _ = try ImportMergeCommand(first, options: ImportOptions()).apply(to: &doc)
        #expect(doc.validate().isEmpty)
        let nodes = doc.nodeCount

        // Same file again: nothing to do.
        let again = try DXFImporter.importData(data, fileName: "stage.dxf")
        #expect(try ImportMergeCommand(again).plan(for: doc).isNoOp)

        // Change one LINE's end (handle-based ID): one node updated, nothing added.
        var text = String(decoding: data, as: UTF8.self)
        let range = try #require(text.range(of: "12000.0\n 21\n8000.0"))
        text.replaceSubrange(range, with: "11000.0\n 21\n8000.0")
        let changed = try DXFImporter.importData(Data(text.utf8), fileName: "stage.dxf")
        let plan = try ImportMergeCommand(changed).plan(for: doc)
        #expect(plan.summary.addedNodes.isEmpty)
        #expect(plan.summary.updatedNodes.count == 1)
        #expect(plan.summary.addedLayers.isEmpty)
        _ = try ImportMergeCommand(changed).apply(to: &doc)
        #expect(doc.nodeCount == nodes)
    }

    @Test func handlelessFilesStillReimportCleanly() throws {
        let entities = (0..<3).map { i in DXFBuilder.record("LINE", [(8, "0"), (10, i), (20, 0), (11, i), (21, 1)]) }.joined()
        let text = DXFBuilder.file(version: "AC1009", entities: entities)
        let first = try DXFBuilder.importText(text)
        #expect(first.report.warnings.contains { $0.text.contains("no handle") })
        var doc = StageDocument()
        _ = try ImportMergeCommand(first).apply(to: &doc)
        #expect(try ImportMergeCommand(try DXFBuilder.importText(text)).plan(for: doc).isNoOp)
    }

    @Test func registryDetectsAndFinishes() async throws {
        let registry = FormatRegistry(importers: [DXFImporter()])
        for name in ["stage_r2018.dxf", "stage_r2018_binary.dxf"] {
            let url = DXFFixtures.url(name)
            #expect(try registry.importFormat(for: url).id == "dxf")
            let result = try await registry.importFile(at: url)
            #expect(!result.report.notes.contains { $0.text.contains("inconsistent") })
            #expect(result.report.bounds != nil)
        }
    }

    @Test func sourceKeyChangesIDs() throws {
        let data = try DXFFixtures.data("stage_r2018.dxf")
        let a = try DXFImporter.importData(data, fileName: "a.dxf")
        let b = try DXFImporter.importData(data, fileName: "b.dxf")
        let c = try DXFImporter.importData(data, fileName: "b.dxf", options: ImportOptions(formatSettings: [DXFImporter.sourceKeySetting: "a.dxf"]))
        #expect(Set(a.fragment.nodes.ids).isDisjoint(with: Set(b.fragment.nodes.ids)))
        #expect(Set(a.fragment.nodes.ids) == Set(c.fragment.nodes.ids))
    }
}

@Suite("DXF import: damaged input")
struct DXFMalformedTests {
    @Test func emptyAndGarbageThrow() {
        #expect(throws: InterchangeError.self) { try DXFImporter.importData(Data(), fileName: "e.dxf") }
        #expect(throws: InterchangeError.self) { try DXFImporter.importData(Data("hello world\nthis is not dxf\n".utf8), fileName: "g.dxf") }
        #expect(throws: InterchangeError.self) { try DXFImporter.importData(Data((0..<500).map { UInt8($0 % 251) }), fileName: "b.dxf") }
    }

    @Test func truncatedFileImportsWhatItCanAndWarns() throws {
        let data = try DXFFixtures.data("stage_r2018.dxf")
        for cut in [data.count / 2, data.count * 3 / 4, data.count - 7] {
            let r = try DXFImporter.importData(data.prefix(cut), fileName: "cut.dxf")
            #expect(!r.report.warnings.isEmpty, "cut at \(cut)")
            #expect(r.fragment.validate().isEmpty, "cut at \(cut)")
        }
        let binary = try DXFFixtures.data("stage_r2018_binary.dxf")
        let r = try DXFImporter.importData(binary.prefix(binary.count / 2), fileName: "cut.dxf")
        #expect(r.report.warnings.contains { $0.text.contains("damaged") || $0.text.contains("EOF") })
    }

    @Test func damagedGroupCodeStopsWithAWarning() throws {
        let entities = DXFBuilder.record("LINE", [(5, "1"), (8, "0"), (10, 0), (20, 0), (11, 1), (21, 1)])
            + "garbage\nmore\n" + DXFBuilder.record("LINE", [(5, "2"), (8, "0"), (10, 0), (20, 0), (11, 2), (21, 2)])
        let r = try DXFBuilder.importText(DXFBuilder.file(entities: entities))
        #expect(r.fragment.nodeCount == 1)
        #expect(r.report.warnings.contains { $0.text.contains("garbage") })
    }

    @Test func badReferencesAreReportedNotFatal() throws {
        let blocks = DXFBuilder.record("BLOCK", [(2, "LOOP2"), (70, 0), (10, 0), (20, 0), (30, 0)])
            + DXFBuilder.record("LINE", [(5, "29"), (8, "0"), (10, 0), (20, 0), (11, 1), (21, 0)])
            + DXFBuilder.record("ENDBLK", [])
            + DXFBuilder.record("BLOCK", [(2, "LOOP"), (70, 0), (10, 0), (20, 0), (30, 0)])
            + DXFBuilder.record("LINE", [(5, "30"), (8, "0"), (10, 0), (20, 0), (11, 1), (21, 0)])
            + DXFBuilder.record("INSERT", [(5, "31"), (8, "0"), (2, "LOOP"), (10, 1), (20, 0)])
            + DXFBuilder.record("ENDBLK", [])
        let entities = DXFBuilder.record("INSERT", [(5, "40"), (8, "0"), (2, "LOOP"), (10, 0), (20, 0)])
            + DXFBuilder.record("INSERT", [(5, "41"), (8, "0"), (2, "MISSING"), (10, 0), (20, 0)])
            + DXFBuilder.record("LINE", [(5, "42"), (8, "0"), (10, "nan"), (20, "1e999"), (11, 1), (21, 1)])
            + DXFBuilder.record("LINE", [(5, "42"), (8, "0"), (10, 0), (20, 0), (11, 2), (21, 2)])   // duplicate handle
            + DXFBuilder.record("MESH", [(5, "43"), (8, "0"), (92, 1_000_000_000), (93, 5), (90, 3), (90, 0), (90, 1), (90, 2)])
            + DXFBuilder.record("LWPOLYLINE", [(5, "44"), (8, "0"), (90, 3), (20, 5), (42, 1)])
            + DXFBuilder.record("SPLINE", [(5, "45"), (8, "0"), (71, 3), (72, 99), (73, 2), (40, 0), (10, 1), (20, 1)])
            + DXFBuilder.record("3DSOLID", [(5, "46"), (8, "0"), (1, "acis")])
            + DXFBuilder.record("HATCH", [(5, "47"), (8, "0"), (70, 1), (91, 5), (92, 2), (93, 1000)])
            + DXFBuilder.record("INSERT", [(5, "48"), (8, "0"), (2, "LOOP2"), (10, 0), (20, 0), (41, 0), (66, 1)])
            + DXFBuilder.record("ATTRIB", [(5, "49"), (8, "0"), (10, 1), (20, 1), (40, 1), (1, "x"), (2, "TAG")])
            + DXFBuilder.record("SEQEND", [])
            + DXFBuilder.record("LINE", [(5, "50"), (8, "0"), (10, ""), (20, "  "), (11, 3), (21, 4)])   // blank values
        let r = try DXFBuilder.importText(DXFBuilder.file(blocks: blocks, entities: entities))
        #expect(r.fragment.validate().isEmpty)
        #expect(r.report.tally("entity.INSERT").lost == 2)   // recursion inside LOOP, and MISSING
        #expect(r.report.warnings.contains { $0.text.contains("repeat a handle") })
        #expect(r.report.tally("entity.3DSOLID").lost == 1)
        #expect(r.report.tally("entity.MESH").lost == 1)
        for node in r.fragment.nodes.values {
            #expect(node.transform.matrix.columns.0.x.isFinite && node.transform.matrix.columns.3.x.isFinite)
        }
        #expect(r.report.messages.contains { $0.text.contains("zero scale") })
        // A blank value reads as 0 instead of swallowing the next line.
        let blank = try #require(r.fragment.nodes.values.first { $0.foreignData["dxf.handle"] == "50" })
        guard case .line(let a, let b)? = blank.kind.geometry?.curves?.curves.first else { Issue.record("not a line"); return }
        #expect(a == .zero)
        #expect(b == SIMD2(3, 4) * 0.001)
    }
}

@Suite("DXF text decoding")
struct DXFTextTests {
    @Test func specialCodesAndEscapes() {
        #expect(DXFText.decodeSpecialCodes("45%%d %%c20 %%p1 100%%% %%169") == "45° ⌀20 ±1 100% ©")
        #expect(DXFText.decodeUnicodeEscapes("B\\U+00FChne \\U+2600") == "Bühne ☀")
        #expect(DXFText.plainMText("{\\fArial|b1;Bold}\\PNext\\~line \\Sa^b; \\\\ \\{x\\}") == "Bold\nNext\u{00A0}line a/b \\ {x}")
    }

    @Test func numberParsing() {
        func parse(_ s: String) -> Double {
            var bytes = Array(s.utf8) + [10, 0]
            return bytes.withUnsafeMutableBufferPointer { DXFTokens.parseDouble($0.baseAddress!, 0, s.utf8.count) }
        }
        for s in ["0", "1.5", "-2.25", "+3", " 12000.0", "1e-3", "6.02E23", "1187.9385241571817", "0.1", "-0.000123456789012345678901",
                  "123456789012345678901234", "4.9e-324", "1.7976931348623157e308"] {
            #expect(parse(s) == Double(s.trimmingCharacters(in: .whitespaces)), "\(s)")
        }
        #expect(parse("") == 0)
        #expect(parse("abc") == 0)
        #expect(parse("1,5") == 1)   // decimal commas are not DXF
    }

    @Test func tokenizerHandlesLineEndingsAndPadding() {
        for sep in ["\n", "\r\n", "\r"] {
            let text = ["  0", "SECTION", "  2", "ENTITIES", "  0", "LINE", "  8", "0", " 10", "1.5", " 11", "2", "  0", "ENDSEC", "  0", "EOF"].joined(separator: sep)
            let t = try! DXFTokens.tokenize(Data(text.utf8))
            #expect(t.pairs.count == 8)
            #expect(t.double(t.pairs[4]) == 1.5)
            #expect(t.stopReason == nil)
        }
    }
}

/// Timing only, no assertion on time; run with `DXF_PERF=1 swift test -c release --filter DXFPerformance`.
/// Each test prints import, finisher (includes `validate()`), a separate `validate()` and the merge
/// of the fragment into an empty document (`ImportMergeCommand`), then its undo and redo.
@Suite("DXF import: performance", .enabled(if: ProcessInfo.processInfo.environment["DXF_PERF"] != nil))
struct DXFPerformanceTests {
    static let header = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1032\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n"

    static func line(_ i: Int, handle h: inout Int) -> String {
        h += 1
        let x = Double(i % 500) * 100, y = Double(i / 500) * 100
        return "0\nLINE\n5\n\(String(h, radix: 16))\n8\nL\(i % 20)\n10\n\(x)\n20\n\(y)\n30\n0.0\n11\n\(x + 500)\n21\n\(y + 300)\n31\n0.0\n"
    }

    static func measure(_ label: String, _ data: Data) throws -> ImportResult {
        let start = Date()
        var result = try DXFImporter.importData(data, fileName: "perf.dxf")
        let imported = Date()
        try ImportFinisher.finish(&result, options: ImportOptions())
        let finished = Date()
        let issues = result.fragment.validate()
        let validated = Date()
        var document = StageDocument()
        let command = ImportMergeCommand(result, options: ImportOptions())
        let applied = try command.apply(to: &document)
        let merged = Date()
        #expect(document.nodeCount == result.fragment.nodeCount)
        _ = try applied.inverse.apply(to: &document)
        let undone = Date()
        #expect(document.nodeCount == 0)
        _ = try command.apply(to: &document)
        let redone = Date()
        #expect(document.nodeCount == result.fragment.nodeCount)
        print(String(format: "DXF perf (%@): %.1f MB, import %.3f s, finisher %.3f s, validate %.3f s, merge %.3f s, undo %.3f s, redo %.3f s, %d nodes, %d issues",
                     label, Double(data.count) / 1e6, imported.timeIntervalSince(start), finished.timeIntervalSince(imported),
                     validated.timeIntervalSince(finished), merged.timeIntervalSince(validated), undone.timeIntervalSince(merged),
                     redone.timeIntervalSince(undone), result.fragment.nodeCount, issues.count))
        return result
    }

    @Test func twoHundredThousandEntities() throws {
        var text = Self.header + "0\nSECTION\n2\nENTITIES\n"
        text.reserveCapacity(25_000_000)
        var h = 0x100
        for i in 0..<150_000 { text += Self.line(i, handle: &h) }
        for i in 0..<50_000 {
            h += 1
            let x = Double(i % 250) * 200, y = Double(i / 250) * 150
            text += "0\n3DFACE\n5\n\(String(h, radix: 16))\n8\nF\(i % 5)\n10\n\(x)\n20\n\(y)\n30\n0\n11\n\(x + 100)\n21\n\(y)\n31\n0\n12\n\(x + 100)\n22\n\(y + 100)\n32\n50\n13\n\(x)\n23\n\(y + 100)\n33\n50\n"
        }
        text += "0\nENDSEC\n0\nEOF\n"
        let result = try Self.measure("flat", Data(text.utf8))
        #expect(result.report.tally("entity.LINE").converted == 150_000)
        #expect(result.report.tally("entity.3DFACE").converted == 50_000)
    }

    /// 150,000 LINEs inside one named block, placed once: every line is inserted into one symbol.
    @Test func oneHugeBlock() throws {
        var text = Self.header + "0\nSECTION\n2\nBLOCKS\n0\nBLOCK\n5\nF0\n8\n0\n2\nBIG\n70\n0\n10\n0.0\n20\n0.0\n30\n0.0\n3\nBIG\n"
        text.reserveCapacity(20_000_000)
        var h = 0x100
        for i in 0..<150_000 { text += Self.line(i, handle: &h) }
        text += "0\nENDBLK\n5\nF1\n8\n0\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n0\nINSERT\n5\nF2\n8\n0\n2\nBIG\n10\n0.0\n20\n0.0\n30\n0.0\n0\nENDSEC\n0\nEOF\n"
        let result = try Self.measure("one block", Data(text.utf8))
        #expect(result.report.tally("entity.LINE").converted == 150_000)
        #expect(result.fragment.symbols.count == 1)
        #expect(result.fragment.symbols.values.first?.rootNodeIDs.count == 150_000)
    }

    /// 2,000 lines in block A, 2,000 INSERTs of A in block B, B placed once: every insert into B
    /// checks that it does not create a symbol cycle.
    @Test func nestedBlocks() throws {
        var text = Self.header + "0\nSECTION\n2\nBLOCKS\n0\nBLOCK\n5\nF0\n8\n0\n2\nA\n70\n0\n10\n0.0\n20\n0.0\n30\n0.0\n3\nA\n"
        var h = 0x100
        for i in 0..<2_000 { text += Self.line(i, handle: &h) }
        text += "0\nENDBLK\n5\nF1\n8\n0\n0\nBLOCK\n5\nF3\n8\n0\n2\nB\n70\n0\n10\n0.0\n20\n0.0\n30\n0.0\n3\nB\n"
        for i in 0..<2_000 {
            h += 1
            text += "0\nINSERT\n5\n\(String(h, radix: 16))\n8\n0\n2\nA\n10\n\(Double(i) * 1000)\n20\n0.0\n30\n0.0\n"
        }
        text += "0\nENDBLK\n5\nF4\n8\n0\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n0\nINSERT\n5\nF2\n8\n0\n2\nB\n10\n0.0\n20\n0.0\n30\n0.0\n0\nENDSEC\n0\nEOF\n"
        let result = try Self.measure("nested blocks", Data(text.utf8))
        #expect(result.fragment.symbols.count == 2)
    }
}
