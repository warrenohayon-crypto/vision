import Foundation
import simd
import VisionStageCore

/// Settings keys for ``MeshExporter`` (``ExportOptions/formatSettings``). They apply to every
/// generic 3D format, so they use the `mesh3d.` prefix rather than a format ID.
public enum MeshExportSettings {
    /// `"true"` (default) or `"false"`: whether catalog products and parametric objects without
    /// their own mesh (truss, decks, fixtures …) are exported, using the product geometry source.
    public static let includeCatalogProducts = "mesh3d.includeCatalogProducts"
    /// OBJ only: `"true"` (default) writes a `.mtl` material library next to the `.obj`.
    public static let objWriteMaterials = "obj.writeMaterials"
}

/// Generic 3D export (I-07): glTF (`.glb`, `.gltf`), USDZ, OBJ (+ MTL) and binary STL, of the
/// whole document or a selection.
///
/// **Geometry** comes from ``ExportSceneBuilder``: document meshes, symbol instances, and catalog
/// products and parametric objects through `products` (``ProceduralGeometrySource``). The app
/// registers this exporter with the renderer's product geometry (`MeshExporters.register(in:)` in
/// `VisionStageMeshImport`), so exports show the same truss, decks and fixtures as the 3D view.
/// Without it, products are boxes of their size (``BoxProductGeometry``), reported as approximated.
///
/// **Units and axes** (``ExportOptions/targetSpace``, nil = the format's default):
///
/// | Format | Default | `targetSpace` |
/// |---|---|---|
/// | glTF, GLB | metres, Y up | ignored (fixed by the glTF specification; noted in the report) |
/// | USDZ | metres, Y up | honoured; `metersPerUnit` and `upAxis` are written to match (AR Quick Look expects Y up) |
/// | OBJ | metres, Y up | honoured (OBJ has no unit; this is what the I-06 importer assumes) |
/// | STL | millimetres, Z up | honoured (STL has no unit; the CAD and 3D-printing habit) |
///
/// **Files:** OBJ writes `<name>.mtl` next to the `.obj` (see ``exportFiles(_:scope:fileName:format:options:progress:)``);
/// every other format is a single file (`.gltf` embeds its buffer as a data URI).
public struct MeshExporter: Exporter {
    public var formats: [InterchangeFormat] { [.glb, .gltf, .usdz, .obj, .stl] }
    /// Product geometry; nil = boxes (``BoxProductGeometry``) from `catalog`.
    public var products: (any ProceduralGeometrySource)?
    public var catalog: ProductCatalog

    public init(products: (any ProceduralGeometrySource)? = nil, catalog: ProductCatalog = .bundled) {
        self.products = products; self.catalog = catalog
    }

    /// The space a format is written in when ``ExportOptions/targetSpace`` is nil.
    public static func defaultSpace(for format: InterchangeFormat) -> SourceSpace {
        switch format.id {
        case InterchangeFormat.stl.id: SourceSpace(unit: .millimetre, upAxis: .z)
        default: .gltf
        }
    }

