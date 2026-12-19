import Foundation
import simd

// Power per circuit and per phase (card P1-02): an ESTIMATE from catalog wattages, never an
// electrical design (``ProductionEstimate/power``).
//
// ## Model and assumptions
// - Every device is single-phase, plugged into one ``PowerCircuit`` (line to neutral) on phase
//   L1, L2 or L3 of the supply. A three-phase device (a dimmer rack, a big amp rack) has to be
//   entered as three loads; it is not modelled.
// - Device power: the node's override (``ProductionEstimate/Key/powerWatts``), else the catalog
//   wattage × units. Catalog wattages are maximum draw figures; real draw depends on the show.
// - Current I = P ÷ (V × pf), with V the line-to-neutral voltage of the ``PowerSystem`` and pf the
//   setup's power factor (default 1.0, which under-estimates current for LED drivers and motors
//   with a poor power factor; enter 0.9 or lower for those).
// - Phase imbalance: the largest deviation of a phase's current from the mean of the three,
//   as a percentage of that mean (the NEMA definition). Undefined on a single-phase supply.
// - Circuit warnings: at or over 80 % of the breaker rating (continuous-load practice), and
//   over 100 %. Inrush, discrimination, cable sizing, voltage drop and earth leakage are not
//   checked.

public enum PowerPhase: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case l1 = "L1", l2 = "L2", l3 = "L3"
    public static func < (a: PowerPhase, b: PowerPhase) -> Bool { a.rawValue < b.rawValue }
}

/// The supply.
public enum PowerSystem: String, Sendable, Hashable, Codable, CaseIterable {
    /// 400 V three-phase, 230 V line to neutral (Europe).
    case threePhase400
    /// 230 V single-phase.
    case singlePhase230
    /// 208 V three-phase, 120 V line to neutral (North America).
    case threePhase208
    /// 120 V single-phase.
    case singlePhase120

    /// Line-to-neutral voltage, what a circuit sees.
    public var phaseVoltage: Double {
        switch self { case .threePhase400, .singlePhase230: 230; case .threePhase208, .singlePhase120: 120 }
    }
    /// Line-to-line voltage of a three-phase supply; nil for single-phase.
    public var lineVoltage: Double? {
        switch self { case .threePhase400: 400; case .threePhase208: 208; default: nil }
    }
    public var phases: [PowerPhase] { lineVoltage == nil ? [.l1] : PowerPhase.allCases }
    /// A usual small circuit breaker for new circuits, amps.
    public var defaultBreakerAmps: Double { phaseVoltage > 200 ? 16 : 20 }
}

public struct PowerCircuit: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var phase: PowerPhase
    public var breakerAmps: Double
    /// The distro box or rack it comes from (free text).
    public var distro: String

    public init(id: String = UUID().uuidString, name: String, phase: PowerPhase, breakerAmps: Double, distro: String = "") {
        self.id = id; self.name = name; self.phase = phase; self.breakerAmps = breakerAmps; self.distro = distro
    }
}

/// The document's power setup, stored as JSON in its `foreignData`
/// (``ProductionEstimate/Key/powerSetup``).
public struct PowerSetup: Sendable, Hashable, Codable {
    public var system: PowerSystem
    public var powerFactor: Double
    public var circuits: [PowerCircuit]

    public init(system: PowerSystem = .threePhase400, powerFactor: Double = 1, circuits: [PowerCircuit] = []) {
        self.system = system; self.powerFactor = powerFactor; self.circuits = circuits
    }

    /// Power factor used in calculations: kept in 0.1…1.
    public var effectivePowerFactor: Double { powerFactor.isFinite ? min(max(powerFactor, 0.1), 1) : 1 }

    /// Watts a circuit can carry at its breaker rating.
    public func capacity(of circuit: PowerCircuit) -> Double {
        circuit.breakerAmps * system.phaseVoltage * effectivePowerFactor
    }

    public func circuit(_ id: String) -> PowerCircuit? { circuits.first { $0.id == id } }

