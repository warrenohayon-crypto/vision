#if os(macOS)
import Foundation
import ImageIO

/// A Blender the user installed (card X1-01). VisionStage never bundles or links Blender (GPL):
/// it runs this copy as a separate process. See docs/RENDER.md.
public struct BlenderInstallation: Sendable, Equatable {
    /// `Blender.app`.
    public var appURL: URL
    /// `Blender.app/Contents/MacOS/Blender`.
    public var executableURL: URL
    /// `CFBundleShortVersionString`, e.g. "5.2.2".
    public var version: String?

    /// Major and minor version numbers, when the version string has them.
    public var majorMinor: (Int, Int)? {
        let parts = (version ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return parts.count >= 2 ? (parts[0], parts[1]) : nil
    }

    /// Blender 4.2 LTS or newer: the Principled BSDF socket names and the built-in glTF importer
    /// the driver script uses.
    public var isSupported: Bool {
        guard let (major, minor) = majorMinor else { return true }  // unknown: let the script decide
        return major > 4 || (major == 4 && minor >= 2)
    }
}

/// Finds a user-installed Blender.
public enum BlenderLocator {
    public static let minimumVersion = "4.2"
    public static let downloadURL = URL(string: "https://www.blender.org/download/")!

    /// What to tell a user who has no Blender (English; the app localises its own copy).
    public static let installHelp = """
        Photoreal rendering uses Cycles through Blender, a free app you install yourself. \
        Download Blender \(minimumVersion) or newer from blender.org, drag it into your Applications folder, \
        then choose Render again. If Blender is somewhere else, choose "Locate Blender…" and select Blender.app.
        """

    /// The user's real home folder (in the App Sandbox `NSHomeDirectory()` is the container).
    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// Where to look, most likely first: `Blender.app` and any `Blender*.app` in /Applications and
    /// ~/Applications.
    public static func candidateURLs(fileManager: FileManager = .default) -> [URL] {
        var urls: [URL] = []
        for folder in [URL(fileURLWithPath: "/Applications", isDirectory: true),
                       realHome.appendingPathComponent("Applications", isDirectory: true)] {
            urls.append(folder.appendingPathComponent("Blender.app"))
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted(by: >) where name.hasPrefix("Blender") && name.hasSuffix(".app") && name != "Blender.app" {
                urls.append(folder.appendingPathComponent(name))
            }
        }
        return urls
    }

    /// The installation at `url` (a `Blender.app` or its executable), or nil if it is not one.
    public static func installation(at url: URL, fileManager: FileManager = .default) -> BlenderInstallation? {
        var app = url.standardizedFileURL
        if app.pathExtension != "app" {
            // …/Blender.app/Contents/MacOS/Blender
            let candidate = app.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            guard candidate.pathExtension == "app" else { return nil }
            app = candidate
        }
        let executable = app.appendingPathComponent("Contents/MacOS/Blender")
        guard fileManager.isExecutableFile(atPath: executable.path) else { return nil }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let version = info?["CFBundleShortVersionString"] as? String
        return BlenderInstallation(appURL: app, executableURL: executable, version: version)
    }

    /// The user's chosen Blender if it is still there, else the first one found in the usual places.
    public static func find(preferred: URL? = nil, fileManager: FileManager = .default) -> BlenderInstallation? {
        if let preferred, let found = installation(at: preferred, fileManager: fileManager) { return found }
        for url in candidateURLs(fileManager: fileManager) {
            if let found = installation(at: url, fileManager: fileManager) { return found }
        }
        return nil
    }
}

/// The finished render.
public struct RenderResult: Sendable {
    /// The PNG, in the job's temporary folder (copy it out; call ``cleanUp()`` when done).
    public var imageURL: URL
    public var width: Int
    public var height: Int
    /// Wall-clock time of the whole job (launch to saved PNG).
    public var seconds: Double
    /// What the scene translation estimated or left out.
    public var notes: [String]
    /// Blender's output, for diagnostics.
    public var log: String

    /// Deletes the job's temporary folder, image included.
    public func cleanUp() {
        try? FileManager.default.removeItem(at: imageURL.deletingLastPathComponent())
    }
}

public enum RenderJobError: Error, LocalizedError, Equatable {
    case unsupportedBlender(version: String)
    case launchFailed(String)
    case rendererFailed(message: String, log: String)
    case noImage(log: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedBlender(let v):
            "Blender \(v) is too old for VisionStage renders. Install Blender \(BlenderLocator.minimumVersion) or newer."
        case .launchFailed(let reason): "Blender could not be started: \(reason)"
        case .rendererFailed(let message, _): "The render failed: \(message)"
        case .noImage: "The renderer finished without writing an image."
        }
    }
}

/// Runs one still render in a user-installed Blender (Cycles, Metal on Apple silicon), headless,
/// as a child process (card X1-01).
///
/// - Files go to a fresh folder in the temporary directory (inside the App Sandbox container, which
///   the child process can use: it inherits the app's sandbox).
/// - Progress comes from the driver script's `VSRENDER` lines (``RenderProgressParser``).
/// - Cancelling the calling task terminates the Blender process this job started (SIGTERM, then
///   SIGKILL after a grace period). It never signals any other process.
public struct BlenderRenderJob: Sendable {
    public var installation: BlenderInstallation
    /// Parent of the job folders; nil = `FileManager.default.temporaryDirectory/VisionStageRender`.
    public var workRoot: URL?

