import Foundation
import VisionStageInterchange

/// The guards around Assimp (FIX-B). Always compiled (no Assimp needed), so they are tested in
/// every build. The chosen approach, in order:
///
/// 1. **Known triggers never reach Assimp.** Assimp 6.0.6's COLLADA parser reads `<p>` with
///    `while (*content != 0) { strtol10(content, &content); … }`, and `strtol10` does not move
///    past a character that is not a digit, so one `nan` or stray byte in an index list loops
///    forever while the index vector grows (the review's `cubes_cm_zup_dae-num-2.dae`). `count`
///    attributes and `<vcount>` sums size vectors before any data is read. ``COLLADAPreflight``
///    refuses such files before Assimp sees them.
/// 2. **A size cap** (``maximumFileSize``) on every Assimp format.
/// 3. **A watchdog** (``AssimpWatchdog``): Assimp runs on its own thread (with a large stack, since
///    its scene-graph readers recurse) and the import gives up after a time limit. A thread cannot
///    be killed, so a parser that still loops keeps one core busy until the app quits. That is
///    the backstop for loops not yet known, not the fix: the fix is step 1, extended when the
///    fuzz harness (`VISIONSTAGE_FUZZ_MESH`) finds a new trigger. After two abandoned imports
///    further Assimp imports are refused until the app restarts.
///
/// A subprocess would allow a real kill but is not available on iPad or Vision Pro.
public enum AssimpGuard {
    /// Largest file handed to Assimp (256 MB).
    public static let maximumFileSize = 256 << 20

    static func checkSize(_ byteCount: Int, fileName: String) throws {
        guard byteCount <= maximumFileSize else {
            throw InterchangeError.unsupported("\(fileName): files over \(maximumFileSize >> 20) MB are not read with Assimp")
        }
    }
}

/// Checks a COLLADA file for what makes Assimp 6.0.6 loop or allocate without bound (see
/// ``AssimpGuard``):
/// - the XML must be well-formed and nest at most ``maximumDepth`` levels;
/// - `<p>`, `<h>`, `<vcount>` and `<v>` must hold whitespace-separated integers (`<p>`/`<h>` may be
///   negative, as some exporters write), each below 2³¹;
/// - every `count` attribute and every `<vcount>` sum must be at most ``maximumCount``.
public enum COLLADAPreflight {
    public static let maximumDepth = 256
    public static let maximumCount = 1 << 27

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var reason: String
        public var description: String { reason }
    }

    public static func check(_ data: Data) throws {
        let scanner = Scanner()
        let parser = XMLParser(data: data)
        parser.delegate = scanner
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let ok = parser.parse()
        if let failure = scanner.failure { throw failure }
        guard ok else {
            throw Failure(reason: "the XML is not well-formed (line \(parser.lineNumber))")
        }
    }

    /// The local name (`p` for `collada:p`).
    static func local(_ name: String) -> Substring { name.split(separator: ":").last ?? Substring(name) }

    /// Checks one integer list; returns the sum of its values, or a failure.
    static func checkIntegers(_ text: String, element: Substring) -> Result<Int, Failure> {
        let allowsNegative = element == "p" || element == "h"
        var sum = 0
        for token in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }) {
            var digits = Substring(token)
            if allowsNegative, digits.first == "-" { digits = digits.dropFirst() }
            guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
                return .failure(Failure(reason: "<\(element)> holds “\(token.prefix(20))”, which is not an integer"))
            }
            guard digits.count <= 10, let value = Int(digits), value < 1 << 31 else {
                return .failure(Failure(reason: "<\(element)> holds an integer that is too large"))
            }
            if token.first != "-" { sum += value }
        }
        return .success(sum)
    }

    final class Scanner: NSObject, XMLParserDelegate {
        var failure: Failure?
        var depth = 0
        /// Text of the `<p>`/`<h>`/`<vcount>`/`<v>` element being read, if any.
        var collecting: (name: Substring, text: String)?

        func stop(_ parser: XMLParser, _ reason: String) {
            if failure == nil { failure = Failure(reason: reason) }
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            depth += 1
            guard depth <= COLLADAPreflight.maximumDepth else { return stop(parser, "the XML nests more than \(COLLADAPreflight.maximumDepth) levels") }
            if let count = attributes["count"] {
                let t = count.trimmingCharacters(in: .whitespaces)
                guard t.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), !t.isEmpty, t.count <= 10, let n = Int(t), n <= COLLADAPreflight.maximumCount else {
                    return stop(parser, "<\(elementName)> has count “\(count.prefix(20))”, which is not a count VisionStage can read (at most \(COLLADAPreflight.maximumCount))")
                }
            }
            let name = COLLADAPreflight.local(elementName)
            if ["p", "h", "vcount", "v"].contains(name) { collecting = (name, "") }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            collecting?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            guard let c = collecting, c.name == COLLADAPreflight.local(elementName) else { return }
            collecting = nil
            switch COLLADAPreflight.checkIntegers(c.text, element: c.name) {
            case .failure(let f): stop(parser, f.reason)
            case .success(let sum):
                if c.name == "vcount", sum > COLLADAPreflight.maximumCount { stop(parser, "<vcount> adds up to more than the \(COLLADAPreflight.maximumCount) vertices VisionStage reads") }
            }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if collecting != nil { collecting!.text += String(decoding: CDATABlock, as: UTF8.self) }
        }
    }
}

/// Runs a blocking call on its own thread and stops waiting after a time limit (see
/// ``AssimpGuard``). The call owns everything it touches, so abandoning it is memory safe.
public enum AssimpWatchdog {
    /// Stack of the worker thread: Assimp's scene readers recurse per node level.
    static let stackSize = 16 << 20
    nonisolated(unsafe) private static var abandoned = 0
    private static let lock = NSLock()

    /// Threads given up on so far.
    public static var abandonedCount: Int { lock.withLock { abandoned } }

    /// Time allowed for a file of `byteCount` bytes: a minute plus 3 s per MB.
    public static func timeLimit(forByteCount byteCount: Int) -> TimeInterval { 60 + 3 * Double(byteCount) / 1_048_576 }

    public struct TimedOut: Error, CustomStringConvertible {
        public var seconds: TimeInterval
        public var description: String { "the file did not finish loading within \(Int(seconds)) s" }
    }

    public static func run<T: Sendable>(timeLimit: TimeInterval, fileName: String, _ body: @escaping @Sendable () throws -> T) throws -> T {
        guard abandonedCount < 2 else {
            throw InterchangeError.unsupported("\(fileName): earlier imports are still stuck reading their files; restart VisionStage to import with Assimp again")
        }
        let box = WatchdogBox<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let r = Result { try body() }
            box.result = r
            done.signal()
        }
        thread.stackSize = stackSize
        thread.name = "VisionStage Assimp import"
        thread.start()
        guard done.wait(timeout: .now() + timeLimit) == .success, let result = box.result else {
            lock.withLock { abandoned += 1 }
            throw InterchangeError.malformed(fileName: fileName, reason: TimedOut(seconds: timeLimit).description)
        }
        return try result.get()
    }

    /// For tests: forget abandoned threads.
    static func resetForTesting() { lock.withLock { abandoned = 0 } }
}

/// Hands the worker's result back; the semaphore orders the write before the read.
private final class WatchdogBox<T>: @unchecked Sendable { var result: Result<T, Error>? }
