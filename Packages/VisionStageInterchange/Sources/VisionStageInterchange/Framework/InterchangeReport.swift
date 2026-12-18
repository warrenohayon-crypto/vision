import Foundation
import simd

/// What happened to one piece of source content.
public enum ConversionOutcome: String, Sendable, Codable, CaseIterable {
    /// Converted faithfully (a fixture with its patch, a layer, a mesh).
    case converted
    /// Kept, but not exactly (a SPLINE drawn as a polyline, HATCH as its outline, text font).
    case approximated
    /// Dropped (an unsupported entity, a missing referenced file).
    case lost
}

/// The import report (PLAN §3.7): what was converted, approximated and lost, with counts per
/// category and a capped list of per-item messages, plus notes on the decisions the importer made
/// (units, up-axis, recentring) and the bounds of the result.
///
/// Categories are short, stable strings chosen by the importer, e.g. `fixture`, `layer`,
/// `mesh`, `entity.SPLINE`. Counts are exact; messages are capped per category
/// (``maxMessagesPerCategory``) because a DXF can have 200,000 entities of one kind.
public struct InterchangeReport: Sendable, Equatable, Codable {
    public struct Tally: Sendable, Equatable, Codable {
        public var converted: Int = 0
        public var approximated: Int = 0
        public var lost: Int = 0

        public init(converted: Int = 0, approximated: Int = 0, lost: Int = 0) {
            self.converted = converted; self.approximated = approximated; self.lost = lost
        }

        public var total: Int { converted + approximated + lost }

        public subscript(outcome: ConversionOutcome) -> Int {
            get {
                switch outcome {
                case .converted: converted
                case .approximated: approximated
                case .lost: lost
                }
            }
            set {
                switch outcome {
                case .converted: converted = newValue
                case .approximated: approximated = newValue
                case .lost: lost = newValue
                }
            }
        }

        static func + (lhs: Tally, rhs: Tally) -> Tally {
            Tally(converted: lhs.converted + rhs.converted, approximated: lhs.approximated + rhs.approximated, lost: lhs.lost + rhs.lost)
        }
    }

    /// One per-item message (why something was approximated or lost, or a converted item worth naming).
    public struct Message: Sendable, Equatable, Codable {
        public var outcome: ConversionOutcome
        public var category: String
        public var text: String
        /// Where in the source: an MVR UUID, a DXF handle or line number, a file name.
        public var sourceReference: String?

        public init(outcome: ConversionOutcome, category: String, text: String, sourceReference: String? = nil) {
            self.outcome = outcome; self.category = category; self.text = text; self.sourceReference = sourceReference
        }
    }

    /// A note about the import as a whole (units chosen, mesh recentred, suspicious scale …).
    public struct Note: Sendable, Equatable, Codable {
        public enum Severity: String, Sendable, Codable { case info, warning }
        public var severity: Severity
        public var text: String

        public init(_ severity: Severity, _ text: String) {
            self.severity = severity; self.text = text
        }
    }

    /// The format's ``InterchangeFormat/id``.
    public var formatID: String
    /// The file name shown to the user.
    public var sourceName: String
    public private(set) var tallies: [String: Tally]
    public private(set) var messages: [Message]
    /// Messages not kept because their category hit ``maxMessagesPerCategory``.
    public private(set) var droppedMessageCount: Int
    public var notes: [Note]
    /// The units and up-axis the importer used and where each came from.
    public var sourceSpace: ResolvedSourceSpace?
    /// Bounds of the imported scene in model space (metres, Z up), for the "is the size right?" readout.
    public var bounds: ModelBounds?
    public var maxMessagesPerCategory: Int

    private var messageCounts: [String: Int]

    public init(formatID: String, sourceName: String, maxMessagesPerCategory: Int = 50) {
        self.formatID = formatID; self.sourceName = sourceName
        self.tallies = [:]; self.messages = []; self.droppedMessageCount = 0; self.notes = []
        self.sourceSpace = nil; self.bounds = nil
        self.maxMessagesPerCategory = maxMessagesPerCategory
        self.messageCounts = [:]
    }

    // MARK: Recording

