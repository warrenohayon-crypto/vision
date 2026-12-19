//
//  ImportExportViews.swift
//  VisionStage
//
//  The Import and Export commands of a document window (card I-08): a toolbar menu and menu-bar
//  commands, the file picker, the import options, progress and report, and the export format
//  picker with the share sheet and save panel. Platform-neutral SwiftUI (visionOS, iPad, Mac).
//  The logic is in `ImportExportController` and the pipelines.
//

import SwiftUI
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageInterchange

extension View {
    /// Adds the Import and Export commands for `editor`'s document. Attach it to a column of the
    /// window's split view, next to its `.toolbar` (visionOS ignores toolbars on the split view).
    func importExport(editor: StageEditor) -> some View {
        modifier(ImportExportModifier(editor: editor))
    }
}

extension FocusedValues {
    /// The Import and Export commands of the focused document window, for the menu bar.
    @Entry var importExport: ImportExportController?
}

/// The menu-bar commands (File › Import…, Export… on the Mac and with a keyboard on iPad).
struct ImportExportCommands: Commands {
    @FocusedValue(\.importExport) private var controller

    var body: some Commands {
        CommandGroup(replacing: .importExport) {
            Button("Import…") { controller?.beginImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(controller == nil || controller?.isBusy == true)
            Button("Export…") { controller?.beginExport() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(controller == nil || controller?.isBusy == true)
        }
    }
}

private struct ImportExportModifier: ViewModifier {
    @State private var controller: ImportExportController

    init(editor: StageEditor) {
        _controller = State(initialValue: ImportExportController(editor: editor))
    }

    func body(content: Content) -> some View {
        @Bindable var controller = controller
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Import…", systemImage: "square.and.arrow.down") { controller.beginImport() }
                        Button("Export…", systemImage: "square.and.arrow.up") { controller.beginExport() }
                    } label: {
                        Label("Import / Export", systemImage: "arrow.up.arrow.down.circle")
                    }
                    .disabled(controller.isBusy)
                }
            }
            .focusedSceneValue(\.importExport, controller)
            .fileImporter(isPresented: $controller.isPickingFile,
                          allowedContentTypes: ImportPipeline.contentTypes(for: controller.importableFormats),
                          allowsMultipleSelection: false) { result in
                controller.filePicked(result)
            }
            .sheet(isPresented: Binding(get: { controller.isImportSheetPresented },
                                        set: { if !$0 { controller.cancelImport() } })) {
                ImportSheet(controller: controller)
                    .sheetFrame()
                    .interactiveDismissDisabled(controller.isBusy)
            }
            .sheet(isPresented: Binding(get: { controller.isExportSheetPresented },
                                        set: { if !$0 { controller.cancelExport() } })) {
                ExportSheet(controller: controller)
                    .sheetFrame()
                    .interactiveDismissDisabled(controller.isBusy)
            }
    }
}

private extension View {
    func sheetFrame() -> some View {
        #if os(macOS)
        frame(minWidth: 520, idealWidth: 560, minHeight: 480, idealHeight: 600)
        #else
        self
        #endif
    }
}

// MARK: - Import

private struct ImportSheet: View {
    let controller: ImportExportController

    var body: some View {
        NavigationStack {
            switch controller.importStage {
            case .idle:
                EmptyView()
            case let .options(request, settings):
                ImportOptionsView(controller: controller, request: request, settings: settings)
            case .running(let request):
                ProgressStageView(title: String(localized: "Importing “\(request.fileName)”…"), progress: controller.progress) {
                    controller.cancelImport()
                }
            case let .review(prepared, summary):
                ImportReportView(summary: summary) { kind, skip in controller.setSkipped(kind, skip) }
                    .navigationTitle("Import Report")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { controller.cancelImport() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button { controller.applyImport() } label: {
                                if prepared.isNoOp { Text("Close") } else { Text("Add to Document") }
                            }
                        }
                    }
            case .done(let summary):
                ImportReportView(summary: summary, isApplied: true)
                    .navigationTitle("Import Complete")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { controller.cancelImport() }
                        }
                    }
            case .failed(let message):
                FailureView(title: String(localized: "Import Failed"), message: message) { controller.cancelImport() }
            }
        }
    }
}

private struct ImportOptionsView: View {
    let controller: ImportExportController
    let request: ImportRequest
    @State private var settings: ImportSettings

    init(controller: ImportExportController, request: ImportRequest, settings: ImportSettings) {
        self.controller = controller
        self.request = request
        _settings = State(initialValue: settings)
    }

