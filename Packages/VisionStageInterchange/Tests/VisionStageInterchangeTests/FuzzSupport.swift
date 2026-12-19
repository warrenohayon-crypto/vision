import Foundation

// FIX-B: the opt-in fuzz harness. The same file is in VisionStageInterchangeTests and
// VisionStageMeshImportTests (test targets cannot share sources); keep the two copies identical.
//
// A fuzz test runs only when its environment variable holds a number of seconds, e.g.
//
//     VISIONSTAGE_FUZZ_MVR=120 swift test --filter MVRFuzz          (Packages/VisionStageInterchange)
//     VISIONSTAGE_FUZZ_MESH=120 swift test --filter MeshFuzz        (Packages/VisionStageMeshImport)
//
// Optional: VISIONSTAGE_FUZZ_SEED (a number, to replay a run) and VISIONSTAGE_FUZZ_OUT (a folder;
// default a new folder in the temporary directory). Each case is written to `current.<ext>` there
// before it runs, so after a crash that file is the culprit. A case that runs longer than
// VISIONSTAGE_FUZZ_HANG seconds (default 30) is copied to `hang-<n>.<ext>` and the process stops.
// Cases whose result holds non-finite numbers are kept as `finding-<n>.<ext>`.

/// SplitMix64: small, fast, and the same sequence for the same seed on every machine.
struct FuzzRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum FuzzMutator {
    /// Numbers that have broken parsers before: non-finite, denormal, sign, and the edges of
    /// 32- and 64-bit integers.
    static let hostileNumbers = [
        "nan", "-nan", "inf", "-inf", "1e999", "-1e999", "1e-320", "1e308", "-1", "0", "-0", "1",
        "2147483647", "2147483648", "-2147483649", "4294967295", "4294967296", "9223372036854775807",
        "18446744073709551616", "99999999999999999999", "0.0000001", "1e7", "65536", "63999", "64000", "",
    ]

    static let hostileInts: [UInt32] = [0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0xFFFF, 0x10000, 0x7F, 0x80]

