import Foundation

/// Where a render job is (shown in the app's progress bar).
public struct RenderProgress: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        case starting, loadingScene, preparingRenderer, rendering, denoising, saving, finished
    }
    public var phase: Phase
    /// 0…1 over the whole job.
    public var fraction: Double
    public var sample: Int?
    public var totalSamples: Int?
    /// The helper's own status text (for example "Loading render kernels").
    public var message: String

    public init(phase: Phase, fraction: Double, sample: Int? = nil, totalSamples: Int? = nil, message: String = "") {
        self.phase = phase; self.fraction = fraction; self.sample = sample; self.totalSamples = totalSamples
        self.message = message
    }
}

/// Reads the driver script's stdout, one line at a time. The script prints
/// `VSRENDER {json}` lines: `{"event":"phase","phase":"import"}`, `{"event":"stats","text":"…"}`
/// (Cycles' status line from `bpy.app.handlers.render_stats`), `{"event":"done","path":"…"}` and
/// `{"event":"error","message":"…"}`. Everything else (Blender's own log) is kept for the error
/// report but not parsed.
public struct RenderProgressParser: Sendable {
    public enum Event: Sendable, Equatable {
        case progress(RenderProgress)
        case done(path: String, seconds: Double?)
        case failed(String)
    }

    public static let prefix = "VSRENDER "

    /// Share of the bar before sampling starts (loading and kernel preparation), and after it.
    static let setupShare = 0.1, finishShare = 0.05

    public private(set) var last = RenderProgress(phase: .starting, fraction: 0, message: "Starting")

    public init() {}

    /// The event for one line of output, or nil when the line is not ours or changes nothing.
    public mutating func parse(line: String) -> Event? {
        guard line.hasPrefix(Self.prefix),
              let data = line.dropFirst(Self.prefix.count).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["event"] as? String else { return nil }
        switch event {
        case "phase":
            let name = object["phase"] as? String ?? ""
            let phase: RenderProgress.Phase = switch name {
            case "import", "scene": .loadingScene
            case "render": .preparingRenderer
            case "save": .saving
            default: last.phase
            }
            let message = object["message"] as? String ?? last.message
            last = RenderProgress(phase: phase, fraction: max(last.fraction, phase == .saving ? 1 - Self.finishShare : 0.02),
                                  sample: last.sample, totalSamples: last.totalSamples, message: message)
            return .progress(last)
        case "stats":
            guard let text = object["text"] as? String else { return nil }
            return update(stats: text).map(Event.progress)
        case "done":
            last = RenderProgress(phase: .finished, fraction: 1, sample: last.sample, totalSamples: last.totalSamples,
                                  message: "Done")
            return .done(path: object["path"] as? String ?? "", seconds: object["seconds"] as? Double)
        case "error":
            return .failed(object["message"] as? String ?? "The renderer reported an error.")
        default:
            return nil
        }
    }

    /// Reads a Cycles status line such as `Remaining: 00:12.69 | Mem: 5829M | Sample 12/64`,
    /// `Mem: 1M | Loading render kernels (may take a few minutes the first time)` or `… | Denoising`.
    mutating func update(stats text: String) -> RenderProgress? {
        let fields = text.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        let status = fields.last(where: { !$0.hasPrefix("Mem:") && !$0.hasPrefix("Remaining:") && !$0.hasPrefix("Time:") })
            ?? fields.last ?? text
        var next = last
        next.message = status
        if let range = status.range(of: #"Sample (\d+)/(\d+)"#, options: .regularExpression) {
            let numbers = status[range].dropFirst("Sample ".count).split(separator: "/").compactMap { Int($0) }
            if numbers.count == 2, numbers[1] > 0 {
                next.phase = .rendering
                next.sample = numbers[0]; next.totalSamples = numbers[1]
                let f = Double(min(numbers[0], numbers[1])) / Double(numbers[1])
                next.fraction = Self.setupShare + f * (1 - Self.setupShare - Self.finishShare)
            }
        } else if status.localizedCaseInsensitiveContains("kernel") || status.localizedCaseInsensitiveContains("compil") {
            // "Loading render kernels" / "Loading denoising kernels (may take a few minutes the first time)".
            next.phase = .preparingRenderer
        } else if status.hasPrefix("Denois") {
            next.phase = .denoising
        } else if status.hasPrefix("Finished") {
            next.phase = .saving
            next.fraction = max(next.fraction, 1 - Self.finishShare)
        } else if next.phase == .starting || next.phase == .loadingScene {
            next.phase = .preparingRenderer
        }
        next.fraction = max(next.fraction, last.fraction)
        guard next != last else { return nil }
        last = next
        return next
    }
}
