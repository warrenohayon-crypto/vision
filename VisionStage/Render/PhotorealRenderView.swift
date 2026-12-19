//
//  PhotorealRenderView.swift
//  VisionStage
//
//  "Render…" on the Mac (card X1-01): a photoreal still of the document from the 3D view's current
//  camera, rendered by Cycles in a Blender the user installed (run as a separate process; see
//  docs/RENDER.md and the `VisionStageRenderJob` package). Resolution and samples, a progress bar
//  with cancel, then save or share the PNG. iPad has no render command yet (PLAN: iPad and Vision Pro
//  will send jobs to a Mac); visionOS has no 3D window view.
//

#if !os(visionOS)
import SwiftUI

extension View {
    /// Adds the Mac's Render command (toolbar and File menu) for `editor`'s document, seen from
    /// `objects`' 3D camera. Does nothing on iPad.
    func photorealRender(editor: StageEditor, objects: ViewportObjects) -> some View {
        #if os(macOS)
        modifier(PhotorealRenderModifier(editor: editor, objects: objects))
        #else
        self
        #endif
    }
}
#endif

#if os(macOS)
import AppKit
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageRenderJob

extension FocusedValues {
    /// The Render command of the focused document window, for the menu bar.
    @Entry var photorealRender: PhotorealRenderController?
}

/// File › Render… (⌥⌘R).
struct PhotorealRenderCommands: Commands {
    @FocusedValue(\.photorealRender) private var controller

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Render…") { controller?.present() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(controller == nil)
        }
    }
}

// MARK: - Controller

@MainActor @Observable
final class PhotorealRenderController {
    enum Stage {
        case settings
        case running(RenderProgress)
        case done(RenderResult)
        case failed(message: String, log: String?)
    }

    enum Resolution: String, CaseIterable, Identifiable {
        case hd = "1280×720", fullHD = "1920×1080", qhd = "2560×1440", uhd = "3840×2160", custom = "Custom"
        var id: String { rawValue }
        var size: (Int, Int)? {
            switch self {
            case .hd: (1280, 720)
            case .fullHD: (1920, 1080)
            case .qhd: (2560, 1440)
            case .uhd: (3840, 2160)
            case .custom: nil
            }
        }
    }

    static let blenderPathKey = "VisionStage.render.blenderPath"

    var isPresented = false
    var stage: Stage = .settings
    var settings = RenderSettings()
    var resolution: Resolution = .fullHD {
        didSet { if let (w, h) = resolution.size { settings.width = w; settings.height = h } }
    }
    var hazeOn = true
    private(set) var blender: BlenderInstallation?
    var isLocatingBlender = false
    var isSaving = false

    @ObservationIgnored private let editor: StageEditor
    @ObservationIgnored private let objects: ViewportObjects
    @ObservationIgnored private var task: Task<Void, Never>?

    init(editor: StageEditor, objects: ViewportObjects) {
        self.editor = editor
        self.objects = objects
    }

    var isRunning: Bool { if case .running = stage { true } else { false } }

    func present() {
        refreshBlender()
        if case .running = stage {} else { stage = .settings }
        isPresented = true
    }

    func refreshBlender() {
        let saved = UserDefaults.standard.string(forKey: Self.blenderPathKey).map { URL(fileURLWithPath: $0) }
        blender = BlenderLocator.find(preferred: saved)
    }

    /// The user picked Blender.app somewhere other than /Applications. Readable for this session
    /// (the sandbox's powerbox grant); the path is remembered and checked again next time.
    func blenderPicked(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        _ = url.startAccessingSecurityScopedResource()
        if let found = BlenderLocator.installation(at: url) {
            UserDefaults.standard.set(found.appURL.path, forKey: Self.blenderPathKey)
            blender = found
        } else {
            stage = .failed(message: String(localized: "That is not a Blender app. Choose Blender.app."), log: nil)
        }
    }

