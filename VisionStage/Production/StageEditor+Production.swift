//
//  StageEditor+Production.swift
//  VisionStage
//
//  The Rigging & Power panel's edits (card P1-02), each one VisionStageCore command applied
//  through `StageEditor.perform`, so it is one undo step on the window's undo manager. Values are
//  stored in `foreignData` (no `.vstage` format change; see `ProductionEstimate.Key`).
//  Foundation and VisionStageCore only (tested in AppLogicTests).
//

import Foundation
import VisionStageCore

extension StageEditor {
    // MARK: Rigging

    /// Sets a rigging point's working load limit in kg (nil or 0 goes back to the catalog value).
    @discardableResult
    func setWorkingLoadLimit(_ kg: Double?, of nodeID: NodeID) -> Bool {
        setProductionNumber(ProductionEstimate.Key.workingLoadLimit, kg, on: nodeID, actionName: String(localized: "Working Load Limit"))
    }

    /// Sets a truss span's cable allowance in kg/m (nil or 0 removes it).
    @discardableResult
    func setCableAllowance(_ kgPerMetre: Double?, of nodeID: NodeID) -> Bool {
        setProductionNumber(ProductionEstimate.Key.cableAllowance, kgPerMetre, on: nodeID, actionName: String(localized: "Cable Allowance"))
    }

    /// Sets a truss span's allowable uniform load (kg/m) from the manufacturer's table.
    @discardableResult
    func setAllowableUniformLoad(_ kgPerMetre: Double?, of nodeID: NodeID) -> Bool {
        setProductionNumber(ProductionEstimate.Key.allowableUniformLoad, kgPerMetre, on: nodeID, actionName: String(localized: "Truss Rating"))
    }

    /// Sets a truss span's allowable centre point load (kg) from the manufacturer's table.
    @discardableResult
    func setAllowablePointLoad(_ kg: Double?, of nodeID: NodeID) -> Bool {
        setProductionNumber(ProductionEstimate.Key.allowablePointLoad, kg, on: nodeID, actionName: String(localized: "Truss Rating"))
    }

    /// Adds generic rigging points at both ends of a run (for a run without points).
    @discardableResult
    func addEndPoints(to run: RiggingAnalysis.Run) -> Bool {
        guard let command = ProductionEdits.addEndPoints(to: run, in: document, name: String(localized: "Rigging Point"),
                                                         actionName: String(localized: "Add Rigging Points")) else { return false }
        return perform(command)
    }

    // MARK: Power

    var powerSetup: PowerSetup { PowerSetup(document: document) }

    @discardableResult
    func setPowerSetup(_ setup: PowerSetup, actionName: String = String(localized: "Power Setup")) -> Bool {
        guard setup != powerSetup || document.foreignData[ProductionEstimate.Key.powerSetup] == nil else { return true }
        return perform(ProductionEdits.setPowerSetup(setup, in: document, actionName: actionName))
    }

    /// Adds a circuit on the least-loaded phase of the supply, with its default breaker.
    @discardableResult
    func addCircuit(loads: PowerAnalysis? = nil) -> String? {
        var setup = powerSetup
        let phases = setup.system.phases
        let watts = loads.map { a in Dictionary(uniqueKeysWithValues: a.phases.map { ($0.phase, $0.watts) }) } ?? [:]
        let phase = phases.min { (watts[$0] ?? 0, $0) < (watts[$1] ?? 0, $1) } ?? .l1
        let circuit = PowerCircuit(name: setup.nextCircuitName(prefix: String(localized: "Circuit")), phase: phase,
                                   breakerAmps: setup.system.defaultBreakerAmps)
        setup.circuits.append(circuit)
        return setPowerSetup(setup, actionName: String(localized: "Add Circuit")) ? circuit.id : nil
    }

    @discardableResult
    func updateCircuit(_ circuit: PowerCircuit) -> Bool {
        var setup = powerSetup
        guard let i = setup.circuits.firstIndex(where: { $0.id == circuit.id }) else { return false }
        guard setup.circuits[i] != circuit else { return true }
        setup.circuits[i] = circuit
        return setPowerSetup(setup, actionName: String(localized: "Edit Circuit"))
    }

    @discardableResult
    func removeCircuit(_ id: String) -> Bool {
        perform(ProductionEdits.removeCircuit(id, in: document, actionName: String(localized: "Remove Circuit")))
    }

    /// Plugs nodes into a circuit (nil unplugs them).
    @discardableResult
    func assignCircuit(_ circuitID: String?, to nodeIDs: [NodeID]) -> Bool {
        let ids = nodeIDs.filter { document.node($0)?.foreignData[ProductionEstimate.Key.powerCircuit] != circuitID }
        guard !ids.isEmpty else { return true }
        return perform(ProductionEdits.assign(ids, to: circuitID, actionName: String(localized: "Assign Circuit")))
    }

    /// Sets a node's power in watts (nil goes back to the catalog value; 0 = not powered).
    @discardableResult
    func setPowerOverride(_ watts: Double?, of nodeID: NodeID) -> Bool {
        guard document.node(nodeID) != nil else { return false }
        let current = document.node(nodeID)?.foreignData[ProductionEstimate.Key.powerWatts]
        let next = watts.flatMap { $0.isFinite && $0 >= 0 ? ProductionEstimate.storedText($0) : nil }
        guard current != next else { return true }
        return perform(ProductionEdits.setNodeValue(ProductionEstimate.Key.powerWatts, next, on: [nodeID],
                                                    actionName: String(localized: "Power Override")))
    }

    /// The auto-assign plan for the current document (what ``autoAssignCircuits(reassignAll:)`` applies).
    func autoAssignPlan(reassignAll: Bool) -> PowerAutoAssign.Plan {
        PowerAutoAssign.plan(PowerAnalysis(document: document),
                             options: PowerAutoAssign.Options(reassignAll: reassignAll, newCircuitPrefix: String(localized: "Circuit")))
    }

    /// Assigns devices to circuits so the phases balance (adding circuits as needed); one undo step.
    @discardableResult
    func autoAssignCircuits(reassignAll: Bool) -> Bool {
        let plan = autoAssignPlan(reassignAll: reassignAll)
        guard !plan.assignments.isEmpty else { return true }
        return perform(ProductionEdits.apply(plan, in: document, actionName: String(localized: "Auto-Assign Circuits")))
    }

    // MARK: Helpers

    private func setProductionNumber(_ key: String, _ value: Double?, on nodeID: NodeID, actionName: String) -> Bool {
        guard let node = document.node(nodeID) else { return false }
        let next = value.flatMap { $0 > 0 && $0.isFinite ? ProductionEstimate.storedText($0) : nil }
        guard node.foreignData[key] != next else { return true }
        return perform(ProductionEdits.setNodeValue(key, next, on: [nodeID], actionName: actionName))
    }
}
