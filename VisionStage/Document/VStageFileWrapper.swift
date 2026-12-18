//
//  VStageFileWrapper.swift
//  VisionStage
//
//  Maps a `.vstage` package (VisionStageCore's in-memory `VStageFileContents`, a path → bytes
//  map) onto a directory `FileWrapper` and back (card F-08). Foundation only, so it can be
//  checked on a Mac.
//

import Foundation
import VisionStageCore

nonisolated enum VStageFileWrapper {
    enum MappingError: Error, Equatable {
        /// The document is a plain file, not a package directory.
        case notADirectory
    }

    /// Every regular file under `wrapper`, keyed by its path inside the package
    /// (`manifest.json`, `meshes/<id>.vsmesh` …). Symbolic links are ignored.
    static func contents(of wrapper: FileWrapper) throws -> VStageFileContents {
        guard wrapper.isDirectory else { throw MappingError.notADirectory }
        var files: [String: Data] = [:]
        func walk(_ directory: FileWrapper, prefix: String) {
            for (name, child) in directory.fileWrappers ?? [:] {
                let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if child.isDirectory {
                    walk(child, prefix: path)
                } else if child.isRegularFile, let data = child.regularFileContents {
                    files[path] = data
                }
            }
        }
        walk(wrapper, prefix: "")
        return VStageFileContents(files: files)
    }

    /// A directory wrapper holding `contents`: one nested directory wrapper per folder and one
    /// regular-file wrapper per file.
    static func wrapper(for contents: VStageFileContents) -> FileWrapper {
        final class Folder {
            var files: [String: Data] = [:]
            var folders: [String: Folder] = [:]
            func wrapper() -> FileWrapper {
                var children: [String: FileWrapper] = [:]
                for (name, data) in files {
                    let file = FileWrapper(regularFileWithContents: data)
                    file.preferredFilename = name
                    children[name] = file
                }
                for (name, folder) in folders {
                    let dir = folder.wrapper()
                    dir.preferredFilename = name
                    children[name] = dir
                }
                return FileWrapper(directoryWithFileWrappers: children)
            }
        }
        let root = Folder()
        for path in contents.sortedPaths {
            var parts = path.split(separator: "/").map(String.init)
            guard let fileName = parts.popLast() else { continue }
            var folder = root
            for part in parts {
                if let next = folder.folders[part] {
                    folder = next
                } else {
                    let next = Folder()
                    folder.folders[part] = next
                    folder = next
                }
            }
            folder.files[fileName] = contents.files[path]
        }
        return root.wrapper()
    }
}