    /// The setup stored in `document` (the default setup when none, or when unreadable).
    public init(document: StageDocument) {
        guard let text = document.foreignData[ProductionEstimate.Key.powerSetup],
              let setup = try? JSONDecoder().decode(PowerSetup.self, from: Data(text.utf8)) else {
            self.init(); return
        }
        self = setup
    }

    /// The JSON stored in the document (sorted keys, so saving is deterministic).
    public var storedText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }

    /// A name for a new circuit that no circuit has yet ("Circuit 1", "Circuit 2" …).
    public func nextCircuitName(prefix: String = "Circuit") -> String {
        let used = Set(circuits.map(\.name))
        var k = 1
        while used.contains("\(prefix) \(k)") { k += 1 }
        return "\(prefix) \(k)"
    }
}

/// Per-device, per-circuit and per-phase loads of a document.
public struct PowerAnalysis: Sendable, Equatable {
    public struct Device: Sendable, Equatable, Identifiable {
        public var id: NodeID
        public var name: String
        public var productID: String?
        public var units: Int
        /// Watts for the whole node.
        public var watts: Double
        public var isOverride: Bool
        /// The assigned circuit, if it exists in the setup.
        public var circuitID: String?
    }

    public enum Status: String, Sendable, Equatable { case ok, caution, overloaded }

    public struct Circuit: Sendable, Equatable, Identifiable {
        public var circuit: PowerCircuit
        public var deviceIDs: [NodeID]
        public var watts: Double
        public var amps: Double
        /// amps ÷ breaker rating.
        public var loadFraction: Double?
        public var status: Status
        public var id: String { circuit.id }
    }

    public struct Phase: Sendable, Equatable {
        public var phase: PowerPhase
        public var watts: Double
        public var amps: Double
    }

    public enum Issue: Sendable, Equatable {
        case circuitOverloaded(String)
        case circuitNearLimit(String)
        /// Devices with power that are not on any circuit.
        case unassigned(count: Int)
        /// Devices pointing at a circuit that no longer exists (treated as unassigned).
        case unknownCircuit(count: Int)
        /// Fixtures with no wattage in the catalog and no override: power totals are low.
        case fixturesWithoutPower(count: Int)
        /// A circuit on a phase the supply does not have (L2/L3 on single-phase).
        case phaseNotInSupply(String)
        case imbalance(percent: Double)
    }

    public var setup: PowerSetup
    public var devices: [Device]
    public var circuits: [Circuit]
    public var phases: [Phase]
    public var unassignedWatts: Double
    public var issues: [Issue]
    /// Fixtures without power data (no catalog wattage, no override).
    public var fixturesWithoutPower: [NodeID]

    public var totalWatts: Double { devices.reduce(0) { $0 + $1.watts } }
    public var assignedWatts: Double { totalWatts - unassignedWatts }
    public var unassignedDeviceIDs: [NodeID] { devices.filter { $0.circuitID == nil }.map(\.id) }

    /// Largest deviation from the mean phase current, % of the mean; nil on a single-phase
    /// supply or with no load.
    public var imbalancePercent: Double? {
        guard setup.system.lineVoltage != nil, phases.count == 3 else { return nil }
        let amps = phases.map(\.amps)
        let mean = amps.reduce(0, +) / 3
        guard mean > 0 else { return nil }
        return amps.map { abs($0 - mean) }.max()! / mean * 100
    }

    /// The threshold above which the imbalance is flagged, percent.
    public static let imbalanceWarning = 20.0
    /// Fraction of a breaker's rating at which a circuit is flagged.
    public static let cautionFraction = 0.8

