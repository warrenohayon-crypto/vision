import Foundation
import Testing
@testable import VisionStageCore

@Suite("Stress documents (F-10)")
struct StressDocumentTests {
    @Test(arguments: StressDocuments.Profile.allCases, [16, 37, 500, 2_000])
    func exactObjectCountAndValid(_ profile: StressDocuments.Profile, _ objects: Int) throws {
        let doc = try StressDocuments.make(profile, objects: objects)
        #expect(doc.nodeCount == objects)
        let symbolContent = doc.symbols.reduce(0) { $0 + $1.rootNodeIDs.flatMap { doc.subtreeIDs(of: $0) }.count }
        #expect(doc.sceneNodeIDs().count + symbolContent == objects)
        #expect(doc.validate().isEmpty, "\(doc.validate().prefix(3))")
    }

    @Test func tenThousandObjects() throws {
        for profile in StressDocuments.Profile.allCases {
            let doc = try StressDocuments.make(profile, objects: 10_000)
            #expect(doc.nodeCount == 10_000)
            #expect(doc.validate().isEmpty)
        }
    }

    @Test(arguments: StressDocuments.Profile.allCases)
    func deterministic(_ profile: StressDocuments.Profile) throws {
        #expect(try StressDocuments.make(profile, objects: 500) == StressDocuments.make(profile, objects: 500))
        #expect(try StressDocuments.make(profile, objects: 500, seed: 1) != StressDocuments.make(profile, objects: 500, seed: 2))
    }

    @Test(arguments: StressDocuments.Profile.allCases)
    func everyProductResolvesInTheCatalog(_ profile: StressDocuments.Profile) throws {
        let doc = try StressDocuments.make(profile, objects: 2_000)
        var products = 0
        for node in doc.nodes {
            let id: String? = switch node.kind {
            case .fixture(let f): f.catalogProductID
            case .parametric(let p): p.catalogProductID
            default: nil
            }
            guard let id else { continue }
            products += 1
            #expect(ProductCatalog.bundled.contains(id: id), "\(id) is not in the catalog")
        }
        #expect(products > 1_500)
    }

    @Test func shapeOfTheRig() throws {
        let truss = try StressDocuments.make(.trussHeavy, objects: 2_000)
        let fixtures = try StressDocuments.make(.fixtureHeavy, objects: 2_000)
        func count(_ doc: StageDocument, _ tag: NodeKind.Tag) -> Int { doc.nodeIDs(ofKind: tag).count }
        #expect(count(truss, .parametric) > count(truss, .fixture) * 2)
        #expect(count(fixtures, .fixture) > 1_400)
        // Fixtures hang under truss spans and aim at focus points.
        for (node, f) in fixtures.fixtures().prefix(50) {
            guard case .node(let parent) = node.parent, case .parametric(let p)? = fixtures.node(parent)?.kind else {
                Issue.record("\(node.name) is not under a span"); continue
            }
            #expect(p.typeID == .truss)
            #expect(f.focusPointID.flatMap { fixtures.node($0) }.map { $0.kind.tag == .focusPoint } == true)
        }
        let meshes = try StressDocuments.make(.meshHeavy, objects: 2_000)
        #expect(meshes.meshes.count == 25)
        #expect(meshes.meshes.map(\.triangleCount).max()! > 90_000)
        #expect(meshes.meshes.allSatisfy { $0.dataIssues.isEmpty })
        let mixed = try StressDocuments.make(.mixed, objects: 2_000)
        #expect(mixed.symbols.count == 1)
        #expect(count(mixed, .symbolInstance) > 50)
    }
}
