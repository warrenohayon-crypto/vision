import Foundation

/// The JSON trees and files of a package while it is being migrated. Steps edit them in place.
///
/// Migrations run on the raw JSON (from `JSONSerialization`), **before** decoding, because a
/// model change such as a new non-optional field makes the old JSON undecodable.
public struct VStageMigrationContext {
    /// `manifest.json` as a JSON object. The migrator updates `formatVersion` after each step.
    public var manifest: [String: Any]
    /// `document.json` as a JSON object.
    public var document: [String: Any]
    /// Every other file of the package by relative path (meshes, textures, GDTF). A step may
    /// rewrite, add or remove files; it must keep the manifest's file lists in step.
    public var files: [String: Data]

    public init(manifest: [String: Any], document: [String: Any], files: [String: Data]) {
        self.manifest = manifest; self.document = document; self.files = files
    }
}

/// One step that upgrades a package from `fromVersion` to `fromVersion + 1`.
public struct VStageMigration: Sendable {
    public let fromVersion: Int
    public let apply: @Sendable (inout VStageMigrationContext) throws -> Void

    public init(from fromVersion: Int, _ apply: @escaping @Sendable (inout VStageMigrationContext) throws -> Void) {
        self.fromVersion = fromVersion; self.apply = apply
    }
}

/// The migration hook: steps keyed on the format version they upgrade from.
///
/// To change the format: bump ``VStageFormat/currentVersion`` to N+1, add a step `from: N` to
/// ``standard``, check in an untouched version-N fixture under `Tests/Fixtures/`, and add a test
/// that loads it. Never edit an old fixture.
public struct VStageMigrations: Sendable {
    public private(set) var steps: [Int: VStageMigration]

    public init(_ steps: [VStageMigration] = []) {
        self.steps = Dictionary(steps.map { ($0.fromVersion, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// The migrations this build ships. Version 1 is the first format, so there are none yet.
    public static let standard = VStageMigrations([])

    public mutating func register(_ step: VStageMigration) { steps[step.fromVersion] = step }

    /// Runs the steps from `version` up to `target`. Throws if a step is missing or fails.
    func migrate(_ context: inout VStageMigrationContext, from version: Int, to target: Int = VStageFormat.currentVersion) throws {
        var v = version
        while v < target {
            guard let step = steps[v] else { throw VStageError.noMigration(fromVersion: v) }
            do {
                try step.apply(&context)
            } catch let error as VStageError {
                throw error
            } catch {
                throw VStageError.migrationFailed(fromVersion: v, String(describing: error))
            }
            v += 1
            context.manifest["formatVersion"] = v
        }
    }
}
