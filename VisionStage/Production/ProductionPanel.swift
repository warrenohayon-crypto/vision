//
//  ProductionPanel.swift
//  VisionStage
//
//  The "Rigging & Power" panel (card P1-02): rigging loads per point and per truss run, the 3D
//  load overlay switch, power per circuit and phase with a bar chart, circuit editors and
//  auto-assign. Every figure is an ESTIMATE: both tabs open with the disclaimer, which cannot be
//  hidden. On Mac and iPad the panel floats over the 3D / plan view (objects can still be picked
//  there to edit their values); on Apple Vision Pro it is a sheet. Menu: Rigging & Power… ⇧⌘J.
//  State and recomputing: `ProductionController`; edits: `StageEditor+Production.swift`.
//

import Charts
import SwiftUI
import VisionStageCore

extension View {
    /// Adds the Rigging & Power panel for `editor`'s document.
    func riggingAndPower(editor: StageEditor) -> some View {
        modifier(ProductionPanelModifier(editor: editor))
    }
}

extension FocusedValues {
    /// Rigging & Power of the focused document window, for the menu bar.
    @Entry var productionController: ProductionController?
}

/// Menu-bar command (Mac, and iPad with a keyboard).
struct ProductionCommands: Commands {
    @FocusedValue(\.productionController) private var controller

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Rigging & Power…") { controller?.isPanelPresented = true }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(controller == nil)
        }
    }
}

private struct ProductionPanelModifier: ViewModifier {
    let editor: StageEditor

    func body(content: Content) -> some View {
        @Bindable var controller = ProductionController.for(editor)
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        controller.isPanelPresented.toggle()
                    } label: {
                        Label("Rigging & Power", systemImage: "scalemass")
                    }
                    .help("Estimated rigging loads and power per phase")
                }
            }
            .focusedSceneValue(\.productionController, controller)
            #if os(visionOS)
            .sheet(isPresented: $controller.isPanelPresented) {
                NavigationStack {
                    ProductionPanel(editor: editor, controller: controller)
                        .navigationTitle("Rigging & Power")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { controller.isPanelPresented = false }
                            }
                        }
                }
                .frame(minWidth: 620, idealWidth: 700, minHeight: 640, idealHeight: 820)
            }
            #else
            .overlay(alignment: .topLeading) {
                if controller.isPanelPresented {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Rigging & Power").font(.headline)
                            Spacer()
                            Button {
                                controller.isPanelPresented = false
                            } label: {
                                Label("Close", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Close the panel")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        Divider()
                        ProductionPanel(editor: editor, controller: controller)
                    }
                    .frame(width: 420)
                    .frame(maxHeight: 760)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                    .shadow(radius: 12)
                    .padding(12)
                }
            }
            #endif
    }
}

// MARK: - The panel

struct ProductionPanel: View {
    let editor: StageEditor
    @Bindable var controller: ProductionController
    @State private var tab = Tab.rigging

    enum Tab: Hashable { case rigging, power }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EstimateBanner(tab: tab)
            Picker("Section", selection: $tab) {
                Text("Rigging").tag(Tab.rigging)
                Text("Power").tag(Tab.power)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            switch tab {
            case .rigging: RiggingTab(editor: editor, controller: controller)
            case .power: PowerTab(editor: editor, controller: controller)
            }
        }
        .padding(.top, 8)
    }
}

/// The disclaimer at the top of each tab. Always shown.
private struct EstimateBanner: View {
    let tab: ProductionPanel.Tab

