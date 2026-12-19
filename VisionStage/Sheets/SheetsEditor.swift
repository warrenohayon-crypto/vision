//
//  SheetsEditor.swift
//  VisionStage
//
//  Sheets and PDF plots (card D3-01): the entry points (a toolbar button, the menu command
//  "Sheets…", and on the Mac File › Print… ⌘P for the current sheet), and the editor: the sheet
//  list, the page canvas, and the inspector for the sheet, its title block and the selected
//  viewport. On Mac and iPad viewports can be dragged and resized on the page; on Vision Pro the
//  page is a preview and viewports are edited in the inspector. The state and the edits are in
//  `SheetsModel`; the page is drawn by `SheetDrawing` (the same code as the PDF).
//

import SwiftUI
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageInterchange
#if os(macOS)
import AppKit
import PDFKit
#endif

extension View {
    /// Adds the sheets editor for `editor`'s document. Attach it next to `.patchSheet`.
    func sheetsEditor(editor: StageEditor) -> some View {
        modifier(SheetsEditorModifier(editor: editor))
    }
}

extension FocusedValues {
    /// The sheets of the focused document window, for the menu bar.
    @Entry var sheetsModel: SheetsModel?
}

/// The menu-bar commands (Mac, and iPad with a keyboard).
struct SheetsCommands: Commands {
    @FocusedValue(\.sheetsModel) private var model

    var body: some Commands {
        #if os(macOS)
        // Print… ⌘P prints the current sheet. Page Setup is left out: ⇧⌘P is Patch….
        CommandGroup(replacing: .printItem) {
            Button("Print…") {
                if let model { SheetPrinting.print(model) }
            }
            .keyboardShortcut("p", modifiers: [.command])
            .disabled(model == nil)
        }
        #endif
        CommandGroup(after: .importExport) {
            Button("Sheets…") { model?.isSheetPresented = true }
                .disabled(model == nil)
        }
    }
}

private struct SheetsEditorModifier: ViewModifier {
    @State private var model: SheetsModel

    init(editor: StageEditor) {
        _model = State(initialValue: SheetsModel(editor: editor))
    }

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.isSheetPresented = true
                    } label: {
                        Label("Sheets", systemImage: "doc.richtext")
                    }
                    .help("Sheets: drawings on paper, plotted to PDF")
                }
            }
            .focusedSceneValue(\.sheetsModel, model)
            #if os(macOS)
            // Print attaches its panel to this document's window, not whichever is in front.
            .background(HostWindowReader { SheetPrinting.windows.setObject($0, forKey: model) })
            #endif
            #if os(iOS)
            // iPad: the page needs the whole screen next to the list and the inspector.
            .fullScreenCover(isPresented: $model.isSheetPresented) {
                SheetsEditorView(model: model)
            }
            #else
            .sheet(isPresented: $model.isSheetPresented) {
                SheetsEditorView(model: model)
                    .sheetsEditorFrame()
            }
            #endif
    }
}

extension View {
    func sheetsEditorFrame() -> some View {
        #if os(macOS)
        frame(minWidth: 1000, idealWidth: 1300, minHeight: 620, idealHeight: 820)
        #elseif os(visionOS)
        frame(minWidth: 1100, idealWidth: 1300, minHeight: 680, idealHeight: 800)
        #else
        presentationSizing(.page)
        #endif
    }
}

// MARK: - Printing (Mac)

enum SheetPrinting {
    #if os(macOS)
    /// Each sheets model's document window (weak both ways).
    static let windows = NSMapTable<SheetsModel, NSWindow>.weakToWeakObjects()

    /// Prints the current sheet (or an automatic sheet when there are none) at full size.
    static func print(_ model: SheetsModel) {
        let title = model.editor.document.info.title
        Task { @MainActor in
            let data = await model.pdfData()
            guard let pdf = PDFDocument(data: data) else { return }
            let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
            info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
            if let page = pdf.page(at: 0) {
                // The sheet's own paper (A3 must not print cropped on the default A4): portrait
                // size plus orientation.
                let box = page.bounds(for: .mediaBox)
                info.paperSize = NSSize(width: min(box.width, box.height), height: max(box.width, box.height))
                info.orientation = box.width > box.height ? .landscape : .portrait
            }
            guard let operation = pdf.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: true) else { return }
            operation.jobTitle = title
            // The menu's model is the focused document's: print on its window (on the sheets
            // editor when that is open on it), not on whatever window happens to be key.
            let documentWindow = windows.object(forKey: model)
            if let window = documentWindow?.attachedSheet ?? documentWindow ?? NSApp.keyWindow {
                operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                operation.run()
            }
        }
    }
    #endif
}

