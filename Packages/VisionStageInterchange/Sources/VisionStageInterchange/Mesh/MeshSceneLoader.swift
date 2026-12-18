import Foundation
import VisionStageCore

/// Reads 3D files into an ``ImportedScene`` (source space, no IDs). I-06.
///
/// Implementations live where their dependencies are: Model I/O, GLTFKit2 and Assimp loaders
/// are in the `VisionStageMeshImport` package. The app creates them and hands them to the
/// importers that need them, e.g. ``MeshSceneImporter`` for whole files, or the MVR importer for
/// the GLB and 3DS files inside an MVR (through ``MeshLoaderSet``).
///
/// Loaders are synchronous and may be slow on big files; call them off the main actor.
public protocol MeshSceneLoader: Sendable {
    /// The formats this loader reads.
    var formats: [InterchangeFormat] { get }

    /// Loads a file from memory. `fileName` gives the extension and the report's name; formats
    /// that reference sibling files (OBJ `.mtl`, glTF `.bin`, textures) lose those when loaded
    /// from bytes, which the loader reports.
    func loadScene(data: Data, fileName: String, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene

    /// Loads a file on disk (sibling files are found). The default reads the bytes.
    func loadScene(at url: URL, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene
}

extension MeshSceneLoader {
    public func loadScene(at url: URL, format: InterchangeFormat, options: ImportOptions) throws -> ImportedScene {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return try loadScene(data: data, fileName: url.lastPathComponent, format: format, options: options)
    }
}

/// The mesh loaders available to an importer, by format (a later loader for a format wins).
///
/// The MVR importer takes one of these so it can load embedded `.glb` and `.3ds` files with
/// whatever the app registered, without this module depending on GLTFKit2 or Assimp:
///
/// ```swift
/// let loaders = MeshLoaderSet([ModelIOSceneLoader(), GLTFSceneLoader(), AssimpSceneLoader()])
/// let scene = try loaders.loadScene(data: glbBytes, fileName: "truss.glb", options: options)
/// let items = try MeshSceneBuilder.geometry(of: scene, in: &fragment, conversion: …, idKey: […])
/// ```
public struct MeshLoaderSet: Sendable {
    public private(set) var loaders: [any MeshSceneLoader]

    public init(_ loaders: [any MeshSceneLoader] = []) { self.loaders = loaders }

    public mutating func add(_ loader: any MeshSceneLoader) { loaders.append(loader) }

    public var formats: [InterchangeFormat] {
        var seen = Set<String>(), out: [InterchangeFormat] = []
        for f in loaders.flatMap(\.formats) where seen.insert(f.id).inserted { out.append(f) }
        return out
    }

    public func loader(for format: InterchangeFormat) -> (any MeshSceneLoader)? {
        loaders.last { $0.formats.contains { $0.id == format.id } }
    }

    /// The format for a file name by extension, among the formats some loader reads.
    public func format(forFileName fileName: String) -> InterchangeFormat? {
        formats.first { $0.matchesExtension(of: fileName) }
    }

    /// Loads bytes, choosing the format from `format` or the file name's extension.
    public func loadScene(data: Data, fileName: String, format: InterchangeFormat? = nil,
                          options: ImportOptions = ImportOptions()) throws -> ImportedScene {
        guard let chosen = format ?? self.format(forFileName: fileName) else {
            throw InterchangeError.unrecognizedFormat(fileName: fileName)
        }
        guard let loader = loader(for: chosen) else { throw InterchangeError.noImporter(formatID: chosen.id) }
        return try loader.loadScene(data: data, fileName: fileName, format: chosen, options: options)
    }
}
