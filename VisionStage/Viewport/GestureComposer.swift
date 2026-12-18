//
//  GestureComposer.swift
//  VisionStage
//
//  Combines simultaneous viewport gestures (card F-09): a one-finger orbit, a pan, a pinch, all
//  running at once on an iPad or a trackpad. Each gesture reports its total since it began; the
//  composer applies every active gesture to the value the first one started from, so they never
//  overwrite each other, and bakes a gesture in when it ends so the others carry on from there.
//  Pure (no SwiftUI), so it can be checked on a Mac.
//

import CoreGraphics
import Foundation
import simd

nonisolated struct GestureComposer<Value> {
    enum Slot: Int, CaseIterable, Hashable {
        /// One-finger or mouse drag that orbits (3D).
        case orbit
        /// A drag that pans: a mouse drag with a modifier, a one-finger drag in the plan view.
        case dragPan
        /// A two-finger pan (iPad).
        case pan
        /// A pinch. Its delta is `(log(magnification), 0)`, so zooms add up like the others.
        case zoom
    }

    /// Applies `delta` of `slot` to a value. `anchor` is the view point the gesture is about
    /// (the pinch centre) and `viewSize` the view's size, in points.
    typealias Apply = (Value, Slot, SIMD2<Double>, CGPoint, CGSize) -> Value

    private let apply: Apply
    /// The value the active gestures work from (nil when none is active).
    private(set) var base: Value?
    private var current: [Slot: SIMD2<Double>] = [:]
    /// The part of each gesture's total already in `base`.
    private var baked: [Slot: SIMD2<Double>] = [:]
    private var anchors: [Slot: CGPoint] = [:]
    /// Slots ignored until their gesture ends (see ``block(_:)``).
    private var blocked: Set<Slot> = []
    /// The view's size in points (pans and zooms depend on it). Set it before each update.
    var viewSize = CGSize(width: 1, height: 1)

    init(apply: @escaping Apply) {
        self.apply = apply
    }

    var isActive: Bool { base != nil }

    /// The base with every active gesture applied, in slot order.
    var value: Value? {
        guard var v = base else { return nil }
        for slot in Slot.allCases {
            guard let total = current[slot] else { continue }
            let delta = total - (baked[slot] ?? .zero)
            if delta != .zero { v = apply(v, slot, delta, anchors[slot] ?? .zero, viewSize) }
        }
        return v
    }

    /// Records the total of `slot`'s gesture since it began. `now` is the value shown now (taken
    /// as the base when no gesture is active). Returns the value to show, or nil when the slot
    /// is blocked.
    mutating func update(_ slot: Slot, total: SIMD2<Double>, anchor: CGPoint = .zero, now: Value) -> Value? {
        // Two fingers on the view (a pan or a pinch) mean the one-finger orbit was the first
        // finger of that gesture: drop it, and ignore it until it lifts.
        if slot == .orbit, current[.pan] != nil || current[.zoom] != nil { block(.orbit) }
        if slot == .pan || slot == .zoom, current[.orbit] != nil { block(.orbit) }
        guard !blocked.contains(slot) else { return nil }
        if base == nil { base = now }
        if current[slot] == nil { baked[slot] = .zero }
        current[slot] = total
        anchors[slot] = anchor
        return value
    }

    /// Drops what `slot`'s gesture added since the last bake and ignores it until it ends. The
    /// base is kept, so the gesture that follows starts from where the orbit began.
    private mutating func block(_ slot: Slot) {
        blocked.insert(slot)
        current[slot] = nil
        baked[slot] = nil
    }

    /// Ends `slot`'s gesture: bakes everything shown so far into the base, so the gestures still
    /// running continue from there. Returns the value to show (nil if the slot wasn't active).
    @discardableResult
    mutating func end(_ slot: Slot) -> Value? {
        blocked.remove(slot)
        guard current[slot] != nil, let v = value else {
            if current.isEmpty { base = nil }
            return nil
        }
        current[slot] = nil
        baked[slot] = nil
        anchors[slot] = nil
        base = current.isEmpty ? nil : v
        baked = current
        return v
    }
}

extension GestureComposer where Value == OrbitCamera {
    /// The 3D view's gestures.
    static var camera: GestureComposer {
        GestureComposer { camera, slot, d, _, size in
            var c = camera
            switch slot {
            case .orbit: c.orbit(by: SIMD2(Float(d.x), Float(d.y)))
            case .dragPan, .pan: c.pan(by: SIMD2(Float(d.x), Float(d.y)), viewHeight: Float(size.height))
            case .zoom: c.zoom(by: Float(exp(d.x)))
            }
            return c
        }
    }
}

extension GestureComposer where Value == PlanViewTransform {
    /// The plan view's gestures; zooms are about their anchor.
    static var plan: GestureComposer {
        GestureComposer { transform, slot, d, anchor, size in
            var t = transform
            switch slot {
            case .orbit, .dragPan, .pan: t.pan(by: CGSize(width: d.x, height: d.y))
            case .zoom: t.zoom(by: exp(d.x), around: anchor, in: size)
            }
            return t
        }
    }
}