    public init(installation: BlenderInstallation, workRoot: URL? = nil) {
        self.installation = installation; self.workRoot = workRoot
    }

    /// The bundled driver script.
    public static var driverScriptURL: URL? {
        Bundle.module.url(forResource: "visionstage_cycles_render", withExtension: "py")
    }

    public func run(_ input: RenderJobInput,
                    progress: @escaping @Sendable (RenderProgress) -> Void = { _ in }) async throws -> RenderResult {
        guard installation.isSupported else {
            throw RenderJobError.unsupportedBlender(version: installation.version ?? "?")
        }
        let fm = FileManager.default
        let root = workRoot ?? fm.temporaryDirectory.appendingPathComponent("VisionStageRender", isDirectory: true)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var keepFolder = false
        defer { if !keepFolder { try? fm.removeItem(at: folder) } }

        guard let scriptSource = Self.driverScriptURL else {
            throw RenderJobError.launchFailed("the render driver script is missing from the app")
        }
        let script = folder.appendingPathComponent("visionstage_cycles_render.py")
        try fm.copyItem(at: scriptSource, to: script)
        var description = input.description
        let output = folder.appendingPathComponent("render.png")
        description.outputFile = output.path
        try input.glb.write(to: folder.appendingPathComponent(description.geometryFile))
        let sceneFile = folder.appendingPathComponent("scene.json")
        try description.jsonData().write(to: sceneFile)

        let started = Date()
        let run = ProcessRun(executable: installation.executableURL,
                             arguments: ["-b", "--factory-startup", "--python-exit-code", "3",
                                         "--python", script.path, "--", sceneFile.path],
                             directory: folder, progress: progress)
        let status = try await run.start()
        try Task.checkCancellation()

        let log = run.collector.log
        if let failure = run.collector.failure {
            throw RenderJobError.rendererFailed(message: failure, log: log)
        }
        guard status == 0 else {
            throw RenderJobError.rendererFailed(message: "Blender exited with status \(status).", log: log)
        }
        guard let size = Self.pngSize(output) else { throw RenderJobError.noImage(log: log) }
        // Keep only the image.
        for name in [script.lastPathComponent, sceneFile.lastPathComponent, description.geometryFile] {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        keepFolder = true
        return RenderResult(imageURL: output, width: size.width, height: size.height,
                            seconds: Date().timeIntervalSince(started), notes: description.notes, log: log)
    }

    static func pngSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}

// MARK: - Process plumbing

/// Collects the child's output lines and turns ours into progress.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []
    private var parser = RenderProgressParser()
    private(set) var failureMessage: String?
    private let progress: @Sendable (RenderProgress) -> Void

    init(progress: @escaping @Sendable (RenderProgress) -> Void) { self.progress = progress }

    var log: String { lock.withLock { lines.suffix(400).joined(separator: "\n") } }
    var failure: String? { lock.withLock { failureMessage } }

    func append(_ data: Data) {
        var updates: [RenderProgress] = []
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                let line = String(decoding: lineData, as: UTF8.self)
                lines.append(line)
                switch parser.parse(line: line) {
                case .progress(let p)?: updates.append(p)
                case .done?: updates.append(parser.last)
                case .failed(let message)?: failureMessage = message
                case nil: break
                }
            }
        }
        for p in updates { progress(p) }
    }

    func finish() {
        lock.withLock {
            if !buffer.isEmpty { lines.append(String(decoding: buffer, as: UTF8.self)); buffer.removeAll() }
        }
    }
}

/// One child process, awaited with cancellation.
final class ProcessRun: @unchecked Sendable {
    let process = Process()
    let collector: OutputCollector
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var finished = false

    init(executable: URL, arguments: [String], directory: URL, progress: @escaping @Sendable (RenderProgress) -> Void) {
        collector = OutputCollector(progress: progress)
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let collector = collector
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { collector.append(data) }
        }
        process.terminationHandler = { [weak self] p in
            // Drain what is left in the pipe before reporting.
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            if !rest.isEmpty { collector.append(rest) }
            collector.finish()
            self?.resume(.success(p.terminationStatus))
        }
    }

    private func resume(_ result: Result<Int32, Error>) {
        let c: CheckedContinuation<Int32, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer { continuation = nil }
            return continuation
        }
        c?.resume(with: result)
    }

    func start() async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
                lock.withLock { continuation = c }
                do {
                    try process.run()
                } catch {
                    resume(.failure(RenderJobError.launchFailed(error.localizedDescription)))
                    return
                }
                if Task.isCancelled { cancel() }
            }
        } onCancel: {
            cancel()
        }
    }

    /// Stops the child this run started (only it): SIGTERM, then SIGKILL after 3 s.
    func cancel() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning, process.processIdentifier == pid { kill(pid, SIGKILL) }
        }
    }
}
#endif
