// Catalog generator (card F-06).
//
// Compiled together with the Phase 0 `CatalogSource/ProductLibrary.swift` and
// `CatalogSource/LibraryModels.swift` (see `../generate-catalog.sh`), so it enumerates the real
// catalog, loop-generated truss and deck variants included, instead of parsing source text.
//
//   CatalogGenerator write <out.json>   write the JSON, then read it back and check parity
//   CatalogGenerator check <file.json>  fail unless <file.json> is byte-identical to a fresh
//                                       generation and matches the Swift catalog field by field
//
// Output is deterministic (catalog order, sorted keys, no timestamp): regenerating an unchanged
// catalog gives a byte-identical file.

import Foundation

/// One product as stored in the JSON. Must stay in step with `CatalogProduct` in the core package.
struct Entry: Codable {
    var id: String
    var brand: String
    var model: String
    var category: String
    var family: String
    var shape: String
    var width: Double
    var height: Double
    var depth: Double
    var weight: Double
    var power: Int
    var specs: String
}

struct CatalogFile: Decodable {
    var schemaVersion: Int
    var products: [Entry]
}

/// The app stores sizes as `Float`. Going through the shortest decimal text (0.41 → "0.41")
/// keeps the JSON readable; `JSONEncoder` on the widened Double would write 0.4099999964237213.
func decimal(_ f: Float) -> Double {
    guard let d = Double(String(f)) else { fatalError("Cannot convert \(f)") }
    return d
}

func makeEntries() -> [Entry] {
    ProductLibrary.all.map { p in
        Entry(id: p.id, brand: p.brand, model: p.model, category: p.category.rawValue, family: p.family,
              shape: p.shape.rawValue, width: decimal(p.width), height: decimal(p.height), depth: decimal(p.depth),
              weight: decimal(p.weight), power: p.power, specs: p.specs)
    }
}

func render(_ entries: [Entry]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let lines = try entries.map { "    " + String(decoding: try encoder.encode($0), as: UTF8.self) }
    let text = """
    {
      "schemaVersion": 1,
      "source": "Generated from Tools/CatalogGenerator/CatalogSource/ProductLibrary.swift by Packages/VisionStageCore/Tools/generate-catalog.sh. Do not edit by hand.",
      "units": {"depth": "m", "height": "m", "power": "W", "weight": "kg", "width": "m"},
      "products": [
    \(lines.joined(separator: ",\n"))
      ]
    }

    """
    return Data(text.utf8)
}

/// Compares a decoded JSON catalog with the Swift catalog, field by field. Returns problems.
func parityProblems(_ data: Data) -> [String] {
    let file: CatalogFile
    do { file = try JSONDecoder().decode(CatalogFile.self, from: data) } catch { return ["JSON does not decode: \(error)"] }
    let swift = ProductLibrary.all
    var problems: [String] = []
    if file.products.count != swift.count {
        problems.append("Count differs: JSON \(file.products.count), Swift \(swift.count)")
    }
    for (j, p) in zip(file.products, swift) {
        func check(_ ok: Bool, _ field: String) { if !ok { problems.append("\(p.id): \(field) differs") } }
        check(j.id == p.id, "id")
        check(j.brand == p.brand, "brand")
        check(j.model == p.model, "model")
        check(j.category == p.category.rawValue, "category")
        check(j.family == p.family, "family")
        check(j.shape == p.shape.rawValue, "shape")
        check(Float(j.width) == p.width, "width")
        check(Float(j.height) == p.height, "height")
        check(Float(j.depth) == p.depth, "depth")
        check(Float(j.weight) == p.weight, "weight")
        check(j.power == p.power, "power")
        check(j.specs == p.specs, "specs")
    }
    return problems
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3, ["write", "check"].contains(args[1]) else {
    fail("usage: CatalogGenerator write|check <file.json>")
}
let url = URL(fileURLWithPath: args[2])

let all = ProductLibrary.all
let duplicates = ProductLibrary.validate()
if !duplicates.isEmpty { fail("Swift catalog has duplicate IDs:\n" + duplicates.joined(separator: "\n")) }
let fresh = try render(makeEntries())

switch args[1] {
case "write":
    try fresh.write(to: url)
default:
    guard let existing = try? Data(contentsOf: url) else { fail("Cannot read \(url.path)") }
    if existing != fresh { fail("\(url.path) is out of date; run Tools/generate-catalog.sh") }
}

let problems = parityProblems(try Data(contentsOf: url))
if !problems.isEmpty { fail("Parity check failed:\n" + problems.joined(separator: "\n")) }

var perCategory: [String: Int] = [:]
for p in all { perCategory[p.category.rawValue, default: 0] += 1 }
let summary = perCategory.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
print("Parity OK: \(all.count) products, \(Set(all.map(\.id)).count) unique IDs, \(fresh.count) bytes, every field matches the Swift catalog (\(summary)).")
