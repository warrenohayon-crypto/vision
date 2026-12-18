import Foundation
import simd
import VisionStageCore

/// The common last step after any importer, run by ``FormatRegistry/importFile(at:format:options:progress:)``.
/// Importers do not call it themselves; tests of a single importer may.
///
/// 1. Recentres far-away meshes (``ImportOptions/meshRecentringThreshold``).
/// 2. Computes the bounds for the report's size readout.
/// 3. Warns when the size looks like a unit mistake (R-01: "mesh scale ≈ 1000×?").
/// 4. Validates the fragment and reports every issue as a warning.
public enum ImportFinisher {
    /// A stage scene is normally between these sizes (largest dimension, metres).
    public static let plausibleSize: ClosedRange<Double> = 0.05...2_000

    public static func finish(_ result: inout ImportResult, options: ImportOptions) throws {
        if let threshold = options.meshRecentringThreshold {
            let moved = try MeshRecentring.recentreMeshes(in: &result.fragment, threshold: threshold)
            if !moved.isEmpty {
                result.report.note("Recentred \(moved.count) mesh(es) far from the origin to keep full precision; positions are unchanged.")
            }
        }
        let bounds = DocumentBounds.sceneBounds(of: result.fragment)
        result.report.bounds = bounds
        if let warning = scaleWarning(for: bounds) { result.report.note(warning, severity: .warning) }
        // A scene node without a layer is fine in a fragment: the merge puts it on a layer
        // named after the file (or the chosen target layer).
        for issue in result.fragment.validate() {
            if case .missingLayer = issue { continue }
            result.report.note("Import produced an inconsistent document: \(issue)", severity: .warning)
        }
    }

    /// A warning if the bounds are implausibly large or small for a stage, suggesting the unit
    /// that would fix it; nil if the size looks fine (or there is nothing with a size).
    public static func scaleWarning(for bounds: ModelBounds?) -> String? {
        guard let bounds else { return nil }
        let largest = bounds.size.max()
        guard largest > 0 else { return nil }
        let size = String(format: "%.3g m", largest)
        if largest > plausibleSize.upperBound {
            return "The import is \(size) across, which is very large for a stage. If it was drawn in millimetres or inches, set the units in the import options."
        }
        if largest < plausibleSize.lowerBound {
            return "The import is only \(size) across. If it was drawn in metres but read as millimetres (or similar), set the units in the import options."
        }
        return nil
    }
}
