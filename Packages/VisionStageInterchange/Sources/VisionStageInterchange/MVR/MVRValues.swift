import Foundation
import simd
import VisionStageCore

/// Parsing of MVR value types.
enum MVRMatrix {
    /// `{ux,uy,uz}{vx,vy,vz}{wx,wy,wz}{ox,oy,oz}` (MVR Table 35): u, v, w are the local axes in the
    /// parent frame, o the origin, in the file's units (mm). Returned unconverted; convert with the
    /// scene's ``CoordinateConversion/transform(_:)``. Nil if it is not four triples of numbers or
    /// is singular.
    static func parse(_ text: String) -> StageTransform? {
        let groups = text.split(whereSeparator: { $0 == "{" || $0 == "}" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "," }
        guard groups.count == 4 else { return nil }
        var v: [SIMD3<Double>] = []
        for g in groups {
            let f = g.split(separator: ",").compactMap { XMLNumber.double(String($0)) }
            guard f.count == 3 else { return nil }
            v.append(SIMD3(f[0], f[1], f[2]))
        }
        let t = StageTransform(mvrU: v[0], v: v[1], w: v[2], o: v[3])
        let det = simd_double3x3(v[0], v[1], v[2]).determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        return t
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
