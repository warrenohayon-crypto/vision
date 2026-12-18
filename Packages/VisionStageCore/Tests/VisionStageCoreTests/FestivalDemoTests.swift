import Foundation
import simd
import Testing
@testable import VisionStageCore

@Suite("Festival demo (the Phase 0 rig as a document, F-08)")
struct FestivalDemoTests {
    let doc: StageDocument

    init() throws { doc = try SampleDocuments.festivalDemo() }

    func node(_ name: String) throws -> StageNode {
        try #require(doc.nodes.first { $0.name == name }, "no node named \(name)")
    }

    @Test func validDeterministicAndComplete() throws {
        #expect(doc.validate() == [])
        #expect(try SampleDocuments.festivalDemo() == doc)
        // 3 staging + 3 video + 5 PA + 18 + 4 + 2 + 1 + 1 lights + 8 backline + 4 SFX + 7 FOH.
        #expect(doc.nodeCount == 56)
        #expect(doc.sceneRootIDs.count == 56)
        #expect(doc.nodes.allSatisfy { $0.layerID != nil })
        #expect(!doc.nodes.contains { $0.name.hasPrefix("Missing") })
        // No ID shared with the other sample.
        #expect(Set(doc.nodes.ids).isDisjoint(with: Set(try SampleDocuments.demoRig().nodes.ids)))
    }

    @Test func everyProductResolvesAndKeepsItsID() throws {
        for n in doc.nodes {
            let id = n.kind.parametric?.catalogProductID ?? n.kind.fixture?.catalogProductID
            let pid = try #require(id, "\(n.name) has no product")
            #expect(ProductCatalog.bundled.product(id: pid) != nil, "\(pid)")
        }
        #expect(doc.fixtures().count == 32)   // 26 lights on stage, 2 followspots, 4 SFX units
    }

    @Test func positionsAreConvertedToZUp() throws {
        // Phase 0 (x, y, z) = (-7.8, 8.4, -2.6), rotation 8° → model (-7.8, 2.6, 8.4), 8° about Z.
        let k2 = try node("K2 gauche ×12")
        #expect(simd_distance(k2.transform.translation, SIMD3(-7.8, 2.6, 8.4)) < 1e-12)
        let x = k2.transform.matrix.columns.0
        #expect(abs(atan2(x.y, x.x) * 180 / .pi - 8) < 1e-9)
        #expect(k2.kind.parametric?.parameters["quantity"] == .int(12))
        #expect(k2.kind.parametric?.parameters["hung"] == .bool(true))
        let ks28 = try node("KS28 ×6")
        #expect(ks28.kind.parametric?.parameters["quantity"] == .int(6))
        #expect(ks28.kind.parametric?.parameters["hung"] == nil)
        let fill = try node("Front-fill G")
        #expect(fill.kind.parametric?.parameters["quantity"] == .int(2))
    }

    @Test func hangingFollowsTheFixtureConvention() throws {
        // Hung at identity (Z axis up); standing hangable fixtures turned 180° about X.
        let up = { (n: StageNode) in n.transform.matrix.columns.2.z }
        #expect(up(try node("MegaPointe 1")) > 0.99)
        #expect(up(try node("Atomic 3000 LED")) > 0.99)
        #expect(up(try node("X4 Bar 1")) < -0.99)
        #expect(up(try node("Blinder G")) < -0.99)
        // Non-hangable fixtures stand on their origin without a turn.
        #expect(up(try node("Hazer")) > 0.99)
        #expect(up(try node("Poursuite 1")) > 0.99)
        #expect(up(try node("Sparkular G")) > 0.99)
    }

    @Test func locksColoursAndLayers() throws {
        let locked = Set(doc.nodes.filter(\.isLocked).map(\.name))
        #expect(locked == ["Scène principale 12×10", "Toit de scène 14×12", "Régie façade"])
        #expect(try node("Aura XB 1").kind.fixture?.color != nil)
        #expect(try node("MegaPointe 1").kind.fixture?.color == nil)
        let deckClass = try #require(doc.classes[try node("Scène principale 12×10").classID])
        #expect(deckClass.color != nil && deckClass.color != .white)
        #expect(doc.layer(try #require(try node("Console son").layerID))?.name == "Façade")
    }

    @Test func missingProductBecomesAPlaceholder() throws {
        let trimmed = ProductCatalog(products: ProductCatalog.bundled.products.filter { $0.id != "robe-megapointe" })
        let d = try SampleDocuments.festivalDemo(catalog: trimmed)
        #expect(d.validate() == [])
        let placeholders = d.nodes.filter { $0.name == "Missing: robe-megapointe" }
        #expect(placeholders.count == 6)
        #expect(placeholders.allSatisfy { $0.kind.parametric?.catalogProductID == "robe-megapointe" })
        #expect(d.stageClass(named: "Manquant") != nil)
    }

    @Test func roundTripsThroughTheFileFormat() throws {
        let contents = try VStageWriter(appVersion: "test").fileContents(of: VStagePackage(document: doc))
        let result = try VStageReader().read(contents)
        #expect(result.problems == [])
        #expect(result.document == doc)
    }
}