#if os(macOS)
/// Reports the window its view is in (and nil when it leaves it).
private struct HostWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.onWindow = onWindow }
}
#endif

/// A PDF for the save panel.
struct SheetPDFFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// MARK: - Editor

struct SheetsEditorView: View {
    let model: SheetsModel
    @Environment(\.dismiss) private var dismiss
    @State private var pdfFile: SheetPDFFile?
    @State private var isExporting = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            HStack(spacing: 0) {
                SheetListColumn(model: model)
                    .frame(width: 220)
                Divider()
                Group {
                    if let sheet = model.currentSheet {
                        SheetPageCanvas(model: model, sheet: sheet)
                    } else {
                        ContentUnavailableView {
                            Label("No Sheets", systemImage: "doc.richtext")
                        } description: {
                            Text("A sheet is a page of drawings: views of the model at a set scale, with a title block. Sheets are exported together as one PDF.")
                        } actions: {
                            Button("New Sheet") { model.addSheet() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.gray.opacity(0.18))
                Divider()
                SheetInspector(model: model)
                    .frame(width: 320)
            }
            .navigationTitle(Text("Sheets"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            let all = model.sheets
                            pdfFile = SheetPDFFile(data: await model.pdfData(of: all.isEmpty ? nil : all))
                            isExporting = true
                        }
                    } label: {
                        Label("Save PDF…", systemImage: "square.and.arrow.down")
                    }
                    .help("Save every sheet as one PDF")
                }
                #if os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        SheetPrinting.print(model)
                    } label: {
                        Label("Print…", systemImage: "printer")
                    }
                    .help("Print the current sheet")
                }
                #endif
            }
            .fileExporter(isPresented: $isExporting, document: pdfFile, contentType: .pdf,
                          defaultFilename: model.pdfFileName) { _ in pdfFile = nil }
        }
        .onAppear { model.retain() }
        .onDisappear { model.release() }
    }
}

// MARK: Sheet list

private struct SheetListColumn: View {
    let model: SheetsModel

    static func paperName(_ paper: PaperSize) -> String {
        if case .custom = paper { return String(localized: "Custom", comment: "Paper size: any width and height.") }
        return paper.name
    }

    static func scaleText(_ sheet: Sheet) -> String {
        sheet.scaleText == "As shown" ? String(localized: "As shown", comment: "Sheet scale when its viewports have different scales.") : sheet.scaleText
    }

