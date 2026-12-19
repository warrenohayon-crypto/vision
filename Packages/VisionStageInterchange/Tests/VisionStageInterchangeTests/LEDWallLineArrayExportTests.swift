import CoreGraphics
import Foundation
import ImageIO
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// Parametric LED walls and line arrays (D1-02) in the exporters: MVR (geometry and parameters),
/// DXF (3D and plan), the glTF/USDZ/OBJ box fallback, the equipment CSV and the pixel map PNG.
@Suite("LED wall and line array export (D1-02)")
struct LEDWallLineArrayExportTests {
    let doc: StageDocument
    let wall: LEDWallParameters
    let array: LineArrayParameters
    let wallID: NodeID
    let arrayID: NodeID

    init() throws {
        var doc = StageDocument()
        let layer = DesignLayer(name: "Stage")
        doc.layers = [layer]
        let bp2 = LEDCabinets.cabinet(ProductCatalog.bundled.product(id: "roe-visual-black-pearl-bp2v2-0-5-0-5")!)
        wall = LEDWallParameters(cabinet: bp2, columns: 6, rows: 4, curveAngle: 6, bottomHeight: 1.5)
        array = LineArrayParameters(box: LineArrayCatalog.defaultBox(), count: 6, frame: LineArrayCatalog.defaultFrame(for: LineArrayCatalog.defaultBox()),
                                    splays: [0, 1, 2, 3, 4, 5], trimHeight: 9, siteAngle: 1)
        let w = wall.makeNode(name: "Main LED", position: [0, 6, 0], layerID: layer.id)
        let a = array.makeNode(name: "PA L", position: [-7, 0, 0], layerID: layer.id)
        wallID = w.id; arrayID = a.id
        try doc.add(w); try doc.add(a)
        self.doc = doc
    }

    @Test func mvrWritesTheirGeometryAndRestoresTheirParameters() throws {
        let (data, report) = try MVRExporter().exportData(doc, scope: .document, options: ExportOptions())
        #expect(report.tally("parametric.geometry").approximated == 0)        // not boxes
        let zip = try ZipArchive(data: data)
        #expect(zip.entries.filter { $0.name.hasSuffix(".glb") }.count == 2)
        let own = try MVRImporter().importData(data, fileName: "d102.mvr", options: ImportOptions())
        let restored = own.fragment.nodes.values.compactMap(\.kind.parametric)
        #expect(restored.contains { LEDWallParameters($0) == wall && $0.catalogProductID == wall.cabinet.id })
        #expect(restored.contains { LineArrayParameters($0) == array && $0.catalogProductID == array.box.id })
        #expect(own.fragment.meshes.isEmpty)       // the generated geometry is dropped: drawn from the parameters again
    }

    @Test func dxfWritesSolidsIn3DAndTheCurveInPlan() throws {
        let (data, _) = try DXFExportHelpers.export(doc, name: "d102-3d.dxf")
        let entities = DXFPairs.section(DXFPairs.parse(data), "ENTITIES")
        let polyfaces = entities.filter { $0 == (100, "AcDbPolyFaceMesh") }.count
        let wallModel = LEDWallLayout(wall).model, arrayModel = LineArrayLayout(array).model
        #expect(polyfaces == wallModel.solidMaterials.count + arrayModel.solidMaterials.count)

        let (plan, _) = try DXFExportHelpers.export(doc, settings: [DXFExporter.viewSetting: "plan"], name: "d102-plan.dxf")
        let planEntities = DXFPairs.section(DXFPairs.parse(plan), "ENTITIES")
        #expect(planEntities.filter { $0 == (0, "LWPOLYLINE") }.count == wallModel.planSegments.count + arrayModel.planSegments.count)
        #expect(planEntities.filter { $0 == (100, "AcDbPolyFaceMesh") }.isEmpty)
    }

