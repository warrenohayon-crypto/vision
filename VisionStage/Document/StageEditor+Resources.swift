//
//  StageEditor+Resources.swift
//  VisionStage
//
//  The package's resource files held by the editor (card D1-02): LED wall content added from
//  Files, what of it a save writes, and file copies for the renderer. Like the GDTF library
//  (I-08b), additive and outside the undo history. UI-free.
//

import Foundation
import VisionStageCore

extension StageEditor {
    /// Keeps a resource file's bytes under `name` (a new name: see ``uniqueResourceName(for:data:)``).
    func storeResource(_ data: Data, as name: String) {
        resourceLibrary[name] = data
    }

    /// A resource name for a new file: `led-<name>` with a safe file name (resource names have no
    /// folders), numbered when a different file already has that name. The same bytes under the
    /// same name reuse it.
    func uniqueResourceName(for fileName: String, data: Data) -> String {
        let safe = Self.safeResourceFileName(fileName)
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var n = 1
        while true {
            let candidate = "led-" + (n == 1 ? safe : "\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            guard let existing = resourceLibrary[candidate] else { return candidate }
            if existing == data { return candidate }
            n += 1
        }
    }

    /// The resource files that belong in `document`'s package: every file of the opened package,
    /// plus each held file a wall of `document` (or of one of its symbols) shows. Content only an
    /// undone edit referenced is left out.
    func resourceFiles(for document: StageDocument) -> [String: Data] {
        Self.resourceFiles(for: document, library: resourceLibrary, opened: openedResourceNames)
    }

    /// ``resourceFiles(for:)`` on any thread, from a copy of the library.
    nonisolated static func resourceFiles(for document: StageDocument, library: [String: Data], opened: Set<String>) -> [String: Data] {
        pick(opened.union(ledContentNames(in: document)), from: library)
    }

    /// The files of `library` named in `names`.
    nonisolated static func pick(_ names: Set<String>, from library: [String: Data]) -> [String: Data] {
        var files: [String: Data] = [:]
        for name in names { if let data = library[name] { files[name] = data } }
        return files
    }

    /// The content names walls of `document` show, scene and symbol nodes alike.
    nonisolated static func ledContentNames(in document: StageDocument) -> Set<String> {
        var names = Set<String>()
        for node in document.nodes {
            if let p = node.kind.parametric, LEDWallParameters.isParametricWall(p),
               let name = p.parameters[LEDWallParameters.Key.content]?.stringValue {
                names.insert(name)
            }
        }
        return names
    }

    /// A file name safe inside the package: the last path component, without control or path
    /// characters, never empty or hidden.
    nonisolated static func safeResourceFileName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = String(last.unicodeScalars.filter { !banned.contains($0) }).trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned.hasPrefix(".") { return "content" + cleaned }
        return cleaned
    }

    /// A file URL for the renderer to read a resource from (a copy in the caches folder, written
    /// on first use), nil when the library has no such file.
    func resourceURL(_ name: String) -> URL? {
        guard let data = resourceLibrary[name] else { return nil }
        let folder: URL
        if let resourceCacheFolder {
            folder = resourceCacheFolder
        } else {
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("VisionStageResources", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            resourceCacheFolder = folder
        }
        let url = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                return nil
            }
        }
        return url
    }
}
