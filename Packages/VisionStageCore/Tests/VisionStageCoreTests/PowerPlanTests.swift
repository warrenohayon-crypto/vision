import Foundation
import Testing
@testable import VisionStageCore

private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { Swift.abs(a - b) <= tol }

/// A document of plain products with power overrides, so the wattages are exact.
private func loads(_ watts: [Double]) throws -> (StageDocument, [NodeID]) {
    var (doc, layer) = makeEmptyDoc()
    var ids: [NodeID] = []
    for (i, w) in watts.enumerated() {
        let node = StageNode(name: "Load \(i + 1)", kind: .parametric(ParametricObject(typeID: .product)),
                             layerID: layer, foreignData: [ProductionEstimate.Key.powerWatts: ProductionEstimate.storedText(w)])
        ids.append(try doc.add(node))
    }
    return (doc, ids)
}

private func counter() -> () -> String {
    var n = 0
    return { n += 1; return "c\(n)" }
}

@Suite("Power plan")
struct PowerPlanTests {
    @Test func circuitAndPhaseCurrents() throws {
        var (doc, ids) = try loads([2300, 1150, 3000, 1000, 2000])
        let setup = PowerSetup(system: .threePhase400, circuits: [
            PowerCircuit(id: "a", name: "A", phase: .l1, breakerAmps: 16),
            PowerCircuit(id: "b", name: "B", phase: .l2, breakerAmps: 16),
            PowerCircuit(id: "c", name: "C", phase: .l3, breakerAmps: 10),
        ])
        _ = try ProductionEdits.setPowerSetup(setup, in: doc).apply(to: &doc)
        for (id, c) in zip(ids, ["a", "a", "b", "c", "c"]) { _ = try ProductionEdits.assign([id], to: c).apply(to: &doc) }
        let p = PowerAnalysis(document: doc)
        // A: 3450 W / 230 V = 15 A of 16 (≥ 80 %: caution). B: 3000 W = 13.04 A. C: 3000 W = 13.04 A of 10: over.
        #expect(near(p.circuits[0].amps, 15))
        #expect(p.circuits[0].status == .caution)
        #expect(near(p.circuits[1].amps, 3000.0 / 230))
        #expect(p.circuits[2].status == .overloaded)
        #expect(p.issues.contains(.circuitOverloaded("c")))
        #expect(near(p.phases.map(\.watts).reduce(0, +), 9450))
        // Mean 3150 W; largest deviation |3000 − 3150| = |3450 − 3150| = 300 → 9.52 %.
        #expect(near(p.imbalancePercent ?? 0, 300.0 / 3150 * 100))
        #expect(p.unassignedWatts == 0 && near(p.totalWatts, 9450))

        // 120 V single-phase: 2300 W draws 19.17 A; no imbalance.
        let us = PowerAnalysis(document: doc, setup: PowerSetup(system: .singlePhase120, circuits: setup.circuits))
        #expect(near(us.circuits[0].amps, 3450.0 / 120))
        #expect(us.imbalancePercent == nil)
        #expect(us.issues.contains(.phaseNotInSupply("b")))
        // Power factor 0.9 raises the current.
        let pf = PowerAnalysis(document: doc, setup: PowerSetup(system: .threePhase400, powerFactor: 0.9, circuits: setup.circuits))
        #expect(near(pf.circuits[0].amps, 3450.0 / (230 * 0.9)))
    }

    @Test func imbalanceDefinition() throws {
        var (doc, ids) = try loads([3000, 2000, 1000])
        let setup = PowerSetup(circuits: [PowerCircuit(id: "1", name: "1", phase: .l1, breakerAmps: 32),
                                          PowerCircuit(id: "2", name: "2", phase: .l2, breakerAmps: 32),
                                          PowerCircuit(id: "3", name: "3", phase: .l3, breakerAmps: 32)])
        _ = try ProductionEdits.setPowerSetup(setup, in: doc).apply(to: &doc)
        for (id, c) in zip(ids, ["1", "2", "3"]) { _ = try ProductionEdits.assign([id], to: c).apply(to: &doc) }
        let p = PowerAnalysis(document: doc)
        // Mean 2000 W, largest deviation 1000 → 50 %, over the 20 % warning.
        #expect(near(p.imbalancePercent ?? 0, 50))
        #expect(p.issues.contains { if case .imbalance(let v) = $0 { near(v, 50) } else { false } })
    }

    @Test func autoAssignBalancesLargestFirst() throws {
        let (doc, ids) = try loads([3000, 5000, 3000, 4000, 3000])
        // One 63 A circuit per phase (11.6 kW at 80 %): LPT gives 5 → L1, 4 → L2, 3 → L3, 3 → L3, 3 → L2.
        let setup = PowerSetup(circuits: [PowerCircuit(id: "1", name: "1", phase: .l1, breakerAmps: 63),
                                          PowerCircuit(id: "2", name: "2", phase: .l2, breakerAmps: 63),
                                          PowerCircuit(id: "3", name: "3", phase: .l3, breakerAmps: 63)])
        let plan = PowerAutoAssign.plan(PowerAnalysis(document: doc, setup: setup), makeID: counter())
        #expect(plan.newCircuitIDs.isEmpty)
        #expect(plan.assignments[ids[1]] == "1")
        #expect(plan.assignments[ids[3]] == "2")
        #expect(plan.assignments[ids[0]] == "3")   // first 3 kW in scene order
        #expect(plan.assignments[ids[2]] == "3")
        #expect(plan.assignments[ids[4]] == "2")
        // Applied as one command, then the analysis shows 5 / 7 / 6 kW.
        var applied = doc
        _ = try ProductionEdits.apply(plan, in: doc).apply(to: &applied)
        let p = PowerAnalysis(document: applied)
        #expect(p.phases.map(\.watts) == [5000, 7000, 6000])
        #expect(p.unassignedWatts == 0)
    }