    func start() {
        guard let blender, !isRunning else { return }
        var settings = self.settings
        settings.hazeDensity = hazeOn ? max(settings.hazeDensity, 0.005) : 0
        let orbit = objects.camera
        let camera = RenderCamera(stagePosition: orbit.position, stageForward: orbit.forward, stageUp: orbit.up,
                                  verticalFieldOfView: Double(OrbitCamera.fieldOfView))
        let document = editor.document
        stage = .running(RenderProgress(phase: .starting, fraction: 0, message: String(localized: "Preparing the scene")))
        // Progress arrives on the job's reader thread; the controller is main-actor isolated (so
        // Sendable) and only held while the job runs.
        let controller = self
        let report: @Sendable (RenderProgress) -> Void = { progress in
            Task { @MainActor in
                if case .running = controller.stage { controller.stage = .running(progress) }
            }
        }
        task = Task { [weak self] in
            do {
                let input = try await Task.detached(priority: .userInitiated) {
                    try RenderSceneBuilder().build(document: document, camera: camera, settings: settings)
                }.value
                let result = try await BlenderRenderJob(installation: blender).run(input, progress: report)
                self?.stage = .done(result)
            } catch is CancellationError {
                self?.stage = .settings
            } catch let error as RenderJobError {
                switch error {
                case .rendererFailed(_, let log), .noImage(let log):
                    self?.stage = .failed(message: error.localizedDescription, log: log)
                default:
                    self?.stage = .failed(message: error.localizedDescription, log: nil)
                }
            } catch {
                self?.stage = .failed(message: error.localizedDescription, log: nil)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Closes the sheet; a running render is cancelled and a finished one's files are deleted.
    func close() {
        cancel()
        if case .done(let result) = stage { result.cleanUp() }
        stage = .settings
        isPresented = false
    }

    func again() {
        if case .done(let result) = stage { result.cleanUp() }
        stage = .settings
    }

    var suggestedFileName: String {
        let title = editor.document.info.title.trimmingCharacters(in: .whitespaces)
        return (title.isEmpty ? "VisionStage" : title) + " render"
    }
}

// MARK: - Views

private struct PhotorealRenderModifier: ViewModifier {
    @State private var controller: PhotorealRenderController

    init(editor: StageEditor, objects: ViewportObjects) {
        _controller = State(initialValue: PhotorealRenderController(editor: editor, objects: objects))
    }

    func body(content: Content) -> some View {
        @Bindable var controller = controller
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        controller.present()
                    } label: {
                        Label("Render…", systemImage: "camera.aperture")
                    }
                    .help("Photoreal render of the 3D view")
                }
            }
            .focusedSceneValue(\.photorealRender, controller)
            .sheet(isPresented: $controller.isPresented, onDismiss: { controller.close() }) {
                PhotorealRenderSheet(controller: controller)
                    .frame(minWidth: 560, idealWidth: 620, minHeight: 460)
                    .interactiveDismissDisabled(controller.isRunning)
            }
    }
}