    public init(document: StageDocument, setup: PowerSetup? = nil, includeHidden: Bool = true,
                catalog: ProductCatalog = .bundled) {
        let setup = setup ?? PowerSetup(document: document)
        self.setup = setup
        let items = StageItems.items(in: document, catalog: catalog).filter { includeHidden || $0.isVisible }
        var devices: [Device] = []
        var noPower: [NodeID] = []
        var unknownCircuit = 0
        for item in items {
            let fd = item.node.foreignData
            let override = ProductionEstimate.number(ProductionEstimate.Key.powerWatts, in: fd)
            let catalogWatts = item.product.map { Double($0.power * item.units) } ?? 0
            let watts = override ?? catalogWatts
            if watts <= 0 {
                if override == nil, item.node.kind.fixture != nil { noPower.append(item.id) }
                continue
            }
            var circuitID = fd[ProductionEstimate.Key.powerCircuit]
            if let c = circuitID, setup.circuit(c) == nil { circuitID = nil; unknownCircuit += 1 }
            devices.append(Device(id: item.id, name: item.node.name, productID: item.product?.id, units: item.units,
                                  watts: watts, isOverride: override != nil, circuitID: circuitID))
        }
        self.devices = devices
        self.fixturesWithoutPower = noPower

        let v = setup.system.phaseVoltage, pf = setup.effectivePowerFactor
        var byCircuit: [String: [Device]] = [:]
        for d in devices { if let c = d.circuitID { byCircuit[c, default: []].append(d) } }
        var issues: [Issue] = []
        let circuitList: [Circuit] = setup.circuits.map { c in
            let ds = byCircuit[c.id] ?? []
            let w = ds.reduce(0) { $0 + $1.watts }
            let a = w / (v * pf)
            let fraction = c.breakerAmps > 0 ? a / c.breakerAmps : nil
            var status = Status.ok
            if let f = fraction, f > 1 + 1e-9 { status = .overloaded; issues.append(.circuitOverloaded(c.id)) }
            else if let f = fraction, f >= Self.cautionFraction { status = .caution; issues.append(.circuitNearLimit(c.id)) }
            if !setup.system.phases.contains(c.phase) { issues.append(.phaseNotInSupply(c.id)) }
            return Circuit(circuit: c, deviceIDs: ds.map(\.id), watts: w, amps: a, loadFraction: fraction, status: status)
        }
        circuits = circuitList
        phases = setup.system.phases.map { ph in
            let w = circuitList.filter { $0.circuit.phase == ph }.reduce(0) { $0 + $1.watts }
            return Phase(phase: ph, watts: w, amps: w / (v * pf))
        }
        unassignedWatts = devices.filter { $0.circuitID == nil }.reduce(0) { $0 + $1.watts }
        let unassigned = devices.filter { $0.circuitID == nil }.count
        if unassigned > 0 { issues.append(.unassigned(count: unassigned)) }
        if unknownCircuit > 0 { issues.append(.unknownCircuit(count: unknownCircuit)) }
        if !noPower.isEmpty { issues.append(.fixturesWithoutPower(count: noPower.count)) }
        self.issues = issues
        if let imbalance = imbalancePercent, imbalance > Self.imbalanceWarning { self.issues.append(.imbalance(percent: imbalance)) }
    }
}

// MARK: - Auto-assign

/// Assigns devices to circuits so the phases stay balanced (card P1-02).
///
/// Largest device first (LPT scheduling): each device goes to the phase with the lowest load,
/// onto the fullest circuit of that phase it still fits on (at ``PowerAutoAssign/Options/maxLoadFraction``
/// of the breaker), so circuits fill up instead of each getting one device. When no circuit on
/// that phase fits, a new circuit is added there with the supply's default breaker. A device
/// bigger than a whole new circuit still gets one (and is flagged by ``PowerAnalysis``).
/// Deterministic: ties go to the lower phase, then to the earlier circuit, then to scene order.
public enum PowerAutoAssign {
    public struct Options: Sendable, Hashable {
        /// Reassign every device (true) or only those without a circuit (false).
        public var reassignAll: Bool
        /// Fill circuits up to this fraction of the breaker rating.
        public var maxLoadFraction: Double
        /// Breaker of new circuits, amps; nil = the supply's default.
        public var newCircuitBreakerAmps: Double?
        public var newCircuitDistro: String
        public var newCircuitPrefix: String