    var body: some View {
        Label {
            switch tab {
            case .rigging: Text("Estimate — not a structural calculation; must be verified by a qualified rigger/engineer.")
            case .power: Text("Estimate — not an electrical design; loads and breakers must be verified by a qualified electrician.")
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Formatting

enum ProductionFormat {
    static func kg(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0...1)))) kg" }
    static func kgPerMetre(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0...1)))) kg/m" }
    static func metres(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0...2)))) m" }
    static func watts(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0)))) W" }
    static func amps(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(1)))) A" }
    static func percent(_ fraction: Double) -> String { (fraction).formatted(.percent.precision(.fractionLength(0))) }

    static func color(_ s: RiggingAnalysis.Severity) -> Color {
        switch s { case .green: .green; case .amber: .orange; case .red: .red }
    }

    static func color(_ s: PowerAnalysis.Status) -> Color {
        switch s { case .ok: .green; case .caution: .orange; case .overloaded: .red }
    }

    static func text(_ s: RiggingAnalysis.Status) -> String {
        switch s {
        case .ok: String(localized: "OK")
        case .noRating: String(localized: "No rating data")
        case .caution: String(localized: "Near limit")
        case .incomplete: String(localized: "Incomplete weight data")
        case .overloaded: String(localized: "Overloaded")
        case .uplift: String(localized: "Uplift")
        case .unstable: String(localized: "Unsupported or unstable")
        }
    }

    static func text(_ s: PowerAnalysis.Status) -> String {
        switch s {
        case .ok: String(localized: "OK")
        case .caution: String(localized: "Near limit")
        case .overloaded: String(localized: "Over breaker rating")
        }
    }

    static func text(_ s: PowerSystem) -> String {
        switch s {
        case .threePhase400: String(localized: "400 V three-phase (230 V per phase)")
        case .singlePhase230: String(localized: "230 V single-phase")
        case .threePhase208: String(localized: "208 V three-phase (120 V per phase)")
        case .singlePhase120: String(localized: "120 V single-phase")
        }
    }
}

/// A number field that applies its value when editing ends (return or focus leaves); empty = none.
struct ProductionNumberField: View {
    let title: LocalizedStringKey
    let unit: String
    let value: Double?
    let apply: (Double?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, text: $text, prompt: Text("None"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 90)
                    .focused($focused)
                    .onSubmit(commit)
                    #if os(iOS) || os(visionOS)
                    .keyboardType(.decimalPad)
                    #endif
                Text(verbatim: unit).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
        .onChange(of: value) { load() }
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    private func load() {
        text = value.map { $0.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } ?? ""
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { apply(nil); return }
        let parsed = (try? Double(trimmed, format: .number)) ?? Double(trimmed.replacingOccurrences(of: ",", with: "."))
        if let parsed, parsed.isFinite, parsed >= 0 { apply(parsed) } else { load() }
    }
}

// MARK: - Rigging

private struct RiggingTab: View {
    let editor: StageEditor
    @Bindable var controller: ProductionController

