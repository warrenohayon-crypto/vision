//
//  PatchUniversesView.swift
//  VisionStage
//
//  The universe view of the patch sheet (card L1-02): per universe, a 512-channel bar showing
//  each occupant, the free ranges and the conflicting channels. Each bar is one `Canvas` (not a
//  view per channel), in a lazy stack, so hundreds of universes stay cheap. Tapping a bar selects
//  the fixtures on that channel.
//

import SwiftUI
import VisionStageCore

struct PatchUniversesView: View {
    let model: PatchModel

    var body: some View {
        if let index = model.index {
            if index.report.universes.isEmpty {
                ContentUnavailableView("Nothing Patched", systemImage: "chart.bar.xaxis",
                                       description: Text("Patched fixtures appear here, one bar per universe."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let selectedNodes = Set(model.selection.map(\.slot.nodeID))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        legend
                        ForEach(index.report.universes) { usage in
                            UniverseBarRow(usage: usage, conflicts: index.conflicts[usage.universe] ?? [],
                                           selectedNodes: selectedNodes) { nodes in
                                model.select(nodes: nodes)
                            }
                        }
                    }
                    .padding()
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var legend: some View {
        HStack(spacing: 16) {
            LegendSwatch(color: UniverseBarStyle.occupied, title: String(localized: "Used"))
            LegendSwatch(color: UniverseBarStyle.unknown, title: String(localized: "Channel count unknown (shown as 1)"))
            LegendSwatch(color: UniverseBarStyle.conflict, title: String(localized: "Conflict"))
            LegendSwatch(color: UniverseBarStyle.selected, title: String(localized: "Selected"))
            LegendSwatch(color: UniverseBarStyle.free, title: String(localized: "Free"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct LegendSwatch: View {
    let color: Color
    let title: String
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 14, height: 10)
            Text(title)
        }
    }
}

enum UniverseBarStyle {
    static let occupied = Color.blue
    static let occupiedAlternate = Color.teal
    static let unknown = Color.orange
    static let conflict = Color.red
    static let selected = Color.yellow
    static let free = Color.gray.opacity(0.18)
}

/// One universe: heading, bar, channel scale and free ranges.
private struct UniverseBarRow: View {
    let usage: UniverseUsage
    let conflicts: [ClosedRange<Int>]
    let selectedNodes: Set<NodeID>
    let select: ([NodeID]) -> Void

    private static let channels = Double(DMXAddress.channelsPerUniverse)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Universe \(PatchFormat.number(usage.universe))").font(.headline)
                Spacer()
                Text("Used: \(usage.usedChannelCount) · Free: \(usage.freeChannelCount) · Largest free block: \(usage.largestFreeBlock)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                Canvas { context, size in draw(in: &context, size: size) }
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let channel = min(max(Int(location.x / geo.size.width * Self.channels) + 1, 1), DMXAddress.channelsPerUniverse)
                        let nodes = PatchIndex.occupants(of: usage, at: channel).map(\.slot.nodeID)
                        if !nodes.isEmpty { select(nodes) }
                    }
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel(Text("Universe \(PatchFormat.number(usage.universe))"))
            .accessibilityValue(Text("Used: \(usage.usedChannelCount) · Free: \(usage.freeChannelCount)"))
            scale
            Text("Free: \(freeText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var scale: some View {
        HStack {
            ForEach([1, 128, 256, 384, 512], id: \.self) { c in
                Text(PatchFormat.number(c))
                if c != 512 { Spacer() }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.tertiary)
    }

    /// "1–40, 97–512" (the first twelve ranges).
    private var freeText: String {
        guard !usage.free.isEmpty else { return "—" }
        let shown = usage.free.prefix(12).map(PatchFormat.range).joined(separator: ", ")
        return usage.free.count > 12 ? shown + ", …" : shown
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let unit = size.width / Self.channels
        func rect(_ r: ClosedRange<Int>, inset: CGFloat = 0) -> CGRect {
            CGRect(x: CGFloat(r.lowerBound - 1) * unit, y: inset,
                   width: max(CGFloat(r.count) * unit, 1), height: size.height - 2 * inset)
        }
        let all = CGRect(origin: .zero, size: size)
        context.fill(Path(roundedRect: all, cornerRadius: 4), with: .color(UniverseBarStyle.free))
        for (i, o) in usage.occupants.enumerated() {
            let color = !o.footprintKnown ? UniverseBarStyle.unknown
                : (i.isMultiple(of: 2) ? UniverseBarStyle.occupied : UniverseBarStyle.occupiedAlternate)
            context.fill(Path(rect(o.channels)), with: .color(color.opacity(0.85)))
        }
        for c in conflicts {
            context.fill(Path(rect(c, inset: size.height * 0.25)), with: .color(UniverseBarStyle.conflict))
        }
        if !selectedNodes.isEmpty {
            for o in usage.occupants where selectedNodes.contains(o.slot.nodeID) {
                context.stroke(Path(rect(o.channels).insetBy(dx: 0.5, dy: 0.5)), with: .color(UniverseBarStyle.selected), lineWidth: 2)
            }
        }
        // Boundaries between occupants, when wide enough to see.
        if unit >= 1.5 {
            for o in usage.occupants {
                let x = CGFloat(o.channels.lowerBound - 1) * unit
                context.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height)), with: .color(.black.opacity(0.35)))
            }
        }
        context.stroke(Path(roundedRect: all.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 4), with: .color(.secondary.opacity(0.5)), lineWidth: 0.5)
    }
}
