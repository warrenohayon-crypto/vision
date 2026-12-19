import Foundation

/// The warnings every rigging-load and power surface must show (card P1-02): the app's panel,
/// the 3D overlay legend and the first row of every CSV report. These figures are planning
/// estimates from catalog data, never engineering sign-off.
public enum ProductionEstimate {
    /// Rigging loads.
    public static let rigging = "Estimate — not a structural calculation; must be verified by a qualified rigger/engineer."
    public static let riggingFrench = "Estimation — pas un calcul de structure ; à faire vérifier par un rigger ou un ingénieur qualifié."
    /// Power distribution.
    public static let power = "Estimate — not an electrical design; loads and breakers must be verified by a qualified electrician."
    public static let powerFrench = "Estimation — pas une étude électrique ; charges et disjoncteurs à faire vérifier par un électricien qualifié."

    /// Where the P1-02 values live. Nothing here is a new `StageDocument` field, so saving needs no
    /// format change: per-node values are in the node's `foreignData`, the power setup is one
    /// JSON entry in the document's `foreignData` (the `PatchChannelCounts` pattern, card L1-02).
    public enum Key {
        /// Node: a rigging point's working load limit override, kg (decimal, '.' separator).
        public static let workingLoadLimit = "visionstage.rigging.wll"
        /// Node (truss span): allowable uniform load, kg per metre, from the manufacturer's table
        /// for the span length used.
        public static let allowableUniformLoad = "visionstage.rigging.allowableUDL"
        /// Node (truss span): allowable single centre point load, kg.
        public static let allowablePointLoad = "visionstage.rigging.allowablePoint"
        /// Node (truss span): cable allowance, kg per metre, added to the span's own weight.
        public static let cableAllowance = "visionstage.rigging.cable"
        /// Node: power override in watts for the whole node (all its units); "0" = not powered.
        public static let powerWatts = "visionstage.power.watts"
        /// Node: the ID of the ``PowerCircuit`` the node is plugged into.
        public static let powerCircuit = "visionstage.power.circuit"
        /// Document: the ``PowerSetup`` as JSON.
        public static let powerSetup = "visionstage.power.setup"
    }

    /// A non-negative finite number stored under `key`, if any.
    public static func number(_ key: String, in foreignData: [String: String]) -> Double? {
        guard let text = foreignData[key], let v = Double(text.trimmingCharacters(in: .whitespaces)), v.isFinite, v >= 0 else { return nil }
        return v
    }

    /// How a number is stored: shortest round-tripping text, '.' decimal separator.
    public static func storedText(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }
}

/// Working load limits of catalog hoists. The catalog has no capacity field; these are taken
/// only from products whose catalog model name or specification states the capacity in kilograms
/// or tonnes. Other hoists (and generic rigging points) have no rating until the user enters one
/// (``ProductionEstimate/Key/workingLoadLimit``).
public enum HoistRatings {
    /// kg by catalog product ID (IDs are frozen, `Tests/Fixtures/catalog-ids-v1.txt`).
    public static let workingLoadLimits: [String: Double] = [
        "columbus-mckinnon-lodestar-500-kg": 500,       // "Lodestar 500 kg"
        "columbus-mckinnon-lodestar-1-t": 1000,         // "Lodestar 1 t", "1000 kg electric chain hoist"
        "columbus-mckinnon-lodestar-2-t": 2000,         // "Lodestar 2 t", "2000 kg electric chain hoist"
        "chainmaster-d8-500-kg": 500,                   // "D8+ 500 kg"
        "chainmaster-d8-1000-kg": 1000,                 // "D8+ 1000 kg"
        "chainmaster-bgv-c1-500-kg": 500,               // "BGV-C1 500 kg"
        "liftket-star-lift-d8-1000-kg": 1000,           // "Star Lift D8+ 1000 kg"
        "verlinde-stagemaker-sr10": 1000,               // spec "1000 kg hoist"
    ]

    /// The working load limit of a support node: the user's override, else the catalog table.
    public static func workingLoadLimit(of node: StageNode) -> (value: Double, isOverride: Bool)? {
        if let v = ProductionEstimate.number(ProductionEstimate.Key.workingLoadLimit, in: node.foreignData), v > 0 {
            return (v, true)
        }
        guard let id = StageItems.productID(of: node), let v = workingLoadLimits[id] else { return nil }
        return (v, false)
    }
}
