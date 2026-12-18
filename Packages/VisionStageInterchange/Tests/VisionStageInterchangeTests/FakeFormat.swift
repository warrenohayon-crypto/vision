import Foundation
import simd
import Testing
import VisionStageCore
@testable import VisionStageInterchange

/// A tiny JSON-based format used to exercise the framework the way real importers will:
/// it declares a unit and up-axis (or not), builds a fragment in source space, normalizes it,
/// reports, reports progress and honours cancellation.
struct FakeFile: Codable {
    struct Box: Codable {
        var id: String          // stable source ID (UUID string)
        var name: String
        var layer: String?      // layer name
        var parent: String?     // parent box id
        var position: [Double]  // source units, source axes
        var size: [Double]      // source units
        var unsupported: Bool?  // something the importer cannot convert
    }
    var unit: String?           // "mm", "m", "in" …; nil = unitless
    var upAxis: String?         // "y" or "z"; nil = unstated
    var boxes: [Box]

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data("VSFAKE\n".utf8) + (try encoder.encode(self))
    }
}

extension InterchangeFormat {
    static let fake = InterchangeFormat(id: "fake", name: "Fake test format", fileExtensions: ["vsfake"],
                                        signatures: [.ascii("VSFAKE\n", strength: .strong)])
}

struct FakeImporter: Importer {
    var formats: [InterchangeFormat] { [.fake] }

    func importFile(at url: URL, format: InterchangeFormat, options: ImportOptions,
                    progress: ProgressReporter) async throws -> ImportResult {
        let raw = try Data(contentsOf: url)
        guard raw.starts(with: Data("VSFAKE\n".utf8)) else {
            throw InterchangeError.malformed(fileName: url.lastPathComponent, reason: "missing VSFAKE header")
        }
        let file = try JSONDecoder().decode(FakeFile.self, from: raw.dropFirst(7))
        var report = ImportReport(formatID: format.id, sourceName: url.lastPathComponent)

        let fileUnit = file.unit.flatMap { u in LinearUnit.common.first { $0.name == u } }
        let resolved = options.resolveSourceSpace(fileUnit: fileUnit, fileUpAxis: file.upAxis.flatMap(UpAxis.init(rawValue:)),
                                                  fallback: SourceSpace(unit: .metre, upAxis: .z))
        report.sourceSpace = resolved
        report.notes += resolved.notes

        // Build in source space with deterministic IDs …
        var fragment = StageDocument()
        let fileKey = url.lastPathComponent
        var layerIDs: [String: LayerID] = [:]
        for name in Set(file.boxes.compactMap(\.layer)).sorted() {
            let id: LayerID = DeterministicID.make("fake", fileKey, "layer", name)
            fragment.layers.append(DesignLayer(id: id, name: name))
            layerIDs[name] = id
            report.converted("layer")
        }
        let slow = options.boolSetting("fake.slow") ?? false
        for (i, box) in file.boxes.enumerated() {
            try progress.report(Double(i) / Double(max(file.boxes.count, 1)), phase: "Reading boxes")
            if slow { try await Task.sleep(nanoseconds: 20_000_000) }
            if box.unsupported == true {
                report.lost("box", message: "Box \(box.name) uses a feature this importer does not support", source: box.id)
                continue
            }
            guard let uuid = UUID(uuidString: box.id) else {
                report.lost("box", message: "Bad id \(box.id)", source: box.id)
                continue
            }
            let meshID: MeshID = DeterministicID.make("fake", fileKey, "mesh", box.id)
            fragment.meshes.upsert(Self.boxMesh(id: meshID, size: SIMD3(box.size[0], box.size[1], box.size[2])))
            let node = StageNode(id: NodeID(uuid), name: box.name,
                                 kind: .geometry(.mesh(MeshReference(meshID: meshID))),
                                 transform: StageTransform(translation: SIMD3(box.position[0], box.position[1], box.position[2])),
                                 layerID: box.layer.flatMap { layerIDs[$0] })
            if let parent = box.parent, let pid = UUID(uuidString: parent) {
                try fragment.add(node, under: NodeID(pid))
            } else {
                try fragment.add(node)
            }
            report.converted("box")
        }
        // … then normalize once (transforms and meshes only).
        try FragmentNormalizer.convert(&fragment, using: resolved.conversion)
        try progress.report(1, phase: "Done")
        return ImportResult(fragment: fragment, report: report)
    }

    /// An axis-aligned box mesh from the origin to `size` (source units, source axes).
    static func boxMesh(id: MeshID, size s: SIMD3<Double>) -> StageMesh {
        let f = SIMD3<Float>(s)
        let p: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(f.x, 0, 0), SIMD3(f.x, f.y, 0), SIMD3(0, f.y, 0),
            SIMD3(0, 0, f.z), SIMD3(f.x, 0, f.z), SIMD3(f.x, f.y, f.z), SIMD3(0, f.y, f.z),
        ]
        let idx: [UInt32] = [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4, 1, 2, 6, 1, 6, 5, 2, 3, 7, 2, 7, 6, 3, 0, 4, 3, 4, 7]
        return StageMesh(id: id, name: "box", positions: p, parts: [StageMesh.Part(indices: idx)])
    }
}

/// Writes node names and world positions as text lines in the target space.
struct FakeExporter: Exporter {
    var formats: [InterchangeFormat] { [.fake] }

