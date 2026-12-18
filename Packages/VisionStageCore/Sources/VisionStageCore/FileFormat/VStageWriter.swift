import Foundation

/// Writes `.vstage` packages (format ``VStageFormat/currentVersion``). Output is deterministic:
/// the same package value and `appVersion` always give byte-identical files.
public struct VStageWriter: Sendable {
    /// Written to the manifest for information. Keep it out of anything you compare byte-for-byte.
    public var appVersion: String

    public init(appVersion: String = "unknown") { self.appVersion = appVersion }

    /// Encodes the package to its files (relative path → bytes). Pure: touches no file system.
    public func fileContents(of package: VStagePackage) throws -> VStageFileContents {
        var files: [String: Data] = [:]

        var meshEntries: [VStageManifest.FileEntry] = []
        for mesh in package.document.meshes.sortedByID {
            let data: Data
            do { data = try MeshBinary.encode(mesh) } catch { throw VStageError.cannotEncode("mesh \(mesh.id): \(error)") }
            let path = VStageFormat.meshPath(for: mesh.id)
            files[path] = data
            meshEntries.append(.init(name: mesh.id.uuidString, path: path, byteCount: data.count, crc32: CRC32.hex(data)))
        }

        func resources(_ map: [String: Data], in directory: String) throws -> [VStageManifest.FileEntry] {
            try map.keys.sorted().map { name in
                guard VStageFormat.isValidResourceName(name) else { throw VStageError.invalidResourceName(name) }
                let data = map[name]!
                let path = "\(directory)/\(name)"
                files[path] = data
                return .init(name: name, path: path, byteCount: data.count, crc32: CRC32.hex(data))
            }
        }
        let textureEntries = try resources(package.textures, in: VStageFormat.texturesDirectory)
        let gdtfEntries = try resources(package.gdtfFiles, in: VStageFormat.gdtfDirectory)

        var document = package.document
        document.meshes = IDTable()
        do {
            files[VStageFormat.documentPath] = try VStageJSON.encoder(pretty: false).encode(document)
            let manifest = VStageManifest(appVersion: appVersion, units: document.units,
                                          meshes: meshEntries, textures: textureEntries, gdtf: gdtfEntries)
            var manifestData = try VStageJSON.encoder(pretty: true).encode(manifest)
            manifestData.append(0x0A)
            files[VStageFormat.manifestPath] = manifestData
        } catch {
            throw VStageError.cannotEncode(String(describing: error))
        }
        return VStageFileContents(files: files)
    }

    /// Writes the package to `url` (a `.vstage` directory). The package is built in a temporary
    /// sibling directory and then swapped in, so a failed save leaves the old file intact and
    /// files of deleted meshes do not linger.
    public func write(_ package: VStagePackage, to url: URL) throws {
        try Self.write(try fileContents(of: package), to: url)
    }

    /// Puts already-encoded contents on disk at `url` (see ``write(_:to:)``).
    public static func write(_ contents: VStageFileContents, to url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        let temp = parent.appendingPathComponent(".\(url.lastPathComponent).saving-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            for path in contents.sortedPaths {
                let fileURL = temp.appendingPathComponent(path)
                try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.files[path]!.write(to: fileURL)
            }
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw VStageError.fileSystem(String(describing: error))
        }
    }
}