        public init(reassignAll: Bool = false, maxLoadFraction: Double = 0.8, newCircuitBreakerAmps: Double? = nil,
                    newCircuitDistro: String = "", newCircuitPrefix: String = "Circuit") {
            self.reassignAll = reassignAll; self.maxLoadFraction = maxLoadFraction
            self.newCircuitBreakerAmps = newCircuitBreakerAmps; self.newCircuitDistro = newCircuitDistro
            self.newCircuitPrefix = newCircuitPrefix
        }
    }

    public struct Plan: Sendable, Equatable {
        /// The setup with any new circuits.
        public var setup: PowerSetup
        /// The circuit for each device that is (re)assigned.
        public var assignments: [NodeID: String]
        public var newCircuitIDs: [String]
    }

    /// - Parameter makeID: IDs for new circuits (tests pass a counter; default random UUIDs).
    public static func plan(_ analysis: PowerAnalysis, options: Options = Options(),
                            makeID: () -> String = { UUID().uuidString }) -> Plan {
        var setup = analysis.setup
        let phases = setup.system.phases
        var circuitWatts: [String: Double] = [:]
        var phaseWatts = Dictionary(uniqueKeysWithValues: phases.map { ($0, 0.0) })
        let toPlace: [PowerAnalysis.Device]
        if options.reassignAll {
            toPlace = analysis.devices
        } else {
            for d in analysis.devices {
                guard let c = d.circuitID, let circuit = setup.circuit(c) else { continue }
                circuitWatts[c, default: 0] += d.watts
                if phaseWatts[circuit.phase] != nil { phaseWatts[circuit.phase]! += d.watts }
            }
            toPlace = analysis.devices.filter { $0.circuitID == nil }
        }
        let order = Dictionary(uniqueKeysWithValues: analysis.devices.enumerated().map { ($1.id, $0) })
        let sorted = toPlace.sorted { $0.watts != $1.watts ? $0.watts > $1.watts : order[$0.id]! < order[$1.id]! }
        let fraction = min(max(options.maxLoadFraction, 0.1), 1)
        var assignments: [NodeID: String] = [:]
        var newIDs: [String] = []
        for device in sorted {
            let phase = phases.min { (phaseWatts[$0]!, $0) < (phaseWatts[$1]!, $1) }!
            let fitting = setup.circuits.enumerated().filter { _, c in
                c.phase == phase && (circuitWatts[c.id] ?? 0) + device.watts <= setup.capacity(of: c) * fraction + 1e-9
            }
            let chosen: PowerCircuit
            if let best = fitting.max(by: { a, b in
                let wa = circuitWatts[a.element.id] ?? 0, wb = circuitWatts[b.element.id] ?? 0
                return wa != wb ? wa < wb : a.offset > b.offset
            }) {
                chosen = best.element
            } else {
                let c = PowerCircuit(id: makeID(), name: setup.nextCircuitName(prefix: options.newCircuitPrefix), phase: phase,
                                     breakerAmps: options.newCircuitBreakerAmps ?? setup.system.defaultBreakerAmps,
                                     distro: options.newCircuitDistro)
                setup.circuits.append(c)
                newIDs.append(c.id)
                chosen = c
            }
            circuitWatts[chosen.id, default: 0] += device.watts
            phaseWatts[phase]! += device.watts
            assignments[device.id] = chosen.id
        }
        return Plan(setup: setup, assignments: assignments, newCircuitIDs: newIDs)
    }
}

// MARK: - Commands

/// Undoable edits of the P1-02 data. Each returns one command (one undo step).
public enum ProductionEdits {
    /// Stores `setup` in the document, keeping every other `foreignData` entry.
    public static func setPowerSetup(_ setup: PowerSetup, in document: StageDocument, actionName: String = "Power Setup") -> SetDocumentTablesCommand {
        var foreign = document.foreignData
        foreign[ProductionEstimate.Key.powerSetup] = setup.storedText
        return SetDocumentTablesCommand(DocumentTablesEdit(foreignData: foreign), actionName: actionName)
    }