    /// Ranges of the text that look like numbers.
    static func numberRanges(in bytes: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        func isNumberByte(_ b: UInt8) -> Bool { (b >= 0x30 && b <= 0x39) || b == 0x2E || b == 0x2D || b == 0x2B || b == 0x65 || b == 0x45 }
        while i < bytes.count {
            if bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                var start = i
                if start > 0, bytes[start - 1] == 0x2D { start -= 1 }
                var end = i
                while end < bytes.count, isNumberByte(bytes[end]) { end += 1 }
                out.append(start..<end)
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    /// One to four mutations of a text file (XML, JSON, OBJ, USDA…), mostly to its numbers.
    static func mutateText(_ data: Data, using rng: inout FuzzRandom) -> Data {
        var bytes = [UInt8](data)
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            guard !bytes.isEmpty else { break }
            switch Int.random(in: 0..<10, using: &rng) {
            case 0..<6:
                let ranges = numberRanges(in: bytes)
                guard let r = ranges.randomElement(using: &rng) else { continue }
                bytes.replaceSubrange(r, with: Array(hostileNumbers.randomElement(using: &rng)!.utf8))
            case 6:
                let a = Int.random(in: 0..<bytes.count, using: &rng)
                let b = min(bytes.count, a + Int.random(in: 1...64, using: &rng))
                bytes.removeSubrange(a..<b)
            case 7:
                // Copy a run elsewhere: duplicates elements, attributes and keys.
                let a = Int.random(in: 0..<bytes.count, using: &rng)
                let b = min(bytes.count, a + Int.random(in: 1...400, using: &rng))
                let at = Int.random(in: 0...bytes.count, using: &rng)
                bytes.insert(contentsOf: bytes[a..<b], at: at)
            case 8:
                bytes[Int.random(in: 0..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            default:
                bytes.removeLast(Int.random(in: 0...min(bytes.count, 200), using: &rng))
            }
        }
        return Data(bytes)
    }

    /// One to four mutations of a binary file: byte flips, hostile 32-bit values, truncation.
    static func mutateBinary(_ data: Data, using rng: inout FuzzRandom) -> Data {
        var bytes = [UInt8](data)
        for _ in 0..<Int.random(in: 1...4, using: &rng) {
            guard bytes.count >= 4 else { break }
            switch Int.random(in: 0..<6, using: &rng) {
            case 0, 1:
                bytes[Int.random(in: 0..<bytes.count, using: &rng)] ^= UInt8(1) << UInt8.random(in: 0..<8, using: &rng)
            case 2, 3:
                let at = Int.random(in: 0..<(bytes.count / 4), using: &rng) * 4
                let v = hostileInts.randomElement(using: &rng)!
                for k in 0..<4 { bytes[at + k] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(k))) }
            case 4:
                bytes[Int.random(in: 0..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            default:
                bytes.removeLast(Int.random(in: 1...min(bytes.count - 1, 64), using: &rng))
            }
        }
        return Data(bytes)
    }

    /// A GLB with its JSON chunk mutated as text (chunk lengths fixed up), or its bytes mutated.
    static func mutateGLB(_ data: Data, using rng: inout FuzzRandom) -> Data {
        guard Bool.random(using: &rng), let (json, bin) = splitGLB(data) else { return mutateBinary(data, using: &rng) }
        return makeGLB(json: mutateText(json, using: &rng), bin: bin)
    }

    static func splitGLB(_ data: Data) -> (json: Data, bin: Data?)? {
        let b = [UInt8](data)
        func u32(_ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 | Int(b[at + 2]) << 16 | Int(b[at + 3]) << 24 }
        guard b.count >= 20, u32(0) == 0x4654_6C67 else { return nil }
        let jsonLength = u32(12)
        guard 20 + jsonLength <= b.count else { return nil }
        let json = Data(b[20..<(20 + jsonLength)])
        let next = 20 + jsonLength
        guard next + 8 <= b.count else { return (json, nil) }
        let binLength = u32(next)
        guard next + 8 + binLength <= b.count else { return (json, nil) }
        return (json, Data(b[(next + 8)..<(next + 8 + binLength)]))
    }

    static func makeGLB(json: Data, bin: Data?) -> Data {
        var out = Data()
        func le(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { out.append(contentsOf: $0) } }
        var j = json
        while j.count % 4 != 0 { j.append(0x20) }
        var b = bin ?? Data()
        while b.count % 4 != 0 { b.append(0) }
        le(0x4654_6C67); le(2); le(12 + 8 + j.count + (bin == nil ? 0 : 8 + b.count))
        le(j.count); le(0x4E4F_534A); out.append(j)
        if bin != nil { le(b.count); le(0x004E_4942); out.append(b) }
        return out
    }
}

/// Runs cases until the time is up, with the crash, hang and finding bookkeeping described above.
final class FuzzRun: @unchecked Sendable {
    let name: String
    let seconds: Double
    let seed: UInt64
    let folder: URL
    let hangLimit: Double
    var rng: FuzzRandom
    private(set) var cases = 0
    private(set) var refused = 0
    private(set) var findings: [String] = []
    private(set) var slowest: (seconds: Double, label: String) = (0, "")
    private let lock = NSLock()
    private var caseStart: Date?
    private var caseLabel = ""
    private var caseFile: URL?

    /// Nil unless `variable` holds a positive number of seconds.
    init?(variable: String, name: String) {
        let env = ProcessInfo.processInfo.environment
        guard let s = env[variable].flatMap(Double.init), s > 0 else { return nil }
        self.name = name
        seconds = s
        seed = env["VISIONSTAGE_FUZZ_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 1...UInt64.max)
        hangLimit = env["VISIONSTAGE_FUZZ_HANG"].flatMap(Double.init) ?? 30
        folder = env["VISIONSTAGE_FUZZ_OUT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("visionstage-fuzz-\(name)-\(seed)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        rng = FuzzRandom(seed: seed)
        print("FUZZ \(name): seed \(seed), \(Int(s)) s, cases in \(folder.path)")
        startHangWatch()
    }

    private func startHangWatch() {
        let t = Thread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                lock.lock()
                let start = caseStart, label = caseLabel, file = caseFile
                lock.unlock()
                if let start, Date().timeIntervalSince(start) > hangLimit, let file {
                    let kept = folder.appendingPathComponent("hang-\(cases).\(file.pathExtension)")
                    try? FileManager.default.copyItem(at: file, to: kept)
                    print("FUZZ \(name): HANG over \(Int(hangLimit)) s on \(label), kept \(kept.path) (seed \(seed))")
                    fflush(stdout)
                    exit(3)
                }
            }
        }
        t.start()
    }

    var timeLeft: Bool { Date() < deadline }
    private lazy var deadline = Date().addingTimeInterval(seconds)

    /// Writes the case to disk, runs `body`, and tracks time. `body` returns a finding (such as
    /// non-finite output) or nil; a thrown error is a clean refusal.
    func run(_ data: Data, ext: String, label: String, _ body: (URL) async throws -> String?) async {
        let file = folder.appendingPathComponent("current.\(ext)")
        try? data.write(to: file)
        lock.withLock { caseStart = Date(); caseLabel = label; caseFile = file }
        let start = Date()
        var finding: String?
        do { finding = try await body(file) } catch { refused += 1 }
        let took = Date().timeIntervalSince(start)
        lock.withLock { caseStart = nil }
        cases += 1
        if took > slowest.seconds { slowest = (took, label) }
        if let finding {
            let kept = folder.appendingPathComponent("finding-\(findings.count).\(ext)")
            try? data.write(to: kept)
            findings.append("\(label): \(finding) → \(kept.lastPathComponent)")
            print("FUZZ \(name): finding \(label): \(finding), kept \(kept.path)")
        }
    }

    func summary() -> String {
        "FUZZ \(name): seed \(seed): \(cases) cases, \(refused) refused cleanly, \(findings.count) findings, slowest \(String(format: "%.2f", slowest.seconds)) s (\(slowest.label))"
            + findings.map { "\n  \($0)" }.joined()
    }
}
