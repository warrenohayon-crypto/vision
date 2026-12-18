import Foundation
import VisionStageCore

/// Imports a standalone `.gdtf` file into the document's fixture-type library (no scene nodes):
/// the fixture type with its geometry tree, DMX modes and physical data, plus its model meshes.
///
/// Format settings:
/// - `gdtf.loadGeometry` (default `true`): read the model meshes.
public struct GDTFImporter: Importer {
    public var formats: [InterchangeFormat] { [.gdtf] }
    public var catalog: ProductCatalog
    public var meshDecoders: [String: EmbeddedMeshDecoder]

    public init(catalog: ProductCatalog = .bundled, meshDecoders: [String: EmbeddedMeshDecoder] = [:]) {
        self.catalog = catalog; self.meshDecoders = meshDecoders
    }

    public func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                           progress: ProgressReporter) async throws -> ImportResult {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        try progress.report(0.1, phase: "Reading fixture type")
        return try importData(data, fileName: url.lastPathComponent, options: options)
    }

    /// The same from bytes.
    public func importData(_ data: Data, fileName: String, options: ImportOptions = ImportOptions()) throws -> ImportResult {
        let reader = GDTFReader(loadGeometry: options.boolSetting("gdtf.loadGeometry") ?? true, meshDecoders: meshDecoders)
        let result = try reader.read(data, fileName: fileName)
        var report = ImportReport(formatID: InterchangeFormat.gdtf.id, sourceName: fileName)
        report.merge(result.report)
        report.sourceSpace = ResolvedSourceSpace(space: .gdtf, unitOrigin: .file, upAxisOrigin: .file)

        var fragment = StageDocument(info: DocumentInfo(title: result.fixtureType.name))
        fragment.fixtureTypes.upsert(result.fixtureType)
        for mesh in result.meshes { fragment.meshes.upsert(mesh) }
        for material in result.materials { fragment.materials.upsert(material) }

        let matcher = FixtureCatalogMatcher(catalog: catalog)
        if let match = matcher.match(result.fixtureType) {
            report.converted("catalog.matched", message: "\(result.fixtureType.manufacturer) \(result.fixtureType.name) → catalog product \(match.productID)\(match.isExact ? "" : " (by partial name)").", source: fileName)
        } else {
            report.approximated("catalog.unmatched", message: "\(result.fixtureType.manufacturer) \(result.fixtureType.name) has no catalog product; it is drawn from its GDTF.", source: fileName)
        }
        return ImportResult(fragment: fragment, report: report, gdtfFiles: [result.fixtureType.fileName: data])
    }
}