    /// Counts `count` items of `category` with an outcome and, optionally, keeps one message about them.
    public mutating func record(_ outcome: ConversionOutcome, _ category: String, count: Int = 1,
                                message: String? = nil, source: String? = nil) {
        precondition(count >= 0, "negative count")
        tallies[category, default: Tally()][outcome] += count
        guard let message else { return }
        let kept = messageCounts[category, default: 0]
        if kept < maxMessagesPerCategory {
            messages.append(Message(outcome: outcome, category: category, text: message, sourceReference: source))
            messageCounts[category] = kept + 1
        } else {
            droppedMessageCount += 1
        }
    }

    public mutating func converted(_ category: String, count: Int = 1, message: String? = nil, source: String? = nil) {
        record(.converted, category, count: count, message: message, source: source)
    }

    public mutating func approximated(_ category: String, count: Int = 1, message: String? = nil, source: String? = nil) {
        record(.approximated, category, count: count, message: message, source: source)
    }

    public mutating func lost(_ category: String, count: Int = 1, message: String? = nil, source: String? = nil) {
        record(.lost, category, count: count, message: message, source: source)
    }

    public mutating func note(_ text: String, severity: Note.Severity = .info) {
        notes.append(Note(severity, text))
    }

    /// Folds in a nested report (e.g. each GDTF inside an MVR). Categories are prefixed with
    /// `prefix` when given (`gdtf.` + `geometry`).
    public mutating func merge(_ other: InterchangeReport, categoryPrefix prefix: String = "") {
        for (category, tally) in other.tallies.sorted(by: { $0.key < $1.key }) {
            tallies[prefix + category, default: Tally()] = tallies[prefix + category, default: Tally()] + tally
        }
        for message in other.messages {
            let category = prefix + message.category
            let kept = messageCounts[category, default: 0]
            if kept < maxMessagesPerCategory {
                var m = message
                m.category = category
                messages.append(m)
                messageCounts[category] = kept + 1
            } else {
                droppedMessageCount += 1
            }
        }
        droppedMessageCount += other.droppedMessageCount
        notes += other.notes
    }

    // MARK: Reading

    public func tally(_ category: String) -> Tally { tallies[category] ?? Tally() }

    /// Sum over all categories.
    public var totals: Tally { tallies.values.reduce(Tally(), +) }

    public func count(_ outcome: ConversionOutcome) -> Int { totals[outcome] }

    /// Categories sorted by name, for display.
    public var categories: [String] { tallies.keys.sorted() }

    public func messages(for outcome: ConversionOutcome) -> [Message] { messages.filter { $0.outcome == outcome } }

    public var warnings: [Note] { notes.filter { $0.severity == .warning } }

    /// True if nothing was approximated or lost and there are no warnings.
    public var isClean: Bool { totals.approximated == 0 && totals.lost == 0 && warnings.isEmpty }

    /// One line, e.g. "120 converted, 3 approximated, 1 lost".
    public var summary: String {
        let t = totals
        return "\(t.converted) converted, \(t.approximated) approximated, \(t.lost) lost"
    }
}

public typealias ImportReport = InterchangeReport
public typealias ExportReport = InterchangeReport

/// An axis-aligned box in model space (metres).
public struct ModelBounds: Sendable, Equatable, Codable {
    public var min: SIMD3<Double>
    public var max: SIMD3<Double>

    public init(min: SIMD3<Double>, max: SIMD3<Double>) {
        self.min = min; self.max = max
    }

    /// The bounds of some points, or nil if there are none.
    public init?<S: Sequence>(points: S) where S.Element == SIMD3<Double> {
        var it = points.makeIterator()
        guard let first = it.next() else { return nil }
        var lo = first, hi = first
        while let p = it.next() { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        self.init(min: lo, max: hi)
    }

    public var size: SIMD3<Double> { max - min }
    public var centre: SIMD3<Double> { (min + max) / 2 }

    public func union(_ other: ModelBounds) -> ModelBounds {
        ModelBounds(min: simd_min(min, other.min), max: simd_max(max, other.max))
    }

    public mutating func formUnion(_ other: ModelBounds) { self = union(other) }

    public var corners: [SIMD3<Double>] {
        [SIMD3(min.x, min.y, min.z), SIMD3(max.x, min.y, min.z), SIMD3(min.x, max.y, min.z), SIMD3(max.x, max.y, min.z),
         SIMD3(min.x, min.y, max.z), SIMD3(max.x, min.y, max.z), SIMD3(min.x, max.y, max.z), SIMD3(max.x, max.y, max.z)]
    }
}
