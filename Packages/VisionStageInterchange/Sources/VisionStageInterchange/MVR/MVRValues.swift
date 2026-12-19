import Foundation
import simd
import VisionStageCore

/// Parsing of MVR value types.
enum MVRMatrix {
    /// `{ux,uy,uz}{vx,vy,vz}{wx,wy,wz}{ox,oy,oz}` (MVR Table 35): u, v, w are the local axes in the
    /// parent frame, o the origin, in the file's units (mm). Returned unconverted; convert with the
    /// scene's ``CoordinateConversion/transform(_:)``. Nil if it is not four triples of numbers or
    /// is singular.
    ///
    /// With `millimetresToMetres`, the origin is read straight into metres with an exact decimal
    /// shift (``MVRNumber``), so the result is already in model space for an mm, Z-up scene and
    /// every value the exporter wrote comes back bit for bit.
    static func parse(_ text: String, millimetresToMetres: Bool = false) -> StageTransform? {
        let groups = text.split(whereSeparator: { $0 == "{" || $0 == "}" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "," }
        guard groups.count == 4 else { return nil }
        var v: [SIMD3<Double>] = []
        for (i, g) in groups.enumerated() {
            let shift = millimetresToMetres && i == 3 ? -3 : 0
            let f = g.split(separator: ",").compactMap { MVRNumber.parse($0, shift: shift) }
            guard f.count == 3 else { return nil }
            v.append(SIMD3(f[0], f[1], f[2]))
        }
        let t = StageTransform(mvrU: v[0], v: v[1], w: v[2], o: v[3])
        let det = simd_double3x3(v[0], v[1], v[2]).determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        return t
    }

    /// True when every component of the transform is finite, so ``text(_:)`` writes it exactly.
    static func isWritable(_ t: StageTransform) -> Bool {
        let c = t.matrix.columns
        return [c.0, c.1, c.2, c.3].allSatisfy { v in (0..<4).allSatisfy { v[$0].isFinite } }
    }

    /// The MVR text of a model-space transform: basis as is, origin in millimetres, both exact
    /// (``MVRNumber``). The inverse of `parse(_:millimetresToMetres: true)`. Check
    /// ``isWritable(_:)`` first: non-finite components are written as 0.
    static func text(_ t: StageTransform) -> String {
        let c = t.mvrComponents()
        func triple(_ v: SIMD3<Double>, mm: Bool) -> String {
            let x = mm ? MVRNumber.millimetres(v.x) : MVRNumber.decimal(v.x)
            let y = mm ? MVRNumber.millimetres(v.y) : MVRNumber.decimal(v.y)
            let z = mm ? MVRNumber.millimetres(v.z) : MVRNumber.decimal(v.z)
            return "{" + x + "," + y + "," + z + "}"
        }
        return triple(c.u, mm: false) + triple(c.v, mm: false) + triple(c.w, mm: false) + triple(c.o, mm: true)
    }

    enum Address: Equatable {
        case unpatched
        case address(DMXAddress)
        case invalid
    }

    /// An MVR `Address`: absolute (1-based over all universes: universe = (n−1)/512 + 1) or
    /// `Universe.Address`. `0` (and `0.0`) mean not patched (R-01 §3.2, §5; the absolute base is
    /// R-01's documented assumption).
    static func dmxAddress(_ text: String, dmxBreak: Int) -> Address {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .unpatched }
        if let dot = t.firstIndex(of: ".") {
            guard let u = Int(t[..<dot]), let a = Int(t[t.index(after: dot)...]) else { return .invalid }
            if u == 0 && a == 0 { return .unpatched }
            let address = DMXAddress(dmxBreak: dmxBreak, universe: u, address: a)
            return address.isValid ? .address(address) : .invalid
        }
        guard let n = Int(t), n >= 0 else { return .invalid }
        if n == 0 { return .unpatched }
        return DMXAddress(dmxBreak: dmxBreak, absolute: n).map(Address.address) ?? .invalid
    }
}

/// IDs the exporter makes up and the importer recognises.
enum MVRIDs {
    /// The `uuid` written for an MVR `Symbol` whose geometry item has no ``GeometryItem/sourceID``
    /// (the attribute is required): derived from the owner (node or symdef) and the symbol's index
    /// among the owner's `Symbol` elements. The importer maps it back to nil, so a VisionStage
    /// export re-imports unchanged.
    static func generatedSymbolUUID(owner: UUID, index: Int) -> UUID {
        DeterministicID.uuid(name: ["mvr-export", "symbol-item", owner.uuidString, String(index)].joined(separator: "\u{1F}"))
    }
}
