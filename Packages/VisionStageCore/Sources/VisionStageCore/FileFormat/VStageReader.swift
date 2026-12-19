import Foundation

/// Reads `.vstage` packages, migrating older format versions first.
///
/// It throws only when nothing sensible can be returned: no or unreadable manifest, an unknown
/// or newer format, a failed migration, or an undecodable `document.json`. Everything else
/// (missing or corrupt mesh files, checksum mismatches, missing textures or GDTF files, values
/// repaired by ``StageDocument/sanitizeNumbers()``, and every ``StageDocument/validate()`` issue)
/// comes back as ``VStageReadResult/problems`` alongside the document, which holds whatever could
/// be loaded.
public struct VStageReader: Sendable {
    public var migrations: VStageMigrations

    public init(migrations: VStageMigrations = .standard) { self.migrations = migrations }

    /// Reads a package directory from disk.
    public func read(contentsOf url: URL) throws -> VStageReadResult {
        try read(Self.loadFiles(at: url))
    }

    /// Reads a package from its files (e.g. from a directory `FileWrapper`).
    public func read(_ contents: VStageFileContents) throws -> VStageReadResult {
        var files = contents.files
        guard let rawManifest = files[VStageFormat.manifestPath] else { throw VStageError.missingManifest }

        // Peek at the format and version with JSONSerialization, so an old manifest whose shape
        // has changed can still be migrated.
        guard let manifestObject = (try? JSONSerialization.jsonObject(with: rawManifest)) as? [String: Any] else {
            throw VStageError.unreadableManifest("manifest.json is not a JSON object")
        }
        let format = manifestObject["format"] as? String ?? ""
        guard format == VStageFormat.formatIdentifier else { throw VStageError.unsupportedFormat(format) }
        guard let version = manifestObject["formatVersion"] as? Int else {
            throw VStageError.unreadableManifest("formatVersion is missing or not an integer")
        }
        guard version <= VStageFormat.currentVersion else { throw VStageError.newerFormatVersion(version) }
        guard version >= 0 else { throw VStageError.unreadableManifest("formatVersion \(version)") }

        let documentPath = manifestObject["document"] as? String ?? VStageFormat.documentPath
        guard var rawDocument = files[documentPath] else { throw VStageError.missingDocument(documentPath) }
        var manifestData = rawManifest

        if version < VStageFormat.currentVersion {
            guard let documentObject = (try? JSONSerialization.jsonObject(with: rawDocument)) as? [String: Any] else {
                throw VStageError.unreadableDocument("\(documentPath) is not a JSON object")
            }
            var others = files
            others[VStageFormat.manifestPath] = nil
            others[documentPath] = nil
            var context = VStageMigrationContext(manifest: manifestObject, document: documentObject, files: others)
            try migrations.migrate(&context, from: version)
            do {
                manifestData = try JSONSerialization.data(withJSONObject: context.manifest, options: [.sortedKeys])
                rawDocument = try JSONSerialization.data(withJSONObject: context.document, options: [.sortedKeys])
            } catch {
                throw VStageError.migrationFailed(fromVersion: version, "result is not valid JSON: \(error)")
            }
            files = context.files
        }

        let manifest: VStageManifest
        do { manifest = try VStageJSON.decoder().decode(VStageManifest.self, from: manifestData) } catch {
            throw VStageError.unreadableManifest(String(describing: error))
        }
        var document: StageDocument
        do { document = try VStageJSON.decoder().decode(StageDocument.self, from: rawDocument) } catch {
            throw VStageError.unreadableDocument(String(describing: error))
        }

        var problems: [VStageReadProblem] = []
        var listed: Set<String> = [VStageFormat.manifestPath, documentPath, manifest.document]

        // Meshes: anything inline in document.json (hand-made files) stays; files are added to it.
        for entry in manifest.meshes {
            listed.insert(entry.path)
            guard let expectedID = MeshID(uuidString: entry.name) else { problems.append(.meshIDMismatch(path: entry.path)); continue }
            guard let data = files[entry.path] else { problems.append(.missingFile(entry.path)); continue }
            if CRC32.hex(data) != entry.crc32.lowercased() { problems.append(.checksumMismatch(entry.path)) }
            let mesh: StageMesh
            do { mesh = try MeshBinary.decode(data) } catch {
                problems.append(.unreadableMesh(path: entry.path, reason: String(describing: error))); continue
            }
            guard mesh.id == expectedID else { problems.append(.meshIDMismatch(path: entry.path)); continue }
            guard document.meshes.insertNew(mesh) else { problems.append(.duplicateMesh(mesh.id)); continue }
        }

        func resources(_ entries: [VStageManifest.FileEntry]) -> [String: Data] {
            var map: [String: Data] = [:]
            for entry in entries {
                listed.insert(entry.path)
                guard VStageFormat.isValidResourceName(entry.name) else { problems.append(.invalidResourceName(entry.name)); continue }
                guard let data = files[entry.path] else { problems.append(.missingFile(entry.path)); continue }
                if CRC32.hex(data) != entry.crc32.lowercased() { problems.append(.checksumMismatch(entry.path)) }
                map[entry.name] = data
            }
            return map
        }
        let textures = resources(manifest.textures)
        let storedGDTF = resources(manifest.gdtf)
        // Stored GDTF names are keyed back by the fixture types' file names (the writer made
        // unsafe ones safe: ``VStageFormat/gdtfResourceName(forFileName:)``). A file no type names
        // keeps its stored name.
        var gdtfFiles: [String: Data] = [:]
        var claimed = Set<String>()
        for type in document.fixtureTypes.sortedByID where !type.fileName.isEmpty {
            let stored = VStageFormat.gdtfResourceName(forFileName: type.fileName)
            if let data = storedGDTF[stored] { gdtfFiles[type.fileName] = data; claimed.insert(stored) }
        }
        for (name, data) in storedGDTF where !claimed.contains(name) && gdtfFiles[name] == nil { gdtfFiles[name] = data }

        for path in files.keys.sorted() where !listed.contains(path) { problems.append(.unlistedFile(path)) }

        // Files the document names but the package does not hold.
        var missing: [String] = []
        for material in document.materials.sortedByID {
            for name in [material.baseColorTexture, material.normalTexture].compactMap({ $0 }) where textures[name] == nil {
                missing.append("\(VStageFormat.texturesDirectory)/\(name)")
            }
        }
        for type in document.fixtureTypes.sortedByID where !type.fileName.isEmpty && gdtfFiles[type.fileName] == nil {
            missing.append("\(VStageFormat.gdtfDirectory)/\(type.fileName)")
        }
        var seenMissing = Set<String>()
        for path in missing where seenMissing.insert(path).inserted { problems.append(.missingResource(path)) }

        // Values that would trap the plan or the renderer (a file saved with NaN or 1e308 by an
        // older build) are repaired here and reported, so the document still opens.
        problems += document.sanitizeNumbers().map(VStageReadProblem.repaired)
        problems += document.validate().map(VStageReadProblem.validation)

        return VStageReadResult(package: VStagePackage(document: document, textures: textures, gdtfFiles: gdtfFiles),
                                manifest: manifest, problems: problems, originalFormatVersion: version)
    }

    /// Loads every regular, non-hidden file of a package directory into memory.
    public static func loadFiles(at url: URL) throws -> VStageFileContents {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw VStageError.fileSystem("no file at \(url.path)")
        }
        guard isDirectory.boolValue else { throw VStageError.fileSystem("\(url.lastPathComponent) is not a package directory") }

        var files: [String: Data] = [:]
        func walk(_ directory: URL, prefix: String) throws {
            for name in try fm.contentsOfDirectory(atPath: directory.path).sorted() where !name.hasPrefix(".") {
                let child = directory.appendingPathComponent(name)
                let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
                var childIsDirectory: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &childIsDirectory) else { continue }
                if childIsDirectory.boolValue {
                    try walk(child, prefix: relative)
                } else {
                    files[relative] = try Data(contentsOf: child)
                }
            }
        }
        do { try walk(url, prefix: "") } catch { throw VStageError.fileSystem(String(describing: error)) }
        return VStageFileContents(files: files)
    }
}