    /// Sets (or with nil removes) one `foreignData` value on each node.
    public static func setNodeValue(_ key: String, _ value: String?, on nodeIDs: [NodeID],
                                    actionName: String = "Edit") -> CompositeCommand {
        CompositeCommand(actionName, nodeIDs.map { id in
            EditNodeCommand(id, actionName: actionName) { $0.foreignData[key] = value }
        })
    }

    /// Sets a number (nil removes it) on each node.
    public static func setNodeNumber(_ key: String, _ value: Double?, on nodeIDs: [NodeID], actionName: String = "Edit") -> CompositeCommand {
        setNodeValue(key, value.map(ProductionEstimate.storedText), on: nodeIDs, actionName: actionName)
    }

    /// Plugs nodes into a circuit (nil unplugs them).
    public static func assign(_ nodeIDs: [NodeID], to circuitID: String?, actionName: String = "Assign Circuit") -> CompositeCommand {
        setNodeValue(ProductionEstimate.Key.powerCircuit, circuitID, on: nodeIDs, actionName: actionName)
    }

    /// Applies an auto-assign plan: the new setup and every assignment, one undo step.
    public static func apply(_ plan: PowerAutoAssign.Plan, in document: StageDocument, actionName: String = "Auto-Assign Circuits") -> CompositeCommand {
        var commands: [any DocumentCommand] = []
        if plan.setup != PowerSetup(document: document) || document.foreignData[ProductionEstimate.Key.powerSetup] == nil {
            commands.append(setPowerSetup(plan.setup, in: document, actionName: actionName))
        }
        let byCircuit = Dictionary(grouping: plan.assignments.keys.sorted(),
                                   by: { plan.assignments[$0]! })
        for circuit in byCircuit.keys.sorted() { commands.append(assign(byCircuit[circuit]!, to: circuit, actionName: actionName)) }
        return CompositeCommand(actionName, commands)
    }

    /// Removes a circuit and unplugs every node assigned to it.
    public static func removeCircuit(_ circuitID: String, in document: StageDocument, actionName: String = "Remove Circuit") -> CompositeCommand {
        var setup = PowerSetup(document: document)
        setup.circuits.removeAll { $0.id == circuitID }
        let plugged = document.sceneNodeIDs().filter { document.node($0)?.foreignData[ProductionEstimate.Key.powerCircuit] == circuitID }
        return CompositeCommand(actionName, [setPowerSetup(setup, in: document, actionName: actionName),
                                             assign(plugged, to: nil, actionName: actionName)])
    }

    /// Adds generic rigging points (support nodes without a product) at both ends of a run that
    /// has none, as children of its end spans, 0.3 m above the bottom chord.
    public static func addEndPoints(to run: RiggingAnalysis.Run, in document: StageDocument, name: String = "Rigging Point",
                                    actionName: String = "Add Rigging Points") -> CompositeCommand? {
        guard let first = run.spanIDs.first, let firstNode = document.node(first) else { return nil }
        let world = document.worldTransforms()
        var commands: [any DocumentCommand] = []
        for (k, end) in [run.start, run.end].enumerated() {
            // The span whose end is nearest.
            let spanID = run.spanIDs.min { a, b in
                let pa = (world[a] ?? .identity).translation, pb = (world[b] ?? .identity).translation
                return simd_distance(pa, end) < simd_distance(pb, end)
            } ?? first
            guard let w = world[spanID] else { continue }
            let local = w.inverse.apply(toPoint: end + SIMD3(0, 0, 0.3))
            let node = StageNode(name: "\(name) \(k + 1)", kind: .parametric(ParametricObject(typeID: .support)),
                                 transform: StageTransform(translation: local), layerID: firstNode.layerID, classID: firstNode.classID)
            commands.append(InsertNodeCommand(node, into: .node(spanID), actionName: actionName))
        }
        return CompositeCommand(actionName, commands)
    }
}
