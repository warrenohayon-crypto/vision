import Foundation

/// The words a plotted sheet prints besides the document's own text (D3-01): title-block labels,
/// the equipment table's headers and the scale bar unit. English and French; the app picks one
/// when it registers the exporter.
public struct SheetStrings: Sendable, Equatable {
    public var project: String
    public var venue: String
    public var date: String
    public var drawnBy: String
    public var revision: String
    public var scale: String
    public var sheet: String
    public var title: String
    /// Title-block scale when the viewports' scales differ.
    public var asShown: String
    /// The north arrow's letter.
    public var north: String
    /// Scale-bar unit.
    public var metres: String
    public var equipmentQuantity: String
    public var equipmentItem: String
    public var equipmentBrand: String
    public var equipmentWeight: String
    public var equipmentTotal: String
    /// Under a table whose weights are incomplete.
    public var weightEstimate: String
    /// The row standing for rows that don't fit: "… and %d more".
    public var moreRows: String
    /// A sheet made for a document without sheets.
    public var automaticSheetTitle: String
    public var automaticViewportName: String

    public static let english = SheetStrings(
        project: "Project", venue: "Venue", date: "Date", drawnBy: "Drawn by", revision: "Revision", scale: "Scale",
        sheet: "Sheet", title: "Title", asShown: "As shown", north: "N", metres: "m",
        equipmentQuantity: "Qty", equipmentItem: "Item", equipmentBrand: "Brand", equipmentWeight: "Weight (kg)",
        equipmentTotal: "Total", weightEstimate: "Weights are estimates: some items have no weight data.",
        moreRows: "… and %d more", automaticSheetTitle: "Plan", automaticViewportName: "Top plan")

    public static let french = SheetStrings(
        project: "Projet", venue: "Lieu", date: "Date", drawnBy: "Dessiné par", revision: "Indice", scale: "Échelle",
        sheet: "Planche", title: "Titre", asShown: "Selon vues", north: "N", metres: "m",
        equipmentQuantity: "Qté", equipmentItem: "Matériel", equipmentBrand: "Marque", equipmentWeight: "Poids (kg)",
        equipmentTotal: "Total", weightEstimate: "Poids estimés : certains éléments n’ont pas de poids.",
        moreRows: "… et %d de plus", automaticSheetTitle: "Plan", automaticViewportName: "Plan de dessus")

    /// French for a French language code ("fr", "fr-CA"), English otherwise.
    public static func forLanguage(_ code: String?) -> SheetStrings {
        (code ?? "").lowercased().hasPrefix("fr") ? .french : .english
    }

    /// `text` with the core's English scale wording ("As shown") translated.
    func scaleText(_ text: String) -> String { text == "As shown" ? asShown : text }
}