    @Test func boxFallbackDrawsTheModelsWithoutTheCoverage() throws {
        let source = BoxProductGeometry()
        for (id, model) in [(wallID, LEDWallLayout(wall).model), (arrayID, LineArrayLayout(array).model)] {
            let node = doc.node(id)!
            let geometry = try #require(source.geometry(for: node, in: doc))
            #expect(!geometry.isApproximation)
            #expect(geometry.parts.count == model.solidMaterials.count)
            #expect(geometry.parts.allSatisfy { $0.material.baseColor.alpha == 1 })
            #expect(source.geometryKey(for: node, in: doc)?.hasPrefix("parametric") == true)
        }
        // Content does not change the exported geometry's key.
        var showing = doc.node(wallID)!
        var p = wall; p.content = "clip.mp4"
        showing.kind = .parametric(p.parametricObject)
        #expect(source.geometryKey(for: showing, in: doc) == source.geometryKey(for: doc.node(wallID)!, in: doc))
    }

    @Test func equipmentCSVListsCabinetsBoxesAndRigging() throws {
        let (data, _) = EquipmentListCSVExporter.exportData(doc)
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        #expect(lines.contains { $0.hasPrefix("LED cabinet,Video,ROE Visual,") && $0.contains(",24,") && $0.contains("Pitch 2.84 mm") })
        #expect(lines.contains { $0.hasPrefix("Line array box,Audio,L-Acoustics,K2,") && $0.contains(",6,1,6,") })
        #expect(lines.contains { $0.hasPrefix("Rigging,Rigging,,LED header bar,,0.5,6,") && $0.contains("Weight is an estimate") })
        #expect(lines.contains { $0.hasPrefix("Rigging,Rigging,L-Acoustics,") && $0.contains(",1,") })
    }

    // MARK: Pixel map

    static func decode(_ png: Data) throws -> (width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = image.width, h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = buffer
        return (w, h, { x, y in let i = (y * w + x) * 4; return (pixels[i], pixels[i + 1], pixels[i + 2]) })
    }

    @Test func pixelMapIsTheWallsResolutionWithItsCabinetGrid() throws {
        let (png, report) = try PixelMapExporter.exportData(doc)
        #expect(report.tally("ledWall").converted == 1)
        let image = try Self.decode(png)
        #expect(image.width == 6 * 176 && image.height == 4 * 176)
        // Cabinet edges are white, the inside of the first cabinet is its fill colour.
        #expect(image.pixel(0, 0) == (255, 255, 255))
        #expect(image.pixel(176, 50) == (255, 255, 255))
        let fill = PixelMap.fill(column: 0, row: 0)
        #expect(image.pixel(10, 10) == (fill.0, fill.1, fill.2))
        let next = PixelMap.fill(column: 1, row: 0)
        #expect(image.pixel(176 + 10, 10) == (next.0, next.1, next.2))
        // The number is drawn in the middle of each cabinet: white pixels near its centre.
        var white = 0
        for y in 70..<106 { for x in 60..<116 where image.pixel(x, y) == (255, 255, 255) { white += 1 } }
        #expect(white > 20)
        #expect(PixelMap.label(column: 2, row: 1) == "3.2")
    }

    @Test func pixelMapStacksWallsAndNeedsOne() throws {
        var two = doc
        let second = LEDWallParameters(columns: 4, rows: 2).makeNode(name: "Side", layerID: doc.layers[0].id)
        try two.add(second)
        let map = PixelMap(document: two)
        #expect(map.walls.count == 2)
        #expect(map.walls[1].origin.y == 4 * 176)
        #expect(map.width == 6 * 176 && map.height == 4 * 176 + 2 * 128)
        let only = try PixelMapExporter.exportData(two, scope: .nodes([second.id]))
        #expect(try Self.decode(only.0).width == 4 * 128)

        var empty = StageDocument()
        empty.layers = [DesignLayer(name: "L")]
        #expect(throws: InterchangeError.self) { try PixelMapExporter.exportData(empty) }
    }

    @Test func pngEncoderWritesValidChecksums() throws {
        let png = try #require(PNGWriter.write(width: 3, height: 2, rgba: (0..<6).flatMap { _ in [UInt8(200), 200, 200, 255] }))
        let image = try Self.decode(png)
        #expect(image.width == 3 && image.height == 2 && image.pixel(2, 1) == (200, 200, 200))
        #expect(PNGWriter.adler32(Data("Wikipedia".utf8)) == 0x11E6_0398)
    }
}
