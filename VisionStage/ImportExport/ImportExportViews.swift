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
            Button("Importer…") { controller?.beginImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(controller == nil || controller?.isBusy == true)
            Button("Exporter…") { controller?.beginExport() }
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
                        Button("Importer…", systemImage: "square.and.arrow.down") { controller.beginImport() }
                        Button("Exporter…", systemImage: "square.and.arrow.up") { controller.beginExport() }
                    } label: {
                        Label("Importer / Exporter", systemImage: "arrow.up.arrow.down.circle")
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
                ProgressStageView(title: "Import de « \(request.fileName) »…", progress: controller.progress) {
                    controller.cancelImport()
                }
            case let .review(prepared, summary):
                ImportReportView(summary: summary) { kind, skip in controller.setSkipped(kind, skip) }
                    .navigationTitle("Rapport d’import")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Annuler") { controller.cancelImport() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(prepared.isNoOp ? "Fermer" : "Ajouter au document") { controller.applyImport() }
                        }
                    }
            case .done(let summary):
                ImportReportView(summary: summary, isApplied: true)
                    .navigationTitle("Import terminé")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Terminé") { controller.cancelImport() }
                        }
                    }
            case .failed(let message):
                FailureView(title: "Import impossible", message: message) { controller.cancelImport() }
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
            Section("Fichier") {
                LabeledContent("Nom", value: request.fileName)
                LabeledContent("Format détecté", value: request.format.name)
            }
            Section {
                Picker("Unités", selection: $settings.unit) {
                    Text("Selon le fichier").tag(LinearUnit?.none)
                    ForEach(LinearUnit.common, id: \.self) { unit in
                        Text(ImportLabels.unit(unit)).tag(LinearUnit?.some(unit))
                    }
                }
                Picker("Axe vertical", selection: $settings.upAxis) {
                    Text("Selon le fichier").tag(UpAxis?.none)
                    ForEach(UpAxis.allCases, id: \.self) { axis in
                        Text(ImportLabels.upAxis(axis)).tag(UpAxis?.some(axis))
                    }
                }
            } header: {
                Text("Lecture")
            } footer: {
                Text("Gardez « Selon le fichier » sauf si l’import arrive à la mauvaise taille ou couché sur le côté.")
            }
            Section("Placement") {
                Picker("Origine", selection: $settings.origin) {
                    ForEach(ImportSettings.Origin.allCases, id: \.self) { origin in
                        Text(origin.label).tag(origin)
                    }
                }
                Picker("Calque", selection: $settings.layer) {
                    if ImportSettings.keepsSourceLayers(request.format) {
                        Text("Calques du fichier").tag(ImportSettings.Layer.fileLayers)
                    }
                    Text("Nouveau calque").tag(ImportSettings.Layer.newLayer)
                    ForEach(layers) { layer in
                        Text(layer.name).tag(ImportSettings.Layer.existing(layer.id))
                    }
                }
                if settings.layer == .newLayer {
                    TextField("Nom du nouveau calque", text: $settings.newLayerName)
                }
                if settings.origin != .keep,
                   let stored = ImportOriginMemory.stored(in: controller.editor.document, origin: settings.origin,
                                                          formatID: request.format.id, fileName: request.fileName) {
                    Toggle(isOn: $settings.reuseStoredOrigin) {
                        Text("Même décalage que l’import précédent")
                        Text("\(ImportReportSummary.metres(stored.x)), \(ImportReportSummary.metres(stored.y)), \(ImportReportSummary.metres(stored.z)) m : le fichier retombe au même endroit même s’il a changé.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Importer")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Annuler") { controller.cancelImport() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Importer") { controller.runImport(settings) }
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
                    Label("Ajouté au document. « Annuler » le retire en une fois.", systemImage: "arrow.uturn.backward")
                } else if summary.isNoOp {
                    Label("Rien à changer : ce fichier est déjà dans le document tel quel.", systemImage: "equal.circle")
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
                                Text("Conservés tels quels.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(isApplied ? "Objets remplacés" : "Ce qui sera perdu")
                } footer: {
                    if setSkipped != nil, !isApplied {
                        Text("Une option cochée garde ces objets tels qu’ils sont ; leur nom, leur position et leur calque suivent quand même le fichier.")
                    }
                }
            }
            if !summary.placement.isEmpty {
                Section(isApplied ? "Dans le document" : "Ce que l’import va faire") {
                    ForEach(summary.placement, id: \.self) { Text($0) }
                }
            }
            if summary.size != nil || !summary.decisions.isEmpty {
                Section("Lecture") {
                    if let size = summary.size { Text(size) }
                    ForEach(summary.decisions, id: \.self) { Text($0) }
                }
            }
            if !summary.warnings.isEmpty {
                Section("Avertissements") {
                    ForEach(summary.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if !summary.rows.isEmpty {
                Section("Détail") {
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
                Section("Approximé ou non importé") {
                    ForEach(summary.issues) { issue in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(issue.text, systemImage: issue.isLost ? "xmark.circle" : "circle.lefthalf.filled")
                                .foregroundStyle(issue.isLost ? .red : .orange)
                            Text(issue.category).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if summary.hiddenIssueCount > 0 {
                        Text("… et \(summary.hiddenIssueCount) autres messages non affichés.").foregroundStyle(.secondary)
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
            Text("\(row.converted)").foregroundStyle(.primary)
            if row.approximated > 0 { Text("≈ \(row.approximated)").foregroundStyle(.orange) }
            if row.lost > 0 { Text("✕ \(row.lost)").foregroundStyle(.red) }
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
                ProgressStageView(title: "Export \(format.name)…", progress: controller.progress) {
                    controller.cancelExport()
                }
            case let .done(file, summary):
                ImportReportView(summary: summary)
                    .safeAreaInset(edge: .bottom) {
                        HStack {
                            ShareLink(items: file.allURLs) { Label("Partager…", systemImage: "square.and.arrow.up") }
                            Button("Enregistrer dans Fichiers…", systemImage: "folder") {
                                saveDocument = try? ExportedFileDocument(file: file)
                                isSaving = saveDocument != nil
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                    }
                    .navigationTitle("Export prêt")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Terminé") { controller.cancelExport() }
                        }
                    }
                    .fileExporter(isPresented: $isSaving, document: saveDocument,
                                  contentType: file.companions.isEmpty
                                      ? (UTType(filenameExtension: file.url.pathExtension) ?? .data) : .folder,
                                  defaultFilename: file.companions.isEmpty
                                      ? file.fileName : file.url.deletingPathExtension().lastPathComponent) { _ in }
            case .failed(let message):
                FailureView(title: "Export impossible", message: message) { controller.cancelExport() }
            }
        }
    }

    @ViewBuilder private var chooser: some View {
        let formats = controller.exportableFormats
        if formats.isEmpty {
            ContentUnavailableView {
                Label("Aucun format d’export", systemImage: "square.and.arrow.up")
            } description: {
                Text("Cette version de l’app ne sait encore exporter dans aucun format. Les formats apparaîtront ici dès qu’ils seront disponibles.")
            }
            .navigationTitle("Exporter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { controller.cancelExport() }
                }
            }
        } else {
            let chosen = formats.first { $0.id == formatID } ?? formats[0]
            Form {
                Section("Format") {
                    Picker("Format", selection: Binding(get: { chosen.id }, set: { formatID = $0 })) {
                        ForEach(formats) { format in
                            Text("\(format.name) (.\(format.preferredExtension ?? ""))").tag(format.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if controller.editor.selectedID != nil {
                    Section {
                        Toggle("Uniquement l’élément sélectionné", isOn: $selectionOnly)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Exporter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { controller.cancelExport() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Exporter") { controller.runExport(chosen, selectionOnly: selectionOnly) }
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
                Button("Annuler", action: cancel)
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