    var body: some View {
        Form {
            Section {
                Toggle("Show Loads in 3D", isOn: $controller.showsOverlay)
                if controller.showsOverlay {
                    HStack(spacing: 12) {
                        legend(.green, "Within limit")
                        legend(.amber, "Near limit or data missing")
                        legend(.red, "Over limit or unstable")
                    }
                    .font(.caption)
                }
            }
            if let analysis = controller.rigging {
                content(analysis)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            selectionSection
            Section {
                Text("Method: each straight truss run is a beam on its rigging points (continuous beam, three-moment equation, rigid points at equal trim); each point is checked with the larger of that and the run cut at every point. Truss weight from the catalog per metre, attached items as point loads, hoist weight added at the anchor (motor-up). No dynamic factors, bridles or horizontal forces.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("About These Figures")
            }
        }
        .formStyle(.grouped)
    }

    private func legend(_ s: RiggingAnalysis.Severity, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Circle().fill(ProductionFormat.color(s)).frame(width: 9, height: 9)
            Text(text)
        }
    }

    @ViewBuilder
    private func content(_ a: RiggingAnalysis) -> some View {
        if a.points.isEmpty && a.runs.isEmpty {
            ContentUnavailableView("No Rigging Points or Truss",
                                   systemImage: "scalemass",
                                   description: Text("Add truss spans and hoists from the library. A hoist holds a truss run when it is attached to a span or placed above it."))
        } else {
            Section {
                LabeledContent("Rigging Points") { Text(a.points.count, format: .number) }
                LabeledContent("Hung Weight") { Text(verbatim: ProductionFormat.kg(a.totalHungWeight)) }
                LabeledContent("Total Anchor Load") { Text(verbatim: ProductionFormat.kg(a.totalAnchorLoad)) }
            } header: {
                Text("Totals")
            }
            ForEach(Array(a.runs.enumerated()), id: \.offset) { index, run in
                Section {
                    LabeledContent("Length") { Text(verbatim: ProductionFormat.metres(run.length)) }
                    LabeledContent("Total Load") { Text(verbatim: ProductionFormat.kg(run.totalLoad)) }
                    if run.longestBay > 0 { LabeledContent("Longest Span Between Points") { Text(verbatim: ProductionFormat.metres(run.longestBay)) } }
                    if run.longestCantilever > 0 { LabeledContent("Longest Cantilever") { Text(verbatim: ProductionFormat.metres(run.longestCantilever)) } }
                    LabeledContent("Truss Rating") { Text(ratingText(run.ratingCheck)) }
                    ForEach(run.pointIDs, id: \.self) { id in
                        if let p = a.point(id) { PointRow(point: p) { editor.selectedID = id } }
                    }
                    if run.kind == .unsupported {
                        Button("Add Rigging Points at Both Ends") { editor.addEndPoints(to: run) }
                    }
                    ForEach(runNotes(run, index: index, in: a), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                } header: {
                    HStack {
                        Text(verbatim: run.name)
                        Spacer()
                        statusBadge(run.status)
                    }
                }
            }
            let free = a.points.filter { $0.runIndex == nil }
            if !free.isEmpty {
                Section {
                    ForEach(free) { p in PointRow(point: p) { editor.selectedID = p.id } }
                } header: {
                    Text("Points Not on a Truss")
                }
            }
            let warnings = warningTexts(a)
            if !warnings.isEmpty {
                Section {
                    ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout) }
                } header: {
                    Text("Warnings")
                }
            }
        }
    }

    private func statusBadge(_ s: RiggingAnalysis.Status) -> some View {
        Text(ProductionFormat.text(s))
            .font(.caption.weight(.semibold))
            .foregroundStyle(ProductionFormat.color(s.severity))
    }

    private func ratingText(_ c: RiggingAnalysis.RatingCheck) -> String {
        switch c {
        case .noRatingData: String(localized: "No rating data")
        case .withinRating: String(localized: "Within entered allowable load")
        case .overRating: String(localized: "Over entered allowable load")
        }
    }

    private func runNotes(_ run: RiggingAnalysis.Run, index: Int, in a: RiggingAnalysis) -> [String] {
        var notes: [String] = []
        switch run.kind {
        case .unsupported: notes.append(String(localized: "No rigging point holds this run."))
        case .unstable: notes.append(String(localized: "Only one rigging point: the run is not stable."))
        default: break
        }
        if run.hasUplift { notes.append(String(localized: "A point would have to push up (uplift): move points or add one at the cantilever end.")) }
        if !run.itemsWithoutWeight.isEmpty { notes.append(String(localized: "Some items on this run have no weight data: loads are lower bounds.")) }
        if run.touchesOtherRun { notes.append(String(localized: "Joins another run: analysed as a separate straight beam.")) }
        return notes
    }

    private func warningTexts(_ a: RiggingAnalysis) -> [String] {
        var texts: [String] = []
        let over = a.points.filter { $0.status == .overloaded }.count
        if over > 0 { texts.append(String(localized: "Rigging points over their working load limit: \(over)")) }
        let unrated = a.points.filter { $0.workingLoadLimit == nil }.count
        if unrated > 0 { texts.append(String(localized: "Rigging points without a working load limit: \(unrated)")) }
        for issue in a.issues {
            switch issue {
            case .verticalSpansSkipped(let n): texts.append(String(localized: "Vertical truss spans not analysed: \(n)"))
            case .flownItemsNotRigged(let n): texts.append(String(localized: "Flown items with no rigging point or truss above them (not in any load): \(n)"))
            case .itemsAttachedByPosition(let n): texts.append(String(localized: "Flown items counted on a truss by position (not attached to it): \(n)"))
            default: break
            }
        }
        return texts
    }

