//
//  LibraryBrowserView.swift
//  VisionStage
//
//  Browse / search the production library and add products to the stage.
//

import SwiftUI
import VisionStageCore

struct LibraryBrowserView: View {
    let editor: StageEditor
    @Environment(\.dismiss) private var dismiss

    private let catalog = ProductCatalog.bundled

    @State private var category: CatalogCategory? = nil
    @State private var brand: String? = nil
    @State private var search = ""
    @State private var showCustom = false
    @State private var showDeck = false
    @State private var showLEDWall = false
    @State private var showLineArray = false
    @State private var lastAdded: String?

    private var results: [CatalogProduct] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return catalog.products.filter { p in
            (category == nil || p.category == category) &&
            (brand == nil || p.brand == brand) &&
            (q.isEmpty || "\(p.brand) \(p.displayBrand) \(p.model) \(p.family) \(p.displayFamily) \(p.specs)".lowercased().contains(q))
        }
    }

    /// Results grouped by family, keeping catalog order.
    private var groups: [(family: String, items: [CatalogProduct])] {
        var order: [String] = []
        var dict: [String: [CatalogProduct]] = [:]
        for p in results {
            let key = category == nil ? "\(p.category.displayName) · \(p.displayFamily)" : p.displayFamily
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(p)
        }
        return order.map { ($0, dict[$0]!) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                categoryBar
                    .padding(.vertical, 10)
                List {
                    ForEach(groups, id: \.family) { group in
                        Section(String(localized: "\(group.family) (\(group.items.count))", comment: "Library section: product family and its product count.")) {
                            ForEach(group.items) { product in
                                NavigationLink(value: product) {
                                    ProductRow(product: product) { add(product) }
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if results.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }
            .navigationTitle("Library (\(results.count) / \(catalog.products.count))")
            .searchable(text: $search, prompt: "Brand, model, type… (e.g. Robe, K2, wash)")
            .navigationDestination(for: CatalogProduct.self) { product in
                ProductDetailView(product: product) { qty in add(product, quantity: qty) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .stageTrailing) {
                    brandMenu
                }
                ToolbarItem(placement: .stageTrailing) {
                    Button { showDeck = true } label: { Label("Stage Deck…", systemImage: "square.grid.3x2") }
                }
                ToolbarItem(placement: .stageTrailing) {
                    Button { showLEDWall = true } label: { Label("LED Wall…", systemImage: "rectangle.split.3x3") }
                }
                ToolbarItem(placement: .stageTrailing) {
                    Button { showLineArray = true } label: { Label("Line Array…", systemImage: "speaker.wave.3") }
                }
                ToolbarItem(placement: .stageTrailing) {
                    Button {
                        showCustom = true
                    } label: {
                        Label("Custom Item", systemImage: "square.and.pencil")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let lastAdded {
                    Label("\(lastAdded) added to the scene", systemImage: "checkmark.circle.fill")
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .stageGlassBackground()
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $showCustom) {
                AddElementSheet(editor: editor)
            }
            .sheet(isPresented: $showDeck) { StageDeckSheet(editor: editor) }
            .sheet(isPresented: $showLEDWall) { LEDWallSheet(editor: editor) }
            .sheet(isPresented: $showLineArray) { LineArraySheet(editor: editor) }
        }
        .frame(minWidth: 900, minHeight: 650)
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), icon: "square.grid.2x2", count: catalog.products.count, selected: category == nil) {
                    category = nil; brand = nil
                }
                ForEach(CatalogCategory.allCases) { c in
                    chip(c.displayName, icon: c.icon, count: catalog.products(in: c).count, selected: category == c) {
                        category = c; brand = nil
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func chip(_ title: String, icon: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title + " " + count.formatted(), systemImage: icon)
                .font(.callout)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.bordered)
        .tint(selected ? .accentColor : nil)
        .buttonBorderShape(.capsule)
        .overlay {
            if selected { Capsule().stroke(Color.accentColor, lineWidth: 2) }
        }
    }

    private var brandMenu: some View {
        Menu {
            Button("All Brands") { brand = nil }
            Divider()
            ForEach(catalog.brands(in: category), id: \.self) { b in
                Button {
                    brand = b
                } label: {
                    let name = CatalogProduct.displayBrand(b)
                    if brand == b { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: {
            if let brand {
                Label(CatalogProduct.displayBrand(brand), systemImage: "line.3.horizontal.decrease.circle")
            } else {
                Label("Brands", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func add(_ product: CatalogProduct, quantity: Int? = nil) {
        editor.addProduct(product, quantity: quantity)
        withAnimation { lastAdded = product.displayName }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { if lastAdded == product.displayName { lastAdded = nil } }
        }
    }
}

// MARK: - Row

struct ProductRow: View {
    let product: CatalogProduct
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: product.category.icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(product.displayBrand).font(.caption).foregroundStyle(.secondary)
                }
                Text(product.model).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
            Button(action: onAdd) {
                Image(systemName: "plus.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .help("Add to Scene")
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts = [product.dimensionText]
        if product.weight > 0 { parts.append(product.weight.formatted(.number.precision(.fractionLength(0))) + " kg") }
        if product.power > 0 { parts.append("\(product.power) W") }
        if !product.specs.isEmpty { parts.append(product.specs) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Product detail

struct ProductDetailView: View {
    let product: CatalogProduct
    let onAdd: (Int?) -> Void
    @State private var quantity = 1

    private var isStackable: Bool { product.isStackable }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(systemName: product.category.icon)
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text(product.displayBrand).foregroundStyle(.secondary)
                        Text(product.model).font(.largeTitle.bold())
                        Text(verbatim: "\(product.category.displayName) · \(product.displayFamily)")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
            }
            Section("Specifications (Approx.)") {
                LabeledContent("Dimensions (W × H × D)", value: product.dimensionText)
                if product.weight > 0 {
                    LabeledContent("Weight", value: product.weight.formatted(.number.precision(.fractionLength(1))) + " kg")
                }
                if product.power > 0 {
                    LabeledContent("Power Draw", value: "\(product.power) W")
                }
                if !product.specs.isEmpty {
                    LabeledContent("Info", value: product.specs)
                }
            }
            if isStackable {
                Section("Configuration") {
                    if product.shape == .lineArrayBox {
                        Stepper("Boxes in the Hang: \(quantity)", value: $quantity, in: 1...24)
                    } else {
                        Stepper("Subs: \(quantity)", value: $quantity, in: 1...24)
                    }
                }
            }
            Section {
                Button {
                    onAdd(isStackable ? quantity : nil)
                } label: {
                    Label("Add to Scene", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } footer: {
                Text("Indicative values for layout. Always check the manufacturer’s data sheet before loading or rigging anything.")
            }
        }
        .navigationTitle(product.displayName)
        .onAppear {
            if product.shape == .lineArrayBox { quantity = 8 }
            if product.shape == .subwoofer { quantity = 4 }
        }
    }
}
