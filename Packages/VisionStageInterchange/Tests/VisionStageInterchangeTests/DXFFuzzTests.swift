import Foundation
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// Opt-in fuzzing of the DXF importer and the plan's tessellation (FIX-A, review-01).
///
///     VISIONSTAGE_DXF_FUZZ=3000 swift test --filter DXFFuzz
///
/// Each iteration mutates a fixture (from `Tests/Fixtures/DXF` and `Repros`) by truncation, bit
/// flips or replacing a numeric value with an extreme one (NaN, ±1e308, 1e19, −1, 2³¹ …), then
/// imports it and checks what ``DXFRobustnessTests/importAndCheck(_:name:)`` checks. Settings:
/// - `VISIONSTAGE_DXF_FUZZ_SEED` (default 1): iterations are reproducible from the seed.
/// - `VISIONSTAGE_DXF_FUZZ_SECONDS` (default 600): time box for the whole run.
/// - `VISIONSTAGE_DXF_FUZZ_DIR` (default a temporary folder): the input being tried is written
///   there as `current.dxf` before each iteration, so a trap leaves it behind; inputs that fail a
///   check are kept as `fail-<iteration>.dxf`. An iteration over 20 s is a hang: the input is kept
///   as `hang-<iteration>.dxf` and the process exits.
@Suite("DXF fuzz (opt-in)")
struct DXFFuzzTests {
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// When the current iteration started; a background thread exits on a hang.
    final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private var started = Date.distantFuture
        private var iteration = 0
        func begin(_ i: Int) { lock.withLock { started = Date(); iteration = i } }
        func end() { lock.withLock { started = .distantFuture } }
        func overdue(after seconds: TimeInterval) -> Int? {
            lock.withLock { Date().timeIntervalSince(started) > seconds ? iteration : nil }
        }
    }

    static let extremes = ["nan", "inf", "-inf", "1e308", "-1e308", "1.7976931348623157e308", "1e19", "-1e19", "-1",
                           "2147483648", "-2147483649", "9223372036854775807", "0", "1e-320", "1e17", "-0", "99999999999"]

    static func mutate(_ data: Data, kind: Int, rng: inout SplitMix64) -> Data {
        var bytes = [UInt8](data)
        guard !bytes.isEmpty else { return data }
        switch kind {
        case 0:   // truncation
            return Data(bytes.prefix(Int.random(in: 0..<bytes.count, using: &rng)))
        case 1:   // bit flips
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                let i = Int.random(in: 0..<bytes.count, using: &rng)
                bytes[i] ^= UInt8(1) << UInt8.random(in: 0...7, using: &rng)
            }
            return Data(bytes)
        default:  // replace numeric values (ASCII files) with extremes
            guard !DXFTokens.isBinary(data) else { return mutate(data, kind: 1, rng: &rng) }
            var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            let numeric = lines.indices.filter { i in
                i % 2 == 1 && Double(lines[i].trimmingCharacters(in: .whitespacesAndNewlines)) != nil
            }
            guard !numeric.isEmpty else { return data }
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                let i = numeric.randomElement(using: &rng)!
                lines[i] = extremes.randomElement(using: &rng)!
            }
            return Data(lines.joined(separator: "\n").utf8)
        }
    }

    @Test func fuzzImporterAndPlan() throws {
        let env = ProcessInfo.processInfo.environment
        guard let iterations = env["VISIONSTAGE_DXF_FUZZ"].flatMap(Int.init), iterations > 0 else { return }
        let seed = env["VISIONSTAGE_DXF_FUZZ_SEED"].flatMap(UInt64.init) ?? 1
        let budget = env["VISIONSTAGE_DXF_FUZZ_SECONDS"].flatMap(Double.init) ?? 600
        let dir = URL(fileURLWithPath: env["VISIONSTAGE_DXF_FUZZ_DIR"] ?? NSTemporaryDirectory() + "visionstage-dxf-fuzz", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let current = dir.appendingPathComponent("current.dxf")

        // The fz-* repros expand to about 111,000 objects each by design; an import that size
        // takes over 20 s in a debug build, which the watchdog would call a hang, so they stay
        // regression tests and are not mutated here. For the same reason the loop imports with a
        // small expansion limit: mutations that multiply blocks still hit the budget, quickly.
        var inputs: [(String, Data)] = []
        for folder in [DXFFixtures.directory, DXFRobustnessTests.reprosDirectory] {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".dxf") && !name.hasPrefix("fz-") {
                inputs.append((name, try Data(contentsOf: folder.appendingPathComponent(name))))
            }
        }
        #expect(!inputs.isEmpty)

        let watchdog = Watchdog()
        let hangLimit: TimeInterval = 20
        let watcher = Thread {
            while true {
                Thread.sleep(forTimeInterval: 1)
                if let i = watchdog.overdue(after: hangLimit) {
                    let hang = dir.appendingPathComponent("hang-\(i).dxf")
                    try? FileManager.default.copyItem(at: current, to: hang)
                    print("DXF fuzz: iteration \(i) ran over \(Int(hangLimit)) s; input kept at \(hang.path)")
                    exit(3)
                }
            }
        }
        watcher.start()

        var rng = SplitMix64(state: seed)
        let start = Date()
        var done = 0, rejected = 0, failures = 0
        for i in 0..<iterations {
            guard Date().timeIntervalSince(start) < budget else { break }
            let (name, original) = inputs.randomElement(using: &rng)!
            let mutated = Self.mutate(original, kind: i % 3, rng: &rng)
            try mutated.write(to: current)
            watchdog.begin(i)
            let result = try DXFRobustnessTests.importAndCheck(mutated, name: "\(name) #\(i)", expansionLimit: 20_000)
            watchdog.end()
            if result == nil { rejected += 1 }
            done += 1
            // importAndCheck records an issue on a failed check; keep the input to reproduce it.
            if let result, result.fragment.nodes.contains(where: { !StageDocument.numberRepairs(for: $0).isEmpty }) {
                failures += 1
                try mutated.write(to: dir.appendingPathComponent("fail-\(i).dxf"))
            }
        }
        try? FileManager.default.removeItem(at: current)
        print("DXF fuzz: \(done) iterations (seed \(seed)) in \(Int(Date().timeIntervalSince(start))) s; \(rejected) rejected as malformed, \(failures) failed checks; no traps or hangs")
    }
}