    // MARK: Selection

    @ViewBuilder
    private var selectionSection: some View {
        if let id = editor.selectedID, let node = editor.document.node(id) {
            if node.kind.parametric?.typeID == .support {
                Section {
                    let point = controller.rigging?.point(id)
                    if let point {
                        LabeledContent("Design Load") { Text(verbatim: ProductionFormat.kg(point.designLoad)) }
                        LabeledContent("Continuous Beam") { Text(verbatim: ProductionFormat.kg(point.continuousLoad)) }
                        LabeledContent("Cut at Points") { Text(verbatim: ProductionFormat.kg(point.segmentLoad)) }
                        if point.directLoad > 0 { LabeledContent("Hung Directly") { Text(verbatim: ProductionFormat.kg(point.directLoad)) } }
                        LabeledContent("Anchor Load") { Text(verbatim: ProductionFormat.kg(point.anchorLoad)) }
                    }
                    let catalogWLL = StageItems.productID(of: node).flatMap { HoistRatings.workingLoadLimits[$0] }
                    ProductionNumberField(title: "Working Load Limit", unit: "kg",
                                          value: ProductionEstimate.number(ProductionEstimate.Key.workingLoadLimit, in: node.foreignData)) {
                        editor.setWorkingLoadLimit($0, of: id)
                    }
                    Text(catalogWLL.map { String(localized: "Catalog value: \(ProductionFormat.kg($0)). Leave empty to use it.") }
                         ?? String(localized: "No catalog rating: enter the WLL from the hoist's plate or certificate."))
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text(verbatim: node.name)
                }
                .id(id)   // fresh fields per node, so a pending entry never lands on the next selection
            } else if TrussSection.resolve(node, catalog: .bundled) != nil {
                Section {
                    ProductionNumberField(title: "Cable Allowance", unit: "kg/m",
                                          value: ProductionEstimate.number(ProductionEstimate.Key.cableAllowance, in: node.foreignData)) {
                        editor.setCableAllowance($0, of: id)
                    }
                    ProductionNumberField(title: "Allowable Uniform Load", unit: "kg/m",
                                          value: ProductionEstimate.number(ProductionEstimate.Key.allowableUniformLoad, in: node.foreignData)) {
                        editor.setAllowableUniformLoad($0, of: id)
                    }
                    ProductionNumberField(title: "Allowable Centre Point Load", unit: "kg",
                                          value: ProductionEstimate.number(ProductionEstimate.Key.allowablePointLoad, in: node.foreignData)) {
                        editor.setAllowablePointLoad($0, of: id)
                    }
                    Text("Take allowable loads from the manufacturer's load table for the span length used.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text(verbatim: node.name)
                }
                .id(id)
            }
        }
    }
}

private struct PointRow: View {
    let point: RiggingAnalysis.Point
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Circle().fill(ProductionFormat.color(point.status.severity)).frame(width: 10, height: 10)
                    Text(verbatim: point.name).lineLimit(1)
                    Spacer()
                    Text(verbatim: ProductionFormat.kg(point.designLoad)).monospacedDigit()
                    if let wll = point.workingLoadLimit {
                        Text(verbatim: "/ \(ProductionFormat.kg(wll))").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let u = point.utilisation {
                    ProgressView(value: min(u, 1))
                        .tint(ProductionFormat.color(point.status.severity))
                }
                if point.status != .ok {
                    Text(ProductionFormat.text(point.status)).font(.caption).foregroundStyle(ProductionFormat.color(point.status.severity))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Select this rigging point")
    }
}

// MARK: - Power

private struct PowerTab: View {
    let editor: StageEditor
    @Bindable var controller: ProductionController

    private static let breakers: [Double] = [6, 10, 13, 15, 16, 20, 25, 30, 32, 40, 50, 63, 125]
    private static let powerFactors: [Double] = [1, 0.95, 0.9, 0.85, 0.8, 0.7]

