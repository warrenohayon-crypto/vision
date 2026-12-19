import CoreGraphics
import Foundation
import ImageIO
import RealityKit
import simd
import Testing
import UniformTypeIdentifiers
import VisionStageCore
@testable import VisionStageRender

@MainActor
@Suite("LED wall and line array rendering (D1-02)")
struct LEDWallLineArrayRenderTests {
    let store: DocumentStore
    let renderer: DocumentRenderer
    let wallID: NodeID
    let arrayID: NodeID

    init() throws {
        var doc = try SampleDocuments.demoRig()
        let layer = doc.layers.first!.id
        let wall = LEDWallParameters(columns: 10, rows: 6, curveAngle: 5, bottomHeight: 2)
            .makeNode(name: "LED wall", position: [0, 10, 0], layerID: layer)
        let array = LineArrayParameters(box: LineArrayCatalog.defaultBox(), count: 8, trimHeight: 9, siteAngle: 2)
            .makeNode(name: "PA left", position: [-9, -2, 0], layerID: layer)
        wallID = wall.id
        arrayID = array.id
        try doc.add(wall)
        try doc.add(array)
        store = DocumentStore(document: doc, undoLimit: 1000)
        renderer = DocumentRenderer()
        renderer.attach(to: store)
    }

    var doc: StageDocument { store.document }
    func wall() -> LEDWallParameters { LEDWallParameters(doc.node(wallID)!.kind.parametric!)! }
    func array() -> LineArrayParameters { LineArrayParameters(doc.node(arrayID)!.kind.parametric!)! }

    @Test func wallModelIsItsLayoutsSize() throws {
        let content = try #require(renderer.contentEntity(for: wallID))
        let b = content.visualBounds(relativeTo: content)
        let l = LEDWallLayout(wall())
        #expect(abs(b.extents.x - Float(l.overallWidth)) < 0.02)
        #expect(abs(b.min.z - 2) < 0.01 && abs(b.max.z - Float(l.topHeight)) < 0.01)
        // The spec is not flipped although the wall hangs, and cabinets and rigging are separate hit boxes.
        let hit = try #require(renderer.hitShape(for: wallID))
        #expect(hit.kind == .boxes && hit.boxes.count == 2)
    }

    @Test func coverageIsDrawnButNotHitOrSelected() throws {
        let spec = ProductModels.spec(for: doc.node(arrayID)!.kind.parametric!, accent: .white, catalog: .bundled)
        let model = ProductModels.make(spec)
        #expect(model.parts.contains { $0.material.isEffect })
        let l = LineArrayLayout(array())
        // Selection stops at the boxes; the fans reach the listening plane metres away.
        #expect(model.selectionBounds.min.z > Float(l.bottomHeight) - 0.05)
        let hit = try #require(renderer.hitShape(for: arrayID))
        let padded = hit.paddedBoxes(minSize: hit.minSize)
        #expect(!padded.contains { $0.contains(SIMD3<Float>(l.aimPoint)) })
        // Coverage off: no effect parts.
        var off = array(); off.showsCoverage = false
        let offModel = ProductModels.make(ProductModels.spec(for: off.parametricObject, accent: .white, catalog: .bundled))
        #expect(!offModel.parts.contains { $0.material.isEffect })
    }

    @Test func parameterEditsRebuildOnlyThatNode() throws {
        var before: [NodeID: ObjectIdentifier] = [:]
        for id in doc.sceneNodeIDs() { if let c = renderer.contentEntity(for: id) { before[id] = ObjectIdentifier(c) } }

        var wider = wall(); wider.columns = 14; wider.curveAngle = -4
        try store.apply(SetNodeValuesCommand.setLEDWall(wider, of: [wallID], in: doc))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        for (id, c) in before where id != wallID { #expect(ObjectIdentifier(renderer.contentEntity(for: id)!) == c) }
        #expect(ObjectIdentifier(renderer.contentEntity(for: wallID)!) != before[wallID])
        expectMatchesFreshBuild(renderer, doc, "after wall edit")

        var splayed = array(); splayed.splays[3] = 7; splayed.count = 10
        try store.apply(SetNodeValuesCommand.setLineArray(splayed, of: [arrayID], in: doc))
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        expectMatchesFreshBuild(renderer, doc, "after array edit")

        try store.undo()
        #expect(renderer.statistics.lastUpdateContentBuilds == 1)
        try store.apply(SetTransformsCommand.setTransform(StageTransform(translation: [-8, -2, 0]), of: arrayID))
        #expect(renderer.statistics.lastUpdateContentBuilds == 0)
        expectMatchesFreshBuild(renderer, doc, "after undo and move")
    }

    @Test func imageContentIsMappedOntoTheFace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("d102-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("content.png")
        try Self.writeTestPNG(to: url)
        renderer.setResourceProvider { name in name == "content.png" ? url : nil }

        let meshBuilds = renderer.resources.productBuildCount
        var showing = wall(); showing.content = "content.png"
        try store.apply(SetNodeValuesCommand.setLEDWall(showing, of: [wallID], in: doc))
        let content = try #require(renderer.contentEntity(for: wallID))
        let face = try #require(content.children.first { $0.name == DocumentRenderer.ledContentEntityName } as? ModelEntity)
        #expect(face.model?.materials.first is UnlitMaterial)
        // The wall's mesh is reused: only the face is new.
        #expect(renderer.resources.productBuildCount == meshBuilds)
        let fb = face.visualBounds(relativeTo: content)
        #expect(abs(fb.min.z - 2) < 0.01 && abs(fb.max.z - Float(2 + 6 * 0.5)) < 0.01)

        // A missing file draws the wall without a face.
        showing.content = "missing.png"
        try store.apply(SetNodeValuesCommand.setLEDWall(showing, of: [wallID], in: doc))
        #expect(renderer.contentEntity(for: wallID)!.children.first { $0.name == DocumentRenderer.ledContentEntityName } == nil)
    }

    @Test func exportGeometryMatchesTheViewWithoutOverlays() throws {
        let geometry = ProductGeometry()
        let arrayParts = try #require(geometry.parts(for: doc.node(arrayID)!, in: doc))
        #expect(!arrayParts.isEmpty && arrayParts.allSatisfy { $0.material.baseColor.alpha == 1 })
        let wallParts = try #require(geometry.parts(for: doc.node(wallID)!, in: doc))
        #expect(wallParts.count == 3)
    }

    static func writeTestPNG(to url: URL) throws {
        let width = 8, height = 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) { pixels[i * 4] = UInt8(i * 7 % 255); pixels[i * 4 + 1] = 128; pixels[i * 4 + 3] = 255 }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