    var body: some View {
        let sheets = model.sheets
        let selection = Binding<SheetID?>(get: { model.currentSheet?.id }, set: { model.selectedSheetID = $0 })
        VStack(spacing: 0) {
            List(selection: selection) {
                ForEach(Array(sheets.enumerated()), id: \.element.id) { index, sheet in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: sheet.title.isEmpty ? String(localized: "Untitled Sheet") : sheet.title)
                            .lineLimit(1)
                        Text(verbatim: "\(sheet.number.isEmpty ? String(index + 1) : sheet.number) · \(Self.paperName(sheet.paper)) · \(Self.scaleText(sheet))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(sheet.id)
                    .contextMenu {
                        Button("Duplicate Sheet") { model.duplicateSheet(sheet.id) }
                        Button("Delete Sheet", role: .destructive) { model.deleteSheet(sheet.id) }
                    }
                }
                .onMove { model.moveSheets(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    for i in offsets.sorted(by: >) where sheets.indices.contains(i) { model.deleteSheet(sheets[i].id) }
                }
            }
            Divider()
            HStack {
                Button {
                    model.addSheet()
                } label: {
                    Label("New Sheet", systemImage: "plus")
                }
                Spacer()
                if let id = model.currentSheet?.id {
                    Button {
                        model.duplicateSheet(id)
                    } label: {
                        Label("Duplicate Sheet", systemImage: "plus.square.on.square")
                            .labelStyle(.iconOnly)
                    }
                    Button(role: .destructive) {
                        model.deleteSheet(id)
                    } label: {
                        Label("Delete Sheet", systemImage: "trash")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }
}

// MARK: Page canvas

/// The sheet drawn as it plots, fitted to the view, with the viewports' frames on top.
private struct SheetPageCanvas: View {
    let model: SheetsModel
    let sheet: Sheet

    var body: some View {
        GeometryReader { geo in
            let page = SheetDrawing.pageSize(of: sheet)
            let pad = 24.0
            let zoom = max(min((geo.size.width - 2 * pad) / page.width, (geo.size.height - 2 * pad) / page.height), 0.01)
            let origin = CGPoint(x: (geo.size.width - page.width * zoom) / 2, y: (geo.size.height - page.height * zoom) / 2)
            let mapping = PageMapping(origin: origin, zoom: zoom, pageHeight: page.height)
            let prepared = model.prepared(sheet)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.white)
                    .frame(width: page.width * zoom, height: page.height * zoom)
                    .shadow(radius: 4)
                    .offset(x: origin.x, y: origin.y)
                    .onTapGesture { model.selectedViewportID = nil }
                Canvas { context, _ in
                    context.withCGContext { cg in
                        cg.translateBy(x: origin.x, y: origin.y + page.height * zoom)
                        cg.scaleBy(x: zoom, y: -zoom)
                        SheetDrawing.draw(prepared, in: cg)
                    }
                }
                .allowsHitTesting(false)
                ForEach(sheet.viewports) { viewport in
                    ViewportFrame(model: model, sheetID: sheet.id, viewport: viewport, mapping: mapping,
                                  isSelected: model.selectedViewportID == viewport.id,
                                  isLoading: viewport.content == .drawing && prepared.viewports.first { $0.viewport.id == viewport.id }?.list == nil)
                }
            }
        }
    }
}

/// Paper millimetres to view points for a page drawn at `zoom` from `origin` (top-left).
struct PageMapping {
    var origin: CGPoint
    var zoom: CGFloat
    var pageHeight: CGFloat

    var pointsPerMillimetre: CGFloat { SheetDrawing.pointsPerMillimetre * zoom }

    /// The view rectangle of a paper rectangle (millimetres, y up).
    func rect(origin o: SIMD2<Double>, size: SIMD2<Double>) -> CGRect {
        let k = SheetDrawing.pointsPerMillimetre
        return CGRect(x: origin.x + o.x * k * zoom, y: origin.y + (pageHeight - (o.y + size.y) * k) * zoom,
                      width: size.x * k * zoom, height: size.y * k * zoom)
    }

    /// Millimetres on paper of a view translation (y down → y up).
    func millimetres(_ translation: CGSize) -> SIMD2<Double> {
        SIMD2(translation.width / pointsPerMillimetre, -translation.height / pointsPerMillimetre)
    }
}

private struct ViewportFrame: View {
    let model: SheetsModel
    let sheetID: SheetID
    let viewport: SheetViewport
    let mapping: PageMapping
    let isSelected: Bool
    let isLoading: Bool
    @State private var start: SheetViewport?

    var body: some View {
        let paper = viewport.paperRect
        let r = mapping.rect(origin: paper.origin, size: paper.size)
        ZStack(alignment: .bottomTrailing) {
            Rectangle()
                .strokeBorder(Color.accentColor.opacity(isSelected ? 1 : 0.45),
                              style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: isSelected ? [] : [5, 4]))
                .background(Color.accentColor.opacity(isSelected ? 0.06 : 0.001))
                .overlay {
                    if isLoading { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.selectedViewportID = viewport.id }
                #if !os(visionOS)
                .gesture(drag(resizing: false))
                #endif
            #if !os(visionOS)
            if isSelected {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
                    .offset(x: 5, y: 5)
                    .gesture(drag(resizing: true))
                    .help("Drag to resize the viewport (the scale stays)")
            }
            #endif
        }
        .frame(width: max(r.width, 4), height: max(r.height, 4))
        .offset(x: r.minX, y: r.minY)
        .accessibilityLabel(Text(verbatim: viewport.label))
    }

    private var dragKey: String { "sheet-viewport-\(viewport.id.uuidString)" }

    private func drag(resizing: Bool) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if start == nil {
                    start = viewport
                    model.selectedViewportID = viewport.id
                }
                guard let start else { return }
                let delta = mapping.millimetres(value.translation)
                let next = resizing ? SheetsModel.resized(start, by: delta) : SheetsModel.moved(start, by: delta)
                model.dragViewport(viewport.id, on: sheetID, key: dragKey) { $0 = next }
            }
            .onEnded { _ in
                start = nil
                model.endDrag(dragKey)
            }
    }
}

// MARK: - Inspector

private struct SheetInspector: View {
    let model: SheetsModel