    var body: some View {
        Form {
            let setup = editor.powerSetup
            Section {
                Picker("Supply", selection: Binding(get: { setup.system }, set: { s in
                    var next = editor.powerSetup
                    next.system = s
                    if s.lineVoltage == nil { for i in next.circuits.indices { next.circuits[i].phase = .l1 } }
                    editor.setPowerSetup(next)
                })) {
                    ForEach(PowerSystem.allCases, id: \.self) { Text(ProductionFormat.text($0)).tag($0) }
                }
                Picker("Power Factor", selection: Binding(get: { setup.effectivePowerFactor }, set: { pf in
                    var next = editor.powerSetup
                    next.powerFactor = pf
                    editor.setPowerSetup(next)
                })) {
                    ForEach(Self.powerFactors, id: \.self) { Text($0.formatted(.number.precision(.fractionLength(2)))).tag($0) }
                }
            } header: {
                Text("Supply")
            }
            if let p = controller.power {
                phases(p)
                circuits(p)
                devices(p)
                warnings(p)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            selection
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func phases(_ p: PowerAnalysis) -> some View {
        Section {
            Chart(p.phases, id: \.phase) { ph in
                BarMark(x: .value("Phase", ph.phase.rawValue), y: .value("Current (A)", ph.amps))
                    .foregroundStyle(by: .value("Phase", ph.phase.rawValue))
                    .annotation(position: .top) {
                        Text(verbatim: ProductionFormat.amps(ph.amps)).font(.caption2).monospacedDigit()
                    }
            }
            .chartLegend(.hidden)
            .chartYAxisLabel { Text("Current (A)") }
            .frame(height: 150)
            LabeledContent("Total") { Text(verbatim: ProductionFormat.watts(p.totalWatts)) }
            LabeledContent("Not Assigned") { Text(verbatim: ProductionFormat.watts(p.unassignedWatts)) }
            if let imbalance = p.imbalancePercent {
                LabeledContent("Phase Imbalance") {
                    Text(verbatim: ProductionFormat.percent(imbalance / 100))
                        .foregroundStyle(imbalance > PowerAnalysis.imbalanceWarning ? .orange : .primary)
                }
            }
        } header: {
            Text("Per Phase")
        }
    }

    @ViewBuilder
    private func circuits(_ p: PowerAnalysis) -> some View {
        Section {
            HStack {
                Button("Auto-Assign") { editor.autoAssignCircuits(reassignAll: false) }
                    .help("Put unassigned devices on circuits, balancing the phases (adds circuits as needed)")
                Button("Rebalance All") { editor.autoAssignCircuits(reassignAll: true) }
                    .help("Reassign every device to balance the phases")
                Spacer()
                Button {
                    editor.addCircuit(loads: p)
                } label: {
                    Label("Add Circuit", systemImage: "plus")
                }
            }
            .buttonStyle(.bordered)
            ForEach(p.circuits) { c in
                CircuitRow(editor: editor, circuit: c, phases: p.setup.system.phases, breakers: Self.breakers)
            }
        } header: {
            Text("Circuits")
        }
    }

    @ViewBuilder
    private func devices(_ p: PowerAnalysis) -> some View {
        let unassigned = p.devices.filter { $0.circuitID == nil }
        if !unassigned.isEmpty {
            Section {
                ForEach(unassigned) { d in
                    Button {
                        editor.selectedID = d.id
                    } label: {
                        HStack {
                            Text(verbatim: d.name).lineLimit(1)
                            Spacer()
                            Text(verbatim: ProductionFormat.watts(d.watts)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Not Assigned")
            }
        }
    }

    @ViewBuilder
    private func warnings(_ p: PowerAnalysis) -> some View {
        let texts: [String] = p.issues.compactMap { issue in
            switch issue {
            case .circuitOverloaded(let id): String(localized: "Over breaker rating: \(p.setup.circuit(id)?.name ?? id)")
            case .circuitNearLimit(let id): String(localized: "Near breaker rating: \(p.setup.circuit(id)?.name ?? id)")
            case .unassigned, .imbalance: nil
            case .unknownCircuit(let n): String(localized: "Devices on a removed circuit (treated as not assigned): \(n)")
            case .fixturesWithoutPower(let n): String(localized: "Fixtures without power data (totals are low): \(n)")
            case .phaseNotInSupply(let id): String(localized: "Circuit on a phase the supply doesn't have: \(p.setup.circuit(id)?.name ?? id)")
            }
        }
        if !texts.isEmpty {
            Section {
                ForEach(texts, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout) }
            } header: {
                Text("Warnings")
            }
        }
    }

    @ViewBuilder
    private var selection: some View {
        if let id = editor.selectedID, let node = editor.document.node(id), StageItems.isItem(node) {
            Section {
                let product = StageItems.productID(of: node).flatMap { ProductCatalog.bundled.product(id: $0) }
                if let product, product.power > 0 {
                    LabeledContent("Catalog Power") { Text(verbatim: ProductionFormat.watts(Double(product.power * StageItems.units(of: node)))) }
                }
                ProductionNumberField(title: "Power Override", unit: "W",
                                      value: ProductionEstimate.number(ProductionEstimate.Key.powerWatts, in: node.foreignData)) {
                    editor.setPowerOverride($0, of: id)
                }
                Picker("Circuit", selection: Binding(get: { node.foreignData[ProductionEstimate.Key.powerCircuit] ?? "" }, set: { c in
                    editor.assignCircuit(c.isEmpty ? nil : c, to: [id])
                })) {
                    Text("Not Assigned").tag("")
                    ForEach(editor.powerSetup.circuits) { c in Text(verbatim: "\(c.name) · \(c.phase.rawValue)").tag(c.id) }
                }
                Text("An override of 0 W leaves the device out of the totals.").font(.caption).foregroundStyle(.secondary)
            } header: {
                Text(verbatim: node.name)
            }
            .id(id)
        }
    }
}

private struct CircuitRow: View {
    let editor: StageEditor
    let circuit: PowerAnalysis.Circuit
    let phases: [PowerPhase]
    let breakers: [Double]
    @State private var name = ""
    @State private var distro = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(ProductionFormat.color(circuit.status)).frame(width: 10, height: 10)
                TextField("Name", text: $name).onSubmit { commit() }
                Spacer()
                Text(verbatim: "\(ProductionFormat.amps(circuit.amps)) · \(ProductionFormat.watts(circuit.watts))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button(role: .destructive) {
                    editor.removeCircuit(circuit.id)
                } label: {
                    Label("Remove Circuit", systemImage: "trash").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Remove the circuit and unplug its devices")
            }
            HStack {
                Picker("Phase", selection: Binding(get: { circuit.circuit.phase }, set: { ph in
                    var c = circuit.circuit; c.phase = ph; editor.updateCircuit(c)
                })) {
                    ForEach(PowerPhase.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                }
                .disabled(phases.count == 1 && circuit.circuit.phase == .l1)
                Picker("Breaker", selection: Binding(get: { circuit.circuit.breakerAmps }, set: { a in
                    var c = circuit.circuit; c.breakerAmps = a; editor.updateCircuit(c)
                })) {
                    ForEach(Array(Set(breakers + [circuit.circuit.breakerAmps])).sorted(), id: \.self) {
                        Text(verbatim: "\($0.formatted()) A").tag($0)
                    }
                }
            }
            TextField("Distro", text: $distro).onSubmit { commit() }.font(.caption)
            if let f = circuit.loadFraction {
                ProgressView(value: min(f, 1)) {
                    Text(verbatim: "\(ProductionFormat.percent(f)) · \(ProductionFormat.text(circuit.status))").font(.caption)
                }
                .tint(ProductionFormat.color(circuit.status))
            }
        }
        .onAppear { name = circuit.circuit.name; distro = circuit.circuit.distro }
        .onChange(of: circuit.circuit) { name = circuit.circuit.name; distro = circuit.circuit.distro }
    }

    private func commit() {
        var c = circuit.circuit
        c.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? c.name : name
        c.distro = distro
        editor.updateCircuit(c)
    }
}
