import Foundation

/// One edit of a ``StageDocument``. Every change the app makes goes through a command, so it can
/// be undone, redone, coalesced, autosaved and (later) sent to collaborators or scripted.
///
/// Contract for implementers:
/// - ``apply(to:)`` either succeeds and returns the **exact** inverse (applying it restores a
///   document equal to the one before), or throws and leaves the document **unchanged**.
/// - The returned ``DocumentChange`` lists everything that changed (see its documentation).
/// - Commands are values (`Sendable`); they capture IDs and values, never references to a document.
///   Anything random (new IDs) is chosen when the command is created, so redo reproduces it.
public protocol DocumentCommand: Sendable {
    /// A short user-facing name, used for "Undo <name>" menu items.
    var actionName: String { get }
    func apply(to document: inout StageDocument) throws -> AppliedCommand
}

/// The result of applying a command: its inverse and what it changed.
public struct AppliedCommand: Sendable {
    public var inverse: any DocumentCommand
    public var change: DocumentChange

    public init(inverse: any DocumentCommand, change: DocumentChange) {
        self.inverse = inverse; self.change = change
    }
}

/// A command that can absorb a later command of the same sort into one (used to coalesce drags
/// and slider scrubs into a single undo step without keeping every intermediate sample).
public protocol CoalescibleCommand: DocumentCommand {
    /// One command equivalent to applying `self` and then `next`, or nil if they cannot be merged.
    func coalesced(with next: any DocumentCommand) -> (any DocumentCommand)?
}

/// Errors raised by commands (document errors from the structural methods pass through unchanged).
public enum CommandError: Error, Equatable, Sendable {
    case emptySelection
    case notAGroup(NodeID)
    case notParametric(NodeID)
    case unknownLayer(LayerID)
    case unknownClass(ClassID)
    /// The nodes to group live in different containers (scene and a symbol, or two symbols).
    case mixedContainers
    /// A command failed and rolling back its partial work failed too; the document may be
    /// inconsistent. Indicates a bug in a command's inverse.
    case rollbackFailed(String)
}

/// Several commands applied in order as one; its inverse applies the inverses in reverse order.
/// If one sub-command throws, the ones already applied are rolled back, so the whole is atomic.
public struct CompositeCommand: DocumentCommand {
    public var actionName: String
    public var commands: [any DocumentCommand]

    public init(_ actionName: String, _ commands: [any DocumentCommand]) {
        self.actionName = actionName; self.commands = commands
    }

    public func apply(to document: inout StageDocument) throws -> AppliedCommand {
        try CommandRecorder.run(actionName, on: &document) { doc, recorder in
            for command in commands { try recorder.apply(command, to: &doc) }
        }
    }
}

/// Applies sub-commands, collects their inverses and changes, and rolls back on failure.
/// Higher-level commands (delete, group, ungroup) are written as a sequence of primitive
/// commands through this, so their inverse is exact by construction.
struct CommandRecorder {
    private(set) var inverses: [any DocumentCommand] = []
    private(set) var change = DocumentChange()

    mutating func apply(_ command: any DocumentCommand, to document: inout StageDocument) throws {
        let applied = try command.apply(to: &document)
        inverses.append(applied.inverse)
        change.formThen(applied.change)
    }

    /// Runs `body`; on success returns a composite inverse, on failure undoes what `body` applied.
    static func run(_ actionName: String, on document: inout StageDocument,
                    _ body: (inout StageDocument, inout CommandRecorder) throws -> Void) throws -> AppliedCommand {
        var recorder = CommandRecorder()
        do {
            try body(&document, &recorder)
        } catch {
            for inverse in recorder.inverses.reversed() {
                do { _ = try inverse.apply(to: &document) } catch let rollbackError {
                    throw CommandError.rollbackFailed("\(actionName): \(rollbackError) while undoing after \(error)")
                }
            }
            throw error
        }
        return AppliedCommand(inverse: CompositeCommand(actionName, recorder.inverses.reversed()), change: recorder.change)
    }
}
