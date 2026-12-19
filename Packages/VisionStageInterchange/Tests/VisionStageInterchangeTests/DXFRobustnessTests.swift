import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

// FIX-A regressions for review-01 #1 and #2: damaged DXF files trapped the importer (Int(Double)
// on 1e19, `0..<n` on negative counts, m × n overflow), hung it (ellipse parameters of 1e17,
// counts of 2³¹, nested anonymous blocks and MINSERT arrays asking for billions of objects), or
// imported values that trapped the plan and the 3D view on every later open.
//
// `Tests/Fixtures/DXF/Repros` holds the review's fuzz finds: `t-*` / `x-*` hand-made, `f-*`
// mutations of the fixtures in `Tests/Fixtures/DXF`.

@Suite("DXF import: damaged files (review-01)", .timeLimit(.minutes(5)))
struct DXFRobustnessTests {
    static let reprosDirectory = DXFFixtures.directory.appendingPathComponent("Repros", isDirectory: true)

    static var reproNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: reprosDirectory.path)) ?? []).filter { $0.hasSuffix(".dxf") }.sorted()
    }

    /// Imports bytes and checks what every import must guarantee, whatever the input: nothing out of
    /// range in the fragment, a plan that builds, and a saved file that reads back without repairs.
    @discardableResult
    static func importAndCheck(_ data: Data, name: String, expansionLimit: Int = DXFConverterLimits.inline) throws -> ImportResult? {
        let result: ImportResult
        let options = ImportOptions(formatSettings: [DXFImporter.expansionLimitSetting: String(expansionLimit)])
        do { result = try DXFImporter.importData(data, fileName: name, options: options) } catch is InterchangeError { return nil }
        let doc = result.fragment
        for node in doc.nodes {
            #expect(StageDocument.numberRepairs(for: node).isEmpty, "\(name): \(node.name) holds out-of-range numbers")
        }
        #expect(doc.nodeCount <= expansionLimit + 10_000, "\(name): \(doc.nodeCount) nodes")
        for projection in [PlanProjection.top, .front, .side] { _ = PlanDisplayList.build(doc, projection: projection) }
        _ = doc.validate()
        var saved = doc
        if saved.layers.isEmpty { saved.layers = [DesignLayer(name: "L")] }
        let read = try VStageReader().read(VStageWriter().fileContents(of: VStagePackage(document: saved)))
        #expect(!read.problems.contains { if case .repaired = $0 { true } else { false } }, "\(name): the reader had to repair the import")
        return result
    }

    static func lost(_ result: ImportResult?, containing text: String) -> Bool {
        result?.report.messages.contains { $0.outcome == .lost && $0.text.contains(text) } ?? false
    }

    @Test func everyReproImportsWithoutTrapping() throws {
        let names = Self.reproNames
        #expect(names.count >= 30)
        for name in names where !name.hasPrefix("fz-") {
            try Self.importAndCheck(try Data(contentsOf: Self.reprosDirectory.appendingPathComponent(name)), name: name)
        }
    }

    /// What the fuzz loop found (fz-* repros): anonymous blocks expanded inside a *named* block
    /// (a symbol), reached through an anonymous insert. The symbol's build was not charged, so the
    /// import ran without end. Rebuilt small: *T (anonymous) holds one insert of S (named), whose
    /// content expands an anonymous chain to about 11,000 objects. With a limit of 1,000 it must be
    /// skipped (before the fix it imported all 11,112 nodes).
    /// The fz-* files themselves import at the default limit, about 111,000 objects each (20 s and
    /// more in a debug build), so they run only when VISIONSTAGE_DXF_SLOW is set.
    @Test func anonymousExpansionsInsideSymbolsAreCharged() throws {
        func block(_ name: String, anonymous: Bool, _ content: String) -> String {
            "  0\nBLOCK\n  2\n\(name)\n 70\n\(anonymous ? 1 : 0)\n 10\n0\n 20\n0\n 30\n0\n" + content + "  0\nENDBLK\n"
        }
        func inserts(_ name: String) -> String {
            (0..<10).map { DXFBuilder.record("INSERT", [(8, "0"), (2, name), (10, $0), (20, 0)]) }.joined()
        }
        var blocks = block("*A0", anonymous: true, (0..<10).map { DXFBuilder.record("LINE", [(8, "0"), (10, $0), (20, 0), (11, $0), (21, 1)]) }.joined())
        for level in 1...2 { blocks += block("*A\(level)", anonymous: true, inserts("*A\(level - 1)")) }
        blocks += block("S", anonymous: false, inserts("*A2"))
            + block("*T", anonymous: true, DXFBuilder.record("INSERT", [(8, "0"), (2, "S"), (10, 0), (20, 0)]))
        let text = DXFBuilder.file(blocks: blocks, entities: DXFBuilder.record("INSERT", [(8, "0"), (2, "*T"), (10, 0), (20, 0)]))
        let result = try #require(try Self.importAndCheck(Data(text.utf8), name: "symbol-laughs.dxf", expansionLimit: 1_000))
        #expect(result.report.notes.contains { $0.text.contains("block insert(s) were skipped") })
        #expect(result.fragment.nodeCount < 1_000)

        guard ProcessInfo.processInfo.environment["VISIONSTAGE_DXF_SLOW"] != nil else { return }
        for name in Self.reproNames where name.hasPrefix("fz-") { try Self.repro(name) }
    }

    static func repro(_ name: String) throws -> ImportResult? {
        try importAndCheck(try Data(contentsOf: reprosDirectory.appendingPathComponent(name)), name: name)
    }

    // MARK: #1 non-finite and huge values

    @Test func overflowingArcImportsAsADrawableArc() throws {
        let result = try #require(try Self.repro("t-arc-overflow.dxf"))
        let arc = result.fragment.nodes.compactMap { $0.kind.geometry?.curves?.curves.first }.first
        guard case let .arc(_, _, s, e)? = arc else { Issue.record("no arc"); return }
        #expect(abs(s) < 360 && abs(e) < 360)
    }

    @Test func nonFiniteFaceAndInsertScaleAreDroppedAndReported() throws {
        #expect(Self.lost(try Self.repro("t-3dface-nan.dxf"), containing: "not finite"))
        #expect(Self.lost(try Self.repro("t-insert-scale-zero-inf.dxf"), containing: "scale"))
        // A huge extrusion is only a direction: it is normalised, not lost.
        let extrusion = try #require(try Self.repro("t-insert-extrusion-huge.dxf"))
        #expect(extrusion.fragment.nodes.contains { $0.kind.symbolInstance != nil })
    }

    @Test func entitiesWithHugeCoordinatesAreDroppedNotImported() throws {
        let entities = DXFBuilder.record("LINE", [(8, "0"), (10, 0), (20, 0), (11, 1e300), (21, 0)])
            + DXFBuilder.record("CIRCLE", [(8, "0"), (10, 0), (20, 0), (40, 1e300)])
            + DXFBuilder.record("TEXT", [(8, "0"), (10, 0), (20, 0), (40, -1e300), (1, "x")])
            + DXFBuilder.record("LINE", [(8, "0"), (10, 0), (20, 0), (11, 2), (21, 0)])
        let result = try #require(try Self.importAndCheck(Data(DXFBuilder.file(entities: entities).utf8), name: "huge.dxf"))
        #expect(result.fragment.nodeCount == 1)   // only the sound line
        #expect(result.report.tallies["entity.LINE"]?.lost == 1)
    }

    /// `entities_r2018.dxf` with one SPLINE value replaced by −1e308 (the review's
    /// f-entities_r2018-val-249, 71 KB, rebuilt here instead of stored).
    @Test func splineWithAHugeValueImports() throws {
        var lines = try String(decoding: DXFFixtures.data("entities_r2018.dxf"), as: UTF8.self).components(separatedBy: "\n")
        #expect(lines[6943].trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        lines[6943] = "-1e308"
        try Self.importAndCheck(Data(lines.joined(separator: "\n").utf8), name: "f-entities_r2018-val-249.dxf")
    }

    // MARK: #2 counts, integers, loops

    @Test func integersAreClampedToTheDXFRange() throws {
        let tokens = try DXFTokens.tokenize(Data(" 70\n1e19\n 71\n-1e19\n 72\n99999999999999999999\n 73\n-99999999999999999999\n 74\nnan\n 75\n12\n".utf8))
        let values = tokens.pairs.map(tokens.int)
        #expect(values == [Int(Int32.max), Int(Int32.min), Int(Int32.max), Int(Int32.min), 0, 12])
        #expect(tokens.unusableNumbers.count == 5)   // all but the 12
    }

    /// Non-finite number text ("nan", "inf", "1e400") is read as 0, and the import says so.
    @Test func nonFiniteNumberTextIsReported() throws {
        let entities = DXFBuilder.record("LINE", [(8, "0"), (10, 0), (20, 0), (11, "nan"), (21, "1e400")])
        let result = try #require(try Self.importAndCheck(Data(DXFBuilder.file(entities: entities).utf8), name: "nan.dxf"))
        #expect(result.report.notes.contains { $0.text.contains("2 value(s) in the file are not usable numbers") })
        let clean = try #require(try Self.importAndCheck(Data(DXFBuilder.file(entities: DXFBuilder.record("LINE", [(8, "0"), (11, 2)])).utf8), name: "ok.dxf"))
        #expect(!clean.report.notes.contains { $0.text.contains("not usable numbers") })
    }

    @Test func negativeAndHugeCountsAreBounded() throws {
        for name in ["t-hatch-negpaths.dxf", "t-hatch-neg93-poly.dxf", "t-hatch-neg93-edges.dxf", "t-hatch-negsrc97.dxf",
                     "t-hatch-spline-negcp.dxf", "t-hatch-spline-negfit.dxf", "t-hatch-spline-negknots.dxf", "x-hatch-91-1e30.dxf",
                     "t-mesh-negface.dxf", "t-mesh-hugecount.dxf", "x-polygonmesh-mn-overflow.dxf", "x-int-flag-1e19.dxf",
                     "t-binary-int-neg.dxf"] {
            _ = try Self.repro(name)
        }
    }

    @Test func ellipseParametersFarOutsideOneTurnFinish() throws {
        for name in ["t-ellipse-param-1e17.dxf", "t-ellipse-param-1e300.dxf"] { _ = try Self.repro(name) }
        // Ordinary parameters keep their meaning: a full turn is four Bézier spans, a quarter one.
        #expect(DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: 0, t1: 2 * .pi).count == 13)
        #expect(DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: 0, t1: .pi / 2).count == 4)
        #expect(DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: .pi, t1: .pi / 2).count == 10)
        #expect(DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: 0, t1: 3 * .pi).count == 13)
        let far = DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: 1e17, t1: -1e300)
        #expect(!far.isEmpty && far.count <= 13 && far.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(DXFGeometry.ellipseBezier(centre: .zero, major: [1, 0], ratio: 0.5, t0: .nan, t1: 1).isEmpty)
    }

    // MARK: Expansion budget

    @Test func explodingBlockExpansionsStopAtTheBudget() throws {
        for name in ["t-laughs-9x10.dxf", "t-laughs-minsert-5x30.dxf", "t-minsert-huge.dxf"] {
            let result = try #require(try Self.repro(name))
            #expect(result.report.notes.contains { $0.text.contains("block insert(s) were skipped") }, "\(name)")
        }
    }

    /// Nested *named* blocks become symbols built once, but the plan and 3D view draw every
    /// instance: 10 inserts per level, 9 levels deep, is 10⁹ lines drawn.
    @Test func explodingNamedBlockInstancesStopAtTheBudget() throws {
        var blocks = "  0\nBLOCK\n  2\nB0\n 70\n0\n 10\n0\n 20\n0\n 30\n0\n"
            + DXFBuilder.record("LINE", [(8, "0"), (10, 0), (20, 0), (11, 1), (21, 1)]) + "  0\nENDBLK\n"
        for level in 1...9 {
            blocks += "  0\nBLOCK\n  2\nB\(level)\n 70\n0\n 10\n0\n 20\n0\n 30\n0\n"
            for i in 0..<10 { blocks += DXFBuilder.record("INSERT", [(8, "0"), (2, "B\(level - 1)"), (10, i), (20, 0)]) }
            blocks += "  0\nENDBLK\n"
        }
        let text = DXFBuilder.file(blocks: blocks, entities: DXFBuilder.record("INSERT", [(8, "0"), (2, "B9"), (10, 0), (20, 0)]))
        let result = try #require(try Self.importAndCheck(Data(text.utf8), name: "named-laughs.dxf"))
        #expect(result.report.notes.contains { $0.text.contains("block insert(s) were skipped") })
    }

    /// A big but ordinary drawing (a 1,000-seat block of 100 entities) is not cut by the budget.
    @Test func ordinaryRepeatedBlocksAreNotCut() throws {
        var seat = "  0\nBLOCK\n  2\nSEAT\n 70\n0\n 10\n0\n 20\n0\n 30\n0\n"
        for i in 0..<100 { seat += DXFBuilder.record("LINE", [(8, "0"), (10, i), (20, 0), (11, i), (21, 1)]) }
        seat += "  0\nENDBLK\n"
        var entities = ""
        for i in 0..<1_000 { entities += DXFBuilder.record("INSERT", [(8, "0"), (2, "SEAT"), (10, i % 40), (20, i / 40)]) }
        entities += DXFBuilder.record("INSERT", [(8, "0"), (2, "SEAT"), (10, 0), (20, 0), (70, 20), (71, 20), (44, 1), (45, 1)])
        let result = try #require(try Self.importAndCheck(Data(DXFBuilder.file(blocks: seat, entities: entities).utf8), name: "seats.dxf"))
        #expect(!result.report.notes.contains { $0.text.contains("skipped") })
        #expect(result.fragment.nodes.filter { $0.kind.symbolInstance != nil }.count == 1_400)

        // `dxf.expansionLimit` lowers the budget (never raises it): 1,400 instances of a
        // 100-entity seat are 140,000 objects drawn, over ten times a limit of 1,000.
        let limited = try #require(try Self.importAndCheck(Data(DXFBuilder.file(blocks: seat, entities: entities).utf8),
                                                          name: "seats.dxf", expansionLimit: 1_000))
        #expect(limited.report.notes.contains { $0.text.contains("skipped") })
        #expect(limited.fragment.nodes.filter { $0.kind.symbolInstance != nil }.count < 1_400)
    }

    // MARK: Units

    @Test func unusableUnitScalesFallBackInsteadOfTrapping() {
        let tiny = LinearUnit(metresPerUnit: 1e-320, name: "tiny")
        let options = ImportOptions()
        let resolved = options.resolveSourceSpace(fileUnit: tiny, fileUpAxis: .z, fallback: SourceSpace(unit: .millimetre, upAxis: .z))
        #expect(resolved.space.unit == .millimetre && resolved.unitOrigin == .assumed)
        #expect(resolved.notes.contains { $0.severity == .warning && $0.text.contains("tiny") })
        for scale in [1e-320, 0, -1, .nan, .infinity, 1e300] {
            let c = CoordinateConversion(rotation: matrix_identity_double3x3, scale: scale)
            #expect(c.scale.isFinite && c.inverse.scale.isFinite)
        }
    }
}

/// The importer's default expansion budget, for the checks above.
enum DXFConverterLimits {
    static let inline = 2_000_000
}
