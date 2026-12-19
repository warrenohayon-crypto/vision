import Foundation
import RealityKit
import simd
import Testing
import VisionStageCore
@testable import VisionStageRender

/// D5-01: the core's truss sections (used to snap fixtures onto chords) must describe the spans the
/// renderer draws, and a snap drag must not rebuild any geometry.
@MainActor
@Suite("Truss snapping vs renderer")
struct TrussSnapGeometryTests {
    @Test func coreSectionsMatchDrawnSpans() throws {
        let catalog = ProductCatalog.bundled
        var objects: [ParametricObject] = [
            ParametricObject(typeID: .truss),
            ParametricObject(typeID: .truss, parameters: ["length": .length(12), "profile": .string("F44")]),
        ]
        for shape in [CatalogShape.boxTruss, .triangleTruss, .ladderTruss] {
            for product in catalog.products.filter({ $0.shape == shape }).prefix(2) {
                if case .parametric(let p) = product.makeNodeKind() { objects.append(p) }
            }
        }
        #expect(objects.count >= 6)
        for object in objects {
            let section = try #require(TrussSection.resolve(object, catalog: catalog))
            let model = ProductModels.make(ProductModels.spec(for: object, accent: .white, catalog: catalog))
            let b = model.selectionBounds
            // Model frame (Z up): the span runs along X centred on the origin and sits on z = 0.
            #expect(Swift.abs(Double(b.max.x - b.min.x) - section.length) < 0.06, "\(object.parameters) length")
            #expect(Swift.abs(Double(b.min.x + b.max.x)) < 1e-3)
            // The chords' outer surfaces lie inside the drawn box, touching its bottom and top.
            let r = section.chordRadius
            let lowest = section.chordOffsets.map(\.y).min()! - r, highest = section.chordOffsets.map(\.y).max()! + r
            #expect(Swift.abs(lowest - Double(b.min.z)) < 0.01, "\(object.parameters) bottom \(lowest) vs \(b.min.z)")
            #expect(Swift.abs(highest - Double(b.max.z)) < 0.01, "\(object.parameters) top \(highest) vs \(b.max.z)")
            let side = section.chordOffsets.map { Swift.abs($0.x) + r }.max()!
            #expect(side <= Double(max(-b.min.y, b.max.y)) + 0.01)
        }
    }

    @Test func snapDragRebuildsNoGeometry() throws {
        let doc = try StressDocuments.make(.trussHeavy, objects: 2_000)
        let store = DocumentStore(document: doc)
        let renderer = DocumentRenderer()
        renderer.attach(to: store)
        let fixtureID = try #require(doc.fixtures().first?.node.id)
        let frame = try #require(doc.parentFrame(of: fixtureID))
        let start = frame * doc.node(fixtureID)!.transform
        let index = TrussSnapIndex(document: doc, catalog: .bundled, excluding: Set(doc.subtreeIDs(of: fixtureID)))
        let builds = renderer.statistics.contentBuilds
        let key = UUID()
        var snap: TrussSnapResult?
        for i in 0..<40 {
            let p = SIMD3<Double>(-10 + Double(i) * 0.5, -6, 7.95)
            snap = TrussSnapper.snap(.point(p), in: index, mounting: .hung, fixtureWorld: start,
                                     settings: .headset(displayScale: 1.0 / 20), current: snap)
            let world = snap?.worldTransform ?? StageTransform(translation: p)
            try store.apply(SetTransformsCommand.setTransform(frame.inverse * world, of: fixtureID), coalescingKey: key)
            #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        }
        let settled = try #require(snap)
        if let settle = TrussSnapper.settleCommand(for: fixtureID, snap: settled, in: store.document) {
            try store.apply(settle, coalescingKey: key)
        }
        store.endCoalescing()
        #expect(renderer.statistics.contentBuilds == builds)
        // The fixture's entity now hangs under the span's entity, where the snap put it.
        let entity = try #require(renderer.entity(for: fixtureID))
        #expect(entity.parent === renderer.entity(for: settled.trussID))
        let m = try #require(renderer.modelTransform(of: fixtureID))
        #expect(simd_distance(SIMD3<Double>(Double(m.columns.3.x), Double(m.columns.3.y), Double(m.columns.3.z)), settled.point) < 1e-3)
    }
}