    func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        var report = ExportReport(formatID: format.id, sourceName: url.lastPathComponent)
        let toTarget = CoordinateConversion(from: options.targetSpace ?? .model).inverse
        let world = document.worldTransforms()
        var lines = ["VSFAKE-EXPORT"]
        let ids = scope.sceneNodeIDs(in: document)
        for (i, id) in ids.enumerated() {
            try progress.report(Double(i) / Double(max(ids.count, 1)), phase: "Writing")
            guard let node = document.node(id), let w = world[id] else { continue }
            if !options.includeHidden && !document.isEffectivelyVisible(id) { continue }
            if case .annotation = node.kind {
                report.lost("annotation", message: "Annotations are not written", source: id.uuidString)
                continue
            }
            let p = toTarget.point(w.translation)
            lines.append("\(node.name) \(p.x) \(p.y) \(p.z)")
            report.converted("node")
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try progress.report(1, phase: "Done")
        return report
    }
}

// MARK: - Helpers

enum TestFiles {
    /// A fresh empty folder for one test.
    static func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("VSInterchangeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func write(_ data: Data, named name: String) throws -> URL {
        let url = try makeDirectory().appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
}

/// Collects progress updates from any thread.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [InterchangeProgress] = []
    var updates: [InterchangeProgress] { lock.withLock { items } }
    var reporter: ProgressReporter { ProgressReporter { [self] p in lock.withLock { items.append(p) } } }
}

func expectClose(_ a: SIMD3<Double>, _ b: SIMD3<Double>, tolerance: Double = 1e-9,
                 sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(simd_length(a - b) <= tolerance, "\(a) != \(b)", sourceLocation: sourceLocation)
}

/// A fixed fragment: two layers, a class, a mesh, a symbol with content, a group with children,
/// a fixture aimed at a focus point. Model space, fixed IDs.
enum SampleFragment {
    static let stageLayer = LayerID(UUID(uuidString: "10000000-0000-0000-0000-000000000001")!)
    static let riggingLayer = LayerID(UUID(uuidString: "10000000-0000-0000-0000-000000000002")!)
    static let trussClass = ClassID(UUID(uuidString: "20000000-0000-0000-0000-000000000001")!)
    static let mesh = MeshID(UUID(uuidString: "30000000-0000-0000-0000-000000000001")!)
    static let symbol = SymbolID(UUID(uuidString: "40000000-0000-0000-0000-000000000001")!)
    static let symbolContent = NodeID(UUID(uuidString: "50000000-0000-0000-0000-0000000000C0")!)
    static let deck = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000001")!)
    static let trussGroup = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000002")!)
    static let trussA = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000003")!)
    static let trussB = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000004")!)
    static let fixture = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000005")!)
    static let focus = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000006")!)
    static let instance = NodeID(UUID(uuidString: "50000000-0000-0000-0000-000000000007")!)

    static func make(deckX: Double = 0) throws -> StageDocument {
        var doc = StageDocument()
        doc.layers = [DesignLayer(id: stageLayer, name: "Stage"),
                      DesignLayer(id: riggingLayer, name: "Rigging", elevation: 6)]
        doc.classes.upsert(StageClass(id: trussClass, name: "Truss"))
        doc.meshes.upsert(FakeImporter.boxMesh(id: mesh, size: SIMD3(2, 1, 0.2)))
        try doc.addSymbol(SymbolDefinition(id: symbol, name: "Speaker"))
        try doc.insert(StageNode(id: symbolContent, name: "Cabinet", kind: .geometry(.mesh(MeshReference(meshID: mesh)))),
                       into: .symbol(symbol))

        try doc.add(StageNode(id: deck, name: "Deck", kind: .geometry(.mesh(MeshReference(meshID: mesh))),
                              transform: StageTransform(translation: SIMD3(deckX, 0, 0)), layerID: stageLayer))
        try doc.add(StageNode(id: trussGroup, name: "Truss", kind: .group, layerID: riggingLayer, classID: trussClass))
        try doc.add(StageNode(id: trussA, name: "Truss A", kind: .parametric(ParametricObject(typeID: .truss)),
                              transform: StageTransform(translation: SIMD3(-3, 0, 0)), layerID: riggingLayer, classID: trussClass),
                    under: trussGroup)
        try doc.add(StageNode(id: trussB, name: "Truss B", kind: .parametric(ParametricObject(typeID: .truss)),
                              transform: StageTransform(translation: SIMD3(3, 0, 0)), layerID: riggingLayer, classID: trussClass),
                    under: trussGroup)
        try doc.add(StageNode(id: focus, name: "Focus", kind: .focusPoint(FocusPoint()),
                              transform: StageTransform(translation: SIMD3(0, 2, 0)), layerID: stageLayer))
        try doc.add(StageNode(id: fixture, name: "Spot 1", kind: .fixture(FixtureData(fixtureID: "1", focusPointID: focus)),
                              transform: StageTransform(translation: SIMD3(0, 0, -0.5)), layerID: riggingLayer),
                    under: trussA)
        try doc.add(StageNode(id: instance, name: "Speaker L", kind: .symbolInstance(SymbolInstance(symbolID: symbol)),
                              transform: StageTransform(translation: SIMD3(-5, 0, 0)), layerID: stageLayer))
        return doc
    }
}
