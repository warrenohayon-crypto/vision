import Foundation

/// A progress update from an importer or exporter.
public struct InterchangeProgress: Sendable, Equatable {
    /// 0…1 for the whole operation.
    public var fractionCompleted: Double
    /// Short user-facing phase, e.g. "Reading meshes".
    public var phase: String

    public init(fractionCompleted: Double, phase: String) {
        self.fractionCompleted = fractionCompleted; self.phase = phase
    }
}

/// Passed to importers and exporters to report progress and to check for cancellation.
///
/// Cancellation is Swift task cancellation: cancel the `Task` running the import, and the next
/// ``report(_:phase:)`` or ``checkCancellation()`` throws `CancellationError`. Long loops must
/// call one of them regularly (every few thousand items), so a cancel takes effect quickly.
///
/// The handler may be called from any thread and often (it is not throttled); a UI should hop to
/// the main actor and coalesce.
public struct ProgressReporter: Sendable {
    private let handler: (@Sendable (InterchangeProgress) -> Void)?
    private let lower: Double
    private let upper: Double

    public init(_ handler: @escaping @Sendable (InterchangeProgress) -> Void) {
        self.handler = handler; self.lower = 0; self.upper = 1
    }

    private init(handler: (@Sendable (InterchangeProgress) -> Void)?, lower: Double, upper: Double) {
        self.handler = handler; self.lower = lower; self.upper = upper
    }

    /// Reports nothing; still checks cancellation.
    public static let none = ProgressReporter(handler: nil, lower: 0, upper: 1)

    /// Reports `fraction` (0…1, clamped) of this reporter's share, then throws if cancelled.
    public func report(_ fraction: Double, phase: String) throws {
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        handler?(InterchangeProgress(fractionCompleted: lower + (upper - lower) * f, phase: phase))
        try Task.checkCancellation()
    }

    /// Throws `CancellationError` if the task running the import has been cancelled.
    public func checkCancellation() throws {
        try Task.checkCancellation()
    }

    /// A reporter for one phase that maps its 0…1 onto `range` (a part of this reporter's 0…1),
    /// e.g. `progress.subrange(0.2...0.9)` for parsing meshes inside a whole MVR import.
    public func subrange(_ range: ClosedRange<Double>) -> ProgressReporter {
        let a = min(max(range.lowerBound, 0), 1), b = min(max(range.upperBound, 0), 1)
        return ProgressReporter(handler: handler, lower: lower + (upper - lower) * a, upper: lower + (upper - lower) * b)
    }
}