    /// Whether the format honours ``ExportOptions/targetSpace`` (glTF fixes metres, Y up), so the
    /// export UI knows to offer a unit and up-axis choice.
    public static func acceptsTargetSpace(_ format: InterchangeFormat) -> Bool {
        format.id != InterchangeFormat.glb.id && format.id != InterchangeFormat.gltf.id
    }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        let result = try exportFiles(document, scope: scope, fileName: url.lastPathComponent, format: format,
                                     options: options, progress: progress)
        let directory = url.deletingLastPathComponent()
        for (i, file) in result.files.enumerated() {
            let target = i == 0 ? url : directory.appendingPathComponent(file.name)
            do { try file.data.write(to: target, options: .atomic) } catch {
                throw InterchangeError.unreadable(fileName: target.lastPathComponent,
                                                  reason: "could not be written: \(error.localizedDescription)")
            }
        }
        return result.report
    }

    /// The exported files as bytes: the main file first (named `fileName`), then companions (the
    /// OBJ's `.mtl`). The same document and options always give the same bytes.
    public func exportFiles(_ document: StageDocument, scope: ExportScope = .document, fileName: String,
                            format: InterchangeFormat, options: ExportOptions = ExportOptions(),
                            progress: ProgressReporter = .none) throws -> (files: [(name: String, data: Data)], report: ExportReport) {
        guard formats.contains(where: { $0.id == format.id }) else { throw InterchangeError.noExporter(formatID: format.id) }
        var report = ExportReport(formatID: format.id, sourceName: fileName)
        try progress.report(0, phase: "Collecting geometry")

        let includeProducts = options.formatSettings[MeshExportSettings.includeCatalogProducts].map { $0.lowercased() != "false" } ?? true
        let source: (any ProceduralGeometrySource)? = includeProducts ? (products ?? BoxProductGeometry(catalog: catalog)) : nil
        let builder = ExportSceneBuilder(document: document, scope: scope, includeHidden: options.includeHidden, products: source)
        let modelScene = try builder.build(report: &report, progress: progress.subrange(0...0.6))

        var space = Self.defaultSpace(for: format)
        var spaceOrigin = DecisionOrigin.file
        if let target = options.targetSpace {
            if Self.acceptsTargetSpace(format) {
                space = target; spaceOrigin = .override
            } else if target != space {
                report.note("glTF is always metres, Y up; the requested \(target.unit.name), \(target.upAxis.rawValue.uppercased()) up was not used.")
            }
        }
        report.sourceSpace = ResolvedSourceSpace(space: space, unitOrigin: spaceOrigin, upAxisOrigin: spaceOrigin)
        if format.id == InterchangeFormat.obj.id || format.id == InterchangeFormat.stl.id {
            report.note("\(format.name) files carry no unit: this one is in \(space.unit.name), \(space.upAxis.rawValue.uppercased()) up. Choose the same when importing it.")
        }
        if format.id == InterchangeFormat.usdz.id, space.upAxis != .y {
            report.note("AR Quick Look expects Y-up USDZ files; this one is Z up.", severity: .warning)
        }
        if let b = modelScene.bounds {
            report.bounds = ModelBounds(min: b.min, max: b.max)
        }
        if modelScene.placedTriangleCount == 0 { report.note("Nothing to export: the selection has no 3D geometry.", severity: .warning) }

        try progress.report(0.6, phase: "Writing \(format.name)")
        let scene = modelScene.converted(to: space)
        let stem = (fileName as NSString).deletingPathExtension.isEmpty ? "Export" : (fileName as NSString).deletingPathExtension
        let header = "VisionStage export, \(space.unit.name), \(space.upAxis.rawValue.uppercased()) up"
        var files: [(name: String, data: Data)] = []
        switch format.id {
        case InterchangeFormat.glb.id:
            files.append((fileName, GLTFSceneWriter.glb(scene)))
        case InterchangeFormat.gltf.id:
            files.append((fileName, GLTFSceneWriter.gltf(scene)))
        case InterchangeFormat.usdz.id:
            files.append((fileName, try USDSceneWriter.usdz(scene, rootName: stem, comment: header)))
        case InterchangeFormat.obj.id:
            let writeMaterials = options.formatSettings[MeshExportSettings.objWriteMaterials].map { $0.lowercased() != "false" } ?? true
            let mtlName = stem + ".mtl"
            let (obj, mtl) = OBJWriter.write(scene, mtlFileName: writeMaterials ? mtlName : nil, header: header)
            files.append((fileName, obj))
            if let mtl { files.append((mtlName, mtl)) }
        case InterchangeFormat.stl.id:
            files.append((fileName, STLWriter.write(scene, header: header)))
            if !scene.materials.isEmpty { report.lost("material", count: scene.materials.count, message: "STL has no materials.") }
            if !scene.nodes.isEmpty { report.note("STL has no hierarchy: every object is merged into one triangle list.") }
        default:
            throw InterchangeError.noExporter(formatID: format.id)
        }
        if format.id == InterchangeFormat.obj.id || format.id == InterchangeFormat.stl.id {
            report.note("\(scene.placedTriangleCount) triangles; shared meshes are written once per placement.")
        }
        try progress.report(1, phase: "Done")
        return (files, report)
    }
}