private struct PhotorealRenderSheet: View {
    @Bindable var controller: PhotorealRenderController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Photoreal render").font(.title2.bold())
            switch controller.stage {
            case .settings: settingsView
            case .running(let progress): RunningView(progress: progress) { controller.cancel() }
            case .done(let result): ResultView(controller: controller, result: result)
            case .failed(let message, let log): failureView(message, log: log)
            }
        }
        .padding(20)
        .fileImporter(isPresented: $controller.isLocatingBlender, allowedContentTypes: [.application],
                      allowsMultipleSelection: false) { controller.blenderPicked($0) }
    }

    // MARK: Settings

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Renders the document from the 3D view's current camera with Cycles, a path tracer. Beams show in haze; fixtures are at full output.")
                .foregroundStyle(.secondary)
            Form {
                Picker("Resolution", selection: $controller.resolution) {
                    ForEach(PhotorealRenderController.Resolution.allCases) { Text($0.rawValue).tag($0) }
                }
                if controller.resolution == .custom {
                    HStack {
                        TextField("Width", value: $controller.settings.width, format: .number)
                        Text("×")
                        TextField("Height", value: $controller.settings.height, format: .number)
                    }
                }
                Picker("Samples", selection: $controller.settings.samples) {
                    Text("32 (draft)").tag(32)
                    Text("128").tag(128)
                    Text("256 (final)").tag(256)
                    Text("1024").tag(1024)
                }
                Toggle("Denoise", isOn: $controller.settings.denoise)
                Toggle("Haze", isOn: $controller.hazeOn)
                Slider(value: $controller.settings.fixtureIntensity, in: 0.1...4) { Text("Fixture output") }
                Slider(value: $controller.settings.studioLux, in: 0...1500) { Text("Work lights") }
                Slider(value: $controller.settings.exposure, in: -4...4) { Text("Exposure") }
            }
            .formStyle(.grouped)
            blenderStatus
            HStack {
                Spacer()
                Button("Cancel") { controller.close() }
                    .keyboardShortcut(.cancelAction)
                Button("Render") { controller.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.blender == nil)
            }
        }
    }

    @ViewBuilder private var blenderStatus: some View {
        if let blender = controller.blender {
            HStack {
                Label("Blender \(blender.version ?? "") (\(blender.appURL.path))", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") { controller.isLocatingBlender = true }
            }
            .font(.callout)
            if !blender.isSupported {
                Text("This Blender is too old: install Blender \(BlenderLocator.minimumVersion) or newer.")
                    .foregroundStyle(.red).font(.callout)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("Blender is needed to render", systemImage: "exclamationmark.triangle").font(.headline)
                Text("Photoreal rendering uses Cycles through Blender, a free app you install yourself. Download Blender \(BlenderLocator.minimumVersion) or newer from blender.org and move it to your Applications folder. If it is somewhere else, locate it.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Link("Download Blender", destination: BlenderLocator.downloadURL)
                    Button("Locate Blender…") { controller.isLocatingBlender = true }
                    Button("Check again") { controller.refreshBlender() }
                }
            }
            .padding(12)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func failureView(_ message: String, log: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "xmark.octagon").foregroundStyle(.red)
            if let log, !log.isEmpty {
                ScrollView {
                    Text(log.components(separatedBy: "\n").suffix(60).joined(separator: "\n"))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 160)
            }
            HStack {
                Spacer()
                Button("Close") { controller.close() }
                Button("Back") { controller.again() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct RunningView: View {
    let progress: RenderProgress
    let cancel: () -> Void

    private var title: LocalizedStringKey {
        switch progress.phase {
        case .starting, .loadingScene: "Loading the scene…"
        case .preparingRenderer: "Preparing the renderer… The first render can take a few minutes."
        case .rendering: "Rendering…"
        case .denoising: "Denoising…"
        case .saving, .finished: "Saving…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
            ProgressView(value: progress.fraction)
            HStack {
                if let s = progress.sample, let n = progress.totalSamples {
                    Text("Sample \(s) of \(n)").monospacedDigit()
                } else {
                    Text(progress.message).lineLimit(1)
                }
                Spacer()
            }
            .font(.callout).foregroundStyle(.secondary)
            Spacer()
            HStack {
                Spacer()
                Button("Cancel Render", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            }
        }
    }
}

private struct ResultView: View {
    @Bindable var controller: PhotorealRenderController
    let result: RenderResult

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let image = NSImage(contentsOf: result.imageURL) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 420)
            }
            Text("\(result.width) × \(result.height) px, rendered in \(Int(result.seconds.rounded())) s")
                .font(.callout).foregroundStyle(.secondary)
            if !result.notes.isEmpty {
                DisclosureGroup("Notes") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(result.notes, id: \.self) { Text($0).font(.caption) }
                    }
                }
            }
            HStack {
                Button("New Render") { controller.again() }
                Spacer()
                ShareLink(item: result.imageURL)
                Button("Save PNG…") { controller.isSaving = true }.keyboardShortcut(.defaultAction)
                Button("Done") { controller.close() }
            }
        }
        .fileExporter(isPresented: $controller.isSaving, document: PNGFile(url: result.imageURL),
                      contentType: .png, defaultFilename: controller.suggestedFileName) { _ in }
    }
}

/// The rendered PNG for the save panel.
private struct PNGFile: FileDocument {
    static let readableContentTypes: [UTType] = [.png]
    var data: Data

    init(url: URL) { data = (try? Data(contentsOf: url)) ?? Data() }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
#endif