    var body: some View {
        Form {
            if let sheet = model.currentSheet {
                if let viewport = model.currentViewport {
                    ViewportSection(model: model, sheetID: sheet.id, viewport: viewport)
                }
                SheetSection(model: model, sheet: sheet)
                TitleBlockSection(model: model)
            } else {
                TitleBlockSection(model: model)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SheetSection: View {
    let model: SheetsModel
    let sheet: Sheet

    var body: some View {
        let id = sheet.id
        Section {
            CommitField(title: "Number", value: sheet.number, prompt: model.editor.document.resolvedTitleBlock(for: sheet).sheetNumber) { v in
                model.editSheet(id) { $0.number = v }
            }
            CommitField(title: "Title", value: sheet.title) { v in model.editSheet(id) { $0.title = v } }
            CommitField(title: "Revision", value: sheet.revision) { v in model.editSheet(id) { $0.revision = v } }
            Picker("Paper", selection: Binding(get: { PaperChoice(sheet.paper) }, set: { choice in
                model.editSheet(id) { $0.paper = choice.paper(keeping: $0.paper) }
            })) {
                ForEach(PaperChoice.all, id: \.self) { choice in
                    Text(verbatim: choice.title).tag(choice)
                }
            }
            if case let .custom(w, h) = sheet.paper {
                SheetNumberField(title: "Width (mm)", value: w) { v in model.editSheet(id) { $0.paper = .custom(width: max(v, 50), height: h) } }
                SheetNumberField(title: "Height (mm)", value: h) { v in model.editSheet(id) { $0.paper = .custom(width: w, height: max(v, 50)) } }
            }
            Picker("Orientation", selection: Binding(get: { sheet.orientation }, set: { o in model.editSheet(id) { $0.orientation = o } })) {
                Text("Landscape").tag(PaperOrientation.landscape)
                Text("Portrait").tag(PaperOrientation.portrait)
            }
            .pickerStyle(.segmented)
            SheetNumberField(title: "Margins (mm)", value: sheet.margins.left) { v in
                model.editSheet(id) { $0.margins = PaperMargins(all: min(max(v, 0), 50)) }
            }
            Toggle("Title Block", isOn: Binding(get: { sheet.showsTitleBlock }, set: { v in model.editSheet(id) { $0.showsTitleBlock = v } }))
            Menu {
                Button("Top Plan") { model.addViewport(.top, to: id) }
                Button("Front Elevation") { model.addViewport(.front, to: id) }
                Button("Side Elevation") { model.addViewport(.side, to: id) }
                Divider()
                Button("Equipment Table") { model.addEquipmentTable(to: id) }
            } label: {
                Label("Add Viewport", systemImage: "plus.rectangle.on.rectangle")
            }
            if !sheet.viewports.isEmpty {
                Picker("Viewport", selection: Binding(get: { model.selectedViewportID }, set: { model.selectedViewportID = $0 })) {
                    Text("None").tag(SheetViewportID?.none)
                    ForEach(sheet.viewports) { vp in
                        Text(verbatim: vp.label.isEmpty ? String(localized: "Untitled Viewport") : vp.label).tag(Optional(vp.id))
                    }
                }
            }
        } header: {
            Text("Sheet")
        }
    }
}

/// The paper sizes offered: the standard ones, then Custom.
private enum PaperChoice: Hashable {
    case standard(PaperSize)
    case custom

    init(_ paper: PaperSize) {
        if case .custom = paper { self = .custom } else { self = .standard(paper) }
    }

    static let all: [PaperChoice] = PaperSize.standard.map(PaperChoice.standard) + [.custom]

    var title: String {
        switch self {
        case .standard(let p):
            let s = p.portraitSize
            return "\(p.name) (\(Self.mm(s.x)) × \(Self.mm(s.y)) mm)"
        case .custom: return String(localized: "Custom", comment: "Paper size: any width and height.")
        }
    }

    static func mm(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    func paper(keeping current: PaperSize) -> PaperSize {
        switch self {
        case .standard(let p): return p
        case .custom:
            if case .custom = current { return current }
            let s = current.portraitSize
            return .custom(width: s.x, height: s.y)
        }
    }
}

private struct TitleBlockSection: View {
    let model: SheetsModel
    @State private var isPickingLogo = false
    @State private var logoError: String?

    var body: some View {
        let block = model.titleBlock
        let doc = model.editor.document
        let fallback = model.currentSheet.map { doc.resolvedTitleBlock(for: $0) }
        Section {
            CommitField(title: "Project", value: block.project, prompt: fallback?.project ?? doc.info.title) { v in model.editTitleBlock { $0.project = v } }
            CommitField(title: "Venue", value: block.venue, prompt: fallback?.venue ?? "") { v in model.editTitleBlock { $0.venue = v } }
            CommitField(title: "Date", value: block.date, prompt: fallback?.date ?? "") { v in model.editTitleBlock { $0.date = v } }
            CommitField(title: "Drawn By", value: block.drawnBy) { v in model.editTitleBlock { $0.drawnBy = v } }
            HStack {
                Text("Logo")
                Spacer()
                if block.logo != nil {
                    Button("Remove", role: .destructive) { model.editTitleBlock { $0.logo = nil } }
                }
                Button(block.logo == nil ? String(localized: "Choose…") : String(localized: "Replace…")) { isPickingLogo = true }
            }
            if let logoError {
                Text(verbatim: logoError).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Title Block (All Sheets)")
        } footer: {
            Text("Empty fields use the event details. The scale comes from the sheet’s viewports.")
        }
        .fileImporter(isPresented: $isPickingLogo, allowedContentTypes: [.png, .jpeg]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if data.count > TitleBlockInfo.maxLogoBytes {
                logoError = String(localized: "The logo must be 512 KB or smaller.")
            } else {
                logoError = nil
                model.editTitleBlock { $0.logo = data }
            }
        }
    }
}

private struct ViewportSection: View {
    let model: SheetsModel
    let sheetID: SheetID
    let viewport: SheetViewport

    var body: some View {
        let id = viewport.id
        let edit: ((inout SheetViewport) -> Void) -> Void = { body in model.editViewport(id, on: sheetID, body) }
        Section {
            CommitField(title: "Name", value: viewport.name) { v in edit { $0.name = v } }
            if viewport.content == .drawing {
                Picker("View", selection: Binding(get: { viewport.projection }, set: { p in
                    edit { $0.projection = p; if p != .top { $0.showsNorthArrow = false } }
                })) {
                    Text("Top").tag(PlanProjection.top)
                    Text("Front").tag(PlanProjection.front)
                    Text("Side").tag(PlanProjection.side)
                }
                .pickerStyle(.segmented)
                Picker("Scale", selection: Binding(get: { DrawingScale.standard.contains(viewport.scale) ? viewport.scale : -1 },
                                                   set: { s in if s > 0 { edit { $0.scale = s } } })) {
                    ForEach(DrawingScale.standard, id: \.self) { s in Text(verbatim: DrawingScale.label(s)).tag(s) }
                    Text("Custom").tag(-1.0)
                }
                SheetNumberField(title: "Scale 1:", value: viewport.scale) { v in if v > 0 { edit { $0.scale = v } } }
                SheetNumberField(title: "Line Weight ×", value: viewport.lineWeightScale) { v in edit { $0.lineWeightScale = min(max(v, 0.1), 10) } }
                Toggle("Scale Bar", isOn: Binding(get: { viewport.showsScaleBar }, set: { v in edit { $0.showsScaleBar = v } }))
                if viewport.projection == .top {
                    Toggle("North Arrow", isOn: Binding(get: { viewport.showsNorthArrow }, set: { v in edit { $0.showsNorthArrow = v } }))
                }
            }
            SheetNumberField(title: "Position X (mm)", value: viewport.paperCenter.x) { v in edit { $0.paperCenter.x = v } }
            SheetNumberField(title: "Position Y (mm)", value: viewport.paperCenter.y) { v in edit { $0.paperCenter.y = v } }
            if viewport.content == .drawing {
                let size = viewport.cropSize, centre = viewport.cropCenter
                SheetNumberField(title: "Crop Width (m)", value: size.x) { v in edit { $0.setCrop(center: centre, size: SIMD2(v, size.y)) } }
                SheetNumberField(title: "Crop Height (m)", value: size.y) { v in edit { $0.setCrop(center: centre, size: SIMD2(size.x, v)) } }
                SheetNumberField(title: "Crop Centre X (m)", value: centre.x) { v in edit { $0.setCrop(center: SIMD2(v, centre.y), size: size) } }
                SheetNumberField(title: "Crop Centre Y (m)", value: centre.y) { v in edit { $0.setCrop(center: SIMD2(centre.x, v), size: size) } }
                Button("Fit Crop to Model") { model.fitCropToModel(id, on: sheetID) }
                VisibilityList(model: model, sheetID: sheetID, viewport: viewport)
            } else {
                SheetNumberField(title: "Width (mm)", value: viewport.tableSize.x) { v in edit { $0.tableSize.x = max(v, 20) } }
                SheetNumberField(title: "Height (mm)", value: viewport.tableSize.y) { v in edit { $0.tableSize.y = max(v, 20) } }
            }
            Button("Delete Viewport", role: .destructive) { model.deleteViewport(id, from: sheetID) }
        } header: {
            Text("Viewport")
        }
    }
}

/// Per-viewport layer and class visibility (over the document's own).
private struct VisibilityList: View {
    let model: SheetsModel
    let sheetID: SheetID
    let viewport: SheetViewport

    var body: some View {
        let doc = model.editor.document
        DisclosureGroup("Layers and Classes in This Viewport") {
            ForEach(doc.layers) { layer in
                Toggle(isOn: Binding(get: { viewport.visibility.isVisible(layer) }, set: { shown in
                    model.editViewport(viewport.id, on: sheetID) { $0.visibility.layers[layer.id] = shown == layer.isVisible ? nil : shown }
                })) {
                    Label { Text(verbatim: layer.name) } icon: { Image(systemName: "square.3.layers.3d") }
                }
            }
            ForEach(doc.classes.sortedByID.filter { $0.id != StageClass.none.id }) { cls in
                Toggle(isOn: Binding(get: { viewport.visibility.isVisible(cls) }, set: { shown in
                    model.editViewport(viewport.id, on: sheetID) { $0.visibility.classes[cls.id] = shown == cls.isVisible ? nil : shown }
                })) {
                    Label { Text(verbatim: cls.name) } icon: { Image(systemName: "tag") }
                }
            }
        }
    }
}

// MARK: - Fields

/// A text field committed when editing ends (Return or leaving the field). Empty is allowed.
private struct CommitField: View {
    let title: LocalizedStringKey
    let value: String
    var prompt: String = ""
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: prompt.isEmpty ? nil : Text(verbatim: prompt))
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in if !focused { apply() } }
            .onChange(of: value, initial: true) { _, newValue in if !isFocused { text = newValue } }
    }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != value { commit(trimmed) }
    }
}

/// A number committed when editing ends; text that isn't a number goes back.
private struct SheetNumberField: View {
    let title: LocalizedStringKey
    let value: Double
    let commit: (Double) -> Void
    @State private var number: Double = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, value: $number, format: .number.precision(.fractionLength(0...3)))
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in if !focused { apply() } }
            .onChange(of: value, initial: true) { _, newValue in if !isFocused { number = newValue } }
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
    }

    private func apply() {
        guard number.isFinite, abs(number - value) > 1e-9 else { return }
        commit(number)
    }
}