    @Test func autoAssignCreatesCircuitsAndIsUndoable() throws {
        var (doc, ids) = try loads(Array(repeating: 700, count: 30))
        let before = doc
        // No circuits: 16 A at 230 V and 80 % holds 2944 W → four 700 W devices per circuit.
        let plan = PowerAutoAssign.plan(PowerAnalysis(document: doc), makeID: counter())
        #expect(plan.assignments.count == 30)
        #expect(plan.setup.circuits.count == 9)   // 10/10/10 per phase → 3 circuits per phase (4+4+2)
        #expect(plan.setup.circuits.allSatisfy { $0.breakerAmps == 16 })
        #expect(Set(plan.setup.circuits.map(\.name)).count == 9)
        let again = PowerAutoAssign.plan(PowerAnalysis(document: doc), makeID: counter())
        #expect(again == plan)   // deterministic
        let applied = try ProductionEdits.apply(plan, in: doc).apply(to: &doc)
        let p = PowerAnalysis(document: doc)
        #expect(near(p.imbalancePercent ?? -1, 0))
        #expect(p.circuits.allSatisfy { $0.status == .ok })
        #expect(p.issues.isEmpty)
        // One undo step restores the document.
        _ = try applied.inverse.apply(to: &doc)
        #expect(doc == before)
        _ = ids
    }

    @Test func onlyUnassignedKeepsExistingAssignments() throws {
        var (doc, ids) = try loads([2000, 1000, 1000])
        let setup = PowerSetup(circuits: [PowerCircuit(id: "x", name: "X", phase: .l2, breakerAmps: 32)])
        _ = try ProductionEdits.setPowerSetup(setup, in: doc).apply(to: &doc)
        _ = try ProductionEdits.assign([ids[0]], to: "x").apply(to: &doc)
        let plan = PowerAutoAssign.plan(PowerAnalysis(document: doc), makeID: counter())
        #expect(plan.assignments[ids[0]] == nil)
        // L2 already has 2 kW: the two 1 kW loads go to L1 and L3 (new circuits).
        let phases = [ids[1], ids[2]].map { id in plan.setup.circuit(plan.assignments[id]!)!.phase }
        #expect(Set(phases) == [.l1, .l3])
        // Removing a circuit unplugs its devices.
        _ = try ProductionEdits.removeCircuit("x", in: doc).apply(to: &doc)
        #expect(doc.node(ids[0])?.foreignData[ProductionEstimate.Key.powerCircuit] == nil)
        #expect(PowerSetup(document: doc).circuits.isEmpty)
    }

    @Test func totalsMatchTheEquipmentList() throws {
        let doc = try SampleDocuments.festivalDemo()
        let p = PowerAnalysis(document: doc)
        let list = EquipmentList(document: doc, options: EquipmentList.Options(includeHidden: true))
        #expect(near(p.totalWatts, Double(list.totals.totalPower)))
        #expect(near(p.unassignedWatts + p.phases.reduce(0) { $0 + $1.watts }, p.totalWatts))
        // Overrides: "0" unplugs a device from the totals; a value replaces the catalog figure.
        var edited = doc
        let first = p.devices[0]
        _ = try ProductionEdits.setNodeNumber(ProductionEstimate.Key.powerWatts, 0, on: [first.id]).apply(to: &edited)
        #expect(near(PowerAnalysis(document: edited).totalWatts, p.totalWatts - first.watts))
        _ = try ProductionEdits.setNodeNumber(ProductionEstimate.Key.powerWatts, 123.5, on: [first.id]).apply(to: &edited)
        let q = PowerAnalysis(document: edited)
        #expect(q.devices[0].isOverride && near(q.devices[0].watts, 123.5))
    }

    @Test func setupRoundTripsThroughTheDocument() throws {
        var (doc, _) = try loads([100])
        let setup = PowerSetup(system: .threePhase208, powerFactor: 0.95,
                               circuits: [PowerCircuit(id: "k", name: "Dimmer 1", phase: .l3, breakerAmps: 20, distro: "Distro A")])
        _ = try ProductionEdits.setPowerSetup(setup, in: doc).apply(to: &doc)
        #expect(PowerSetup(document: doc) == setup)
        #expect(doc.foreignData[ProductionEstimate.Key.powerSetup] == setup.storedText)
        // Unreadable text gives the default setup.
        doc.foreignData[ProductionEstimate.Key.powerSetup] = "{"
        #expect(PowerSetup(document: doc) == PowerSetup())
    }
}
