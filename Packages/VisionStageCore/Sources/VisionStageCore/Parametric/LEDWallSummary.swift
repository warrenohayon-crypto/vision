import Foundation

/// What an LED wall is and needs (card D1-02): cabinet count, resolution, size, aspect ratio,
/// weight and power. Weights of rigging and typical power are planning estimates.
public struct LEDWallSummary: Sendable, Equatable {
    public var cabinet: LEDWallParameters.Cabinet
    public var cabinetCount: Int
    public var columns: Int
    public var rows: Int
    /// Pixels.
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Along the face (columns × cabinet width) and tall, metres.
    public var faceWidth: Double
    public var faceHeight: Double
    /// Plan extents (the chord and the bow of a curved wall), metres.
    public var overallWidth: Double
    public var overallDepth: Double
    /// Radius of a curved wall's front, metres; nil when flat.
    public var radius: Double?
    public var curveAngle: Double
    /// Kilograms: cabinets, then rigging (header bars or ground bars and braces, estimates).
    public var cabinetWeight: Double
    public var riggingWeight: Double
    /// Watts.
    public var maxPower: Double
    public var typicalPower: Double
    public var rigging: [LEDWallLayout.RiggingPiece]
    public var mounting: LEDWallParameters.Mounting
    /// Top of the wall above its origin (with a header bar), metres.
    public var topHeight: Double

    public init(_ layout: LEDWallLayout) {
        let p = layout.parameters
        cabinet = p.cabinet
        cabinetCount = p.cabinetCount
        columns = p.columns
        rows = p.rows
        (pixelWidth, pixelHeight) = layout.resolution
        faceWidth = layout.faceWidth
        faceHeight = layout.faceHeight
        overallWidth = layout.overallWidth
        overallDepth = layout.overallDepth
        radius = layout.radius
        curveAngle = p.curveAngle
        cabinetWeight = p.cabinet.weight * Double(p.cabinetCount)
        rigging = layout.rigging
        riggingWeight = rigging.reduce(0) { $0 + $1.unitWeight * Double($1.count) }
        maxPower = p.cabinet.maxPower * Double(p.cabinetCount)
        typicalPower = p.cabinet.typicalPower * Double(p.cabinetCount)
        mounting = p.mounting
        topHeight = layout.topHeight
    }

    /// Cabinets and rigging, kilograms; nil when the cabinet's weight is unknown (0).
    public var totalWeight: Double? { cabinet.weight > 0 ? cabinetWeight + riggingWeight : nil }

    /// Pixel width over height (e.g. 1.778); 0 without pixels.
    public var aspectRatio: Double { pixelHeight > 0 ? Double(pixelWidth) / Double(pixelHeight) : 0 }

    /// The aspect ratio as small whole numbers when it is close to a common one ("16:9", "4:3",
    /// "21:9", "1:1", "3:4", "9:16", "32:9", "2:1", "3:1"), else the reduced pixel ratio when its terms
    /// are small, else nil (show ``aspectRatio`` as a decimal).
    public var aspectLabel: String? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let common: [(Int, Int)] = [(16, 9), (4, 3), (21, 9), (1, 1), (3, 4), (9, 16), (32, 9), (2, 1), (3, 1), (5, 4), (16, 10)]
        if let match = common.first(where: { abs(Double($0.0) / Double($0.1) - aspectRatio) / aspectRatio < 0.005 }) {
            return "\(match.0):\(match.1)"
        }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = gcd(pixelWidth, pixelHeight)
        let (a, b) = (pixelWidth / g, pixelHeight / g)
        return a <= 40 && b <= 40 ? "\(a):\(b)" : nil
    }
}

extension LEDWallParameters {
    public var layout: LEDWallLayout { LEDWallLayout(self) }
    public var summary: LEDWallSummary { LEDWallSummary(LEDWallLayout(self)) }
}