    var body: some View {
        let layers = controller.editor.document.layers
        Form {
            Section("File") {
                LabeledContent("Name", value: request.fileName)
                LabeledContent("Detected Format", value: request.format.name)
            }
            Section {
                Picker("Units", selection: $settings.unit) {
                    Text("As in the File").tag(LinearUnit?.none)
                    ForEach(LinearUnit.common, id: \.self) { unit in
                        Text(ImportLabels.unit(unit)).tag(LinearUnit?.some(unit))
                    }
                }
                Picker("Up Axis", selection: $settings.upAxis) {
                    Text("As in the File").tag(UpAxis?.none)
                    ForEach(UpAxis.allCases, id: \.self) { axis in
                        Text(ImportLabels.upAxis(axis)).tag(UpAxis?.some(axis))
                    }
                }
            } header: {
                Text("Reading")
            } footer: {
                Text("Keep “As in the File” unless the import comes in at the wrong size or lying on its side.")
            }
            Section("Placement") {
                Picker("Origin", selection: $settings.origin) {
                    ForEach(ImportSettings.Origin.allCases, id: \.self) { origin in
                        Text(origin.label).tag(origin)
                    }
                }
                Picker("Layer", selection: $settings.layer) {
                    if ImportSettings.keepsSourceLayers(request.format) {
                        Text("Layers from the File").tag(ImportSettings.Layer.fileLayers)
                    }
                    Text("New Layer").tag(ImportSettings.Layer.newLayer)
                    ForEach(layers) { layer in
                        Text(layer.name).tag(ImportSettings.Layer.existing(layer.id))
                    }
                }
                if settings.layer == .newLayer {
                    TextField("New Layer Name", text: $settings.newLayerName)
                }
                if settings.origin != .keep,
                   let stored = ImportOriginMemory.stored(in: controller.editor.document, origin: settings.origin,
                                                          formatID: request.format.id, fileName: request.fileName) {
                    Toggle(isOn: $settings.reuseStoredOrigin) {
                        Text("Same Offset as the Previous Import")
                        Text("\(ImportReportSummary.metres(stored.x)), \(ImportReportSummary.metres(stored.y)), \(ImportReportSummary.metres(stored.z)) m: the file lands in the same place even if it has changed.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Import")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { controller.cancelImport() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Import") { controller.runImport(settings) }
            }
        }
    }
}

/// The import report: what was read, what the merge does, and what was approximated or lost.
struct ImportReportView: View {
    let summary: ImportReportSummary
    var isApplied = false
    /// Keeps (true) or replaces (false) the existing objects of a re-import loss kind. Without
    /// it the losses are listed without options.
    var setSkipped: ((ReimportImpact.Kind, Bool) -> Void)?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary.fileName).font(.headline)
                    Text(summary.formatName).font(.subheadline).foregroundStyle(.secondary)
                    Label(summary.totals, systemImage: summary.isClean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(summary.isClean ? .green : .orange)
                }
                if isApplied {
                    Label("Added to the document. Undo removes it in one step.", systemImage: "arrow.uturn.backward")
                } else if summary.isNoOp {
                    Label("Nothing to change: this file is already in the document as it is.", systemImage: "equal.circle")
                }
            }
            if let intro = summary.reimportIntro {
                Section {
                    Text(intro)
                    ForEach(summary.reimport) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            Label(line.text, systemImage: line.isSkipped ? "checkmark.shield" : "exclamationmark.triangle.fill")
                                .foregroundStyle(line.isSkipped ? Color.secondary : Color.orange)
                            if let setSkipped, !isApplied {
                                Toggle(line.skipLabel, isOn: Binding(get: { line.isSkipped }, set: { setSkipped(line.kind, $0) }))
                            } else if line.isSkipped {
                                Text("Kept as they are.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    if isApplied { Text("Objects Replaced") } else { Text("What Will Be Lost") }
                } footer: {
                    if setSkipped != nil, !isApplied {
                        Text("A checked option keeps those objects as they are; their name, position and layer still follow the file.")
                    }
                }
            }
            if !summary.placement.isEmpty {
                Section {
                    ForEach(summary.placement, id: \.self) { Text($0) }
                } header: {
                    if isApplied { Text("In the Document") } else { Text("What the Import Will Do") }
                }
            }
            if summary.size != nil || !summary.decisions.isEmpty {
                Section("Reading") {
                    if let size = summary.size { Text(size) }
                    ForEach(summary.decisions, id: \.self) { Text($0) }
                }
            }
            if !summary.warnings.isEmpty {
                Section("Warnings") {
                    ForEach(summary.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if !summary.rows.isEmpty {
                Section("Details") {
                    ForEach(summary.rows) { row in
                        HStack {
                            Text(row.label)
                            Spacer()
                            TallyText(row: row)
                        }
                    }
                }
            }
            if !summary.issues.isEmpty {
                Section("Approximated or Not Imported") {
                    ForEach(summary.issues) { issue in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(issue.text, systemImage: issue.isLost ? "xmark.circle" : "circle.lefthalf.filled")
                                .foregroundStyle(issue.isLost ? .red : .orange)
                            Text(issue.category).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if summary.hiddenIssueCount > 0 {
                        Text("… and \(summary.hiddenIssueCount) more messages not shown.").foregroundStyle(.secondary)
                    }
                }
            }
            if !summary.notes.isEmpty {
                Section("Notes") {
                    ForEach(summary.notes, id: \.self) { Text($0).font(.callout) }
                }
            }
        }
    }
}

private struct TallyText: View {
    let row: ImportReportSummary.Row

    var body: some View {
        HStack(spacing: 10) {
            Text(row.converted, format: .number).foregroundStyle(.primary)
            if row.approximated > 0 { Text(verbatim: "≈ \(row.approximated)").foregroundStyle(.orange) }
            if row.lost > 0 { Text(verbatim: "✕ \(row.lost)").foregroundStyle(.red) }
        }
        .monospacedDigit()
    }
}

// MARK: - Export

private struct ExportSheet: View {
    let controller: ImportExportController
    @State private var formatID: String?
    @State private var selectionOnly = false
    @State private var isSaving = false
    @State private var saveDocument: ExportedFileDocument?

    var body: some View {
        NavigationStack {
            switch controller.exportStage {
            case .idle:
                EmptyView()
            case .choosing:
                chooser
            case .running(let format):
                ProgressStageView(title: String(localized: "Exporting \(format.name)…"), progress: controller.progress) {
                    controller.cancelExport()
                }
            case let .done(file, summary):
                ImportReportView(summary: summary)
                    .safeAreaInset(edge: .bottom) {
                        HStack {
                            ShareLink(items: file.allURLs) { Label("Share…", systemImage: "square.and.arrow.up") }
                            Button("Save to Files…", systemImage: "folder") {
                                saveDocument = try? ExportedFileDocument(file: file)
                                isSaving = saveDocument != nil
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                    }
                    .navigationTitle("Export Ready")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { controller.cancelExport() }
                        }
                    }
                    .fileExporter(isPresented: $isSaving, document: saveDocument,
                                  contentType: file.companions.isEmpty
                                      ? (UTType(filenameExtension: file.url.pathExtension) ?? .data) : .folder,
                                  defaultFilename: file.companions.isEmpty
                                      ? file.fileName : file.url.deletingPathExtension().lastPathComponent) { _ in }
            case .failed(let message):
                FailureView(title: String(localized: "Export Failed"), message: message) { controller.cancelExport() }
            }
        }
    }

    @ViewBuilder private var chooser: some View {
        let formats = controller.exportableFormats
        if formats.isEmpty {
            ContentUnavailableView {
                Label("No Export Formats", systemImage: "square.and.arrow.up")
            } description: {
                Text("This version of the app can’t export to any format yet. Formats will appear here as soon as they’re available.")
            }
            .navigationTitle("Export")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { controller.cancelExport() }
                }
            }
        } else {
            let chosen = formats.first { $0.id == formatID } ?? formats[0]
            Form {
                Section("Format") {
                    Picker("Format", selection: Binding(get: { chosen.id }, set: { formatID = $0 })) {
                        ForEach(formats) { format in
                            Text(verbatim: "\(format.name) (.\(format.preferredExtension ?? ""))").tag(format.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if controller.editor.selectedID != nil {
                    Section {
                        Toggle("Selected Item Only", isOn: $selectionOnly)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Export")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { controller.cancelExport() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { controller.runExport(chosen, selectionOnly: selectionOnly) }
                }
            }
        }
    }
}

/// An exported file for the save panel (`fileExporter`). An export with companion files (OBJ +
/// MTL) is saved as one folder holding all of them, so the `.mtl` stays beside the `.obj`.
nonisolated struct ExportedFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data, .folder] }

    /// File name → contents. One entry: saved as that file; several: saved as a folder.
    let files: [(name: String, data: Data)]

    init(url: URL) throws {
        files = [(url.lastPathComponent, try Data(contentsOf: url))]
    }

    init(file: ExportedFile) throws {
        files = try file.allURLs.map { ($0.lastPathComponent, try Data(contentsOf: $0)) }
    }

    init(configuration: ReadConfiguration) throws {
        files = [("", configuration.file.regularFileContents ?? Data())]
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        if files.count == 1 { return FileWrapper(regularFileWithContents: files[0].data) }
        var children: [String: FileWrapper] = [:]
        for file in files {
            let wrapper = FileWrapper(regularFileWithContents: file.data)
            wrapper.preferredFilename = file.name
            children[file.name] = wrapper
        }
        return FileWrapper(directoryWithFileWrappers: children)
    }
}

// MARK: - Shared

private struct ProgressStageView: View {
    let title: String
    let progress: Double
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.headline)
            ProgressView(value: progress)
                .frame(maxWidth: 360)
            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: cancel)
            }
        }
    }
}

private struct FailureView: View {
    let title: String
    let message: String
    let close: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("OK", action: close)
            }
        }
    }
}
