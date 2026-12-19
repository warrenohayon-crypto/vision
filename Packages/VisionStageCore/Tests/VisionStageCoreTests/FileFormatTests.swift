import Foundation
import Testing
import simd
@testable import VisionStageCore

/// A scratch directory removed at deinit.
final class TempDirectory {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("vstage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Placeholder GDTF bytes for the demo rig's two fixture types (not real GDTF archives; the core never parses them).
func demoRigPackage() throws -> VStagePackage {
    let doc = try SampleDocuments.demoRig()
    var gdtf: [String: Data] = [:]
    for type in doc.fixtureTypes.sortedByID { gdtf[type.fileName] = Data("placeholder GDTF for \(type.name)\n".utf8) }
    return VStagePackage(document: doc, gdtfFiles: gdtf)
}

/// A document that exercises what the demo rig does not: dates with fractional seconds, a bare
/// mesh, a multi-part mesh, textures, foreign data, nested property values and non-ASCII text.
func edgeCasePackage() throws -> VStagePackage {
    var (doc, layer) = makeEmptyDoc()
    doc.info = DocumentInfo(title: "Edge cases — ünïcödé ✓", notes: "line 1\nline 2",
                            createdAt: Date(timeIntervalSinceReferenceDate: 123_456_789.123_456_7),
                            modifiedAt: Date(timeIntervalSinceReferenceDate: 812_345_678.987_654_3))
    doc.units = DocumentUnits(displayUnit: .feetInches, displayPrecision: 16)
    doc.foreignData = ["mvr.UserData": "<UserData><Data provider=\"x\"/></UserData>", "a/b": "slash"]

    let bare = StageMesh(name: "", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], parts: [.init(indices: [0, 1, 2])])
    let multi = StageMesh(name: "Two parts", positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0.1234567)],
                          normals: Array(repeating: SIMD3(0, 0, 1), count: 4),
                          uvs: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)],
                          parts: [.init(materialSlot: 0, indices: [0, 1, 2]), .init(materialSlot: 3, indices: [1, 3, 2])],
                          source: .init(fileName: "scan.obj"))
    let empty = StageMesh(name: "Empty", positions: [], parts: [], source: .init(fileName: "", contentHash: ""))
    for m in [bare, multi, empty] { doc.meshes.upsert(m) }

    let textured = StageMaterial(name: "Textured", baseColorTexture: "wood.png", normalTexture: "wood normal.png")
    doc.materials.upsert(textured)

    var node = StageNode(name: "Mesh node", kind: .geometry(FreeGeometry(items: [
        .mesh(MeshReference(meshID: multi.id, materials: [textured.id, nil, nil, textured.id]),
              transform: StageTransform(translation: SIMD3(1e-9, -123_456.789, 0.1 + 0.2)), sourceID: UUID()),
        .mesh(MeshReference(meshID: bare.id)),
    ], curves: CurveSet(curves: [.arc(center: SIMD2(0, 0), radius: 2, startAngle: 0, endAngle: 270), .circle(center: SIMD2(1, 1), radius: 0.5)]))),
                         transform: StageTransform(translation: SIMD3(1, 2, 3), rotation: simd_quatd(angle: 0.3, axis: simd_normalize(SIMD3(1, 2, 3))),
                                                   scale: SIMD3(1, 2, 0.5)),
                         layerID: layer, foreignData: ["mvr.Connections": "<Connections/>"])
    let format = RecordFormat(name: "Data", fields: [.init(name: "Nested", type: .dictionary)])
    doc.recordFormats.upsert(format)
    node.setRecordValue(.dictionary(["list": .array([.int(1), .double(2.5), .vector3(SIMD3(1, 2, 3)), .uuid(UUID()), .color(.white)]),
                                     "zeta": .bool(false), "alpha": .angle(-45)]), format: format.id, field: "Nested")
    let meshNode = try doc.add(node)
    try doc.add(StageNode(name: "Child", kind: .group, layerID: layer, isVisible: false, isLocked: true), under: meshNode)

    return VStagePackage(document: doc, textures: ["wood.png": Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2]), "wood normal.png": Data()])
}

@Suite("File format .vstage")
struct FileFormatTests {
    let writer = VStageWriter(appVersion: "test")
    let reader = VStageReader()

    // MARK: Round trip and determinism

    @Test func demoRigRoundTripsInMemory() throws {
        let package = try demoRigPackage()
        let result = try reader.read(try writer.fileContents(of: package))
        #expect(result.package == package)
        #expect(result.problems == [])
        #expect(!result.wasMigrated)
    }

    @Test func edgeCasesRoundTripOnDisk() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("Edge.vstage")
        let package = try edgeCasePackage()
        try writer.write(package, to: url)
        let result = try reader.read(contentsOf: url)
        #expect(result.package == package)
        #expect(result.document.info.createdAt == package.document.info.createdAt)
        #expect(result.problems == [])
    }

    @Test func outputIsDeterministic() throws {
        for package in [try demoRigPackage(), try edgeCasePackage()] {
            let a = try writer.fileContents(of: package)
            let b = try writer.fileContents(of: package)
            #expect(a == b)
            // Save → load → save gives the same bytes.
            let reloaded = try reader.read(a).package
            #expect(try writer.fileContents(of: reloaded) == a)
        }
    }

    @Test func layoutKeepsMeshesOutOfTheJSON() throws {
        let package = try demoRigPackage()
        let contents = try writer.fileContents(of: package)
        let meshID = try #require(package.document.meshes.sortedByID.first?.id)
        #expect(contents.sortedPaths == [
            "document.json",
            "gdtf/Generic@Generic_Spot@1.0.gdtf",
            "gdtf/Generic@Generic_Wash@1.0.gdtf",
            "manifest.json",
            "meshes/\(meshID.uuidString).vsmesh",
        ])
        let json = try #require(String(data: contents.files["document.json"]!, encoding: .utf8))
        #expect(json.contains("\"meshes\":[]"))
        #expect(!json.contains("positions"))

        let manifest = try JSONDecoder().decode(VStageManifest.self, from: contents.files["manifest.json"]!)
        #expect(manifest.format == VStageFormat.formatIdentifier)
        #expect(manifest.formatVersion == 1)
        #expect(manifest.appVersion == "test")
        #expect(manifest.units == package.document.units)
        #expect(manifest.meshes.map(\.path) == ["meshes/\(meshID.uuidString).vsmesh"])
        #expect(manifest.gdtf.map(\.name) == ["Generic@Generic_Spot@1.0.gdtf", "Generic@Generic_Wash@1.0.gdtf"])
    }

    @Test func savingOverAnExistingPackageRemovesStaleFiles() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("Show.vstage")
        var package = try edgeCasePackage()
        try writer.write(package, to: url)
        let removed = try #require(package.document.meshes.sortedByID.first { $0.name == "Empty" })
        package.document.meshes.remove(removed.id)
        package.textures["wood normal.png"] = nil
        try writer.write(package, to: url)
        let result = try reader.read(contentsOf: url)
        #expect(result.problems == [.missingResource("textures/wood normal.png")])
        #expect(result.package == package)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent(VStageFormat.meshPath(for: removed.id)).path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: temp.url.path)
        #expect(leftovers == ["Show.vstage"])
    }

    // MARK: Mesh binary

    @Test func meshBinaryLayout() throws {
        let mesh = StageMesh(id: MeshID(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!), name: "Tri",
                             positions: [SIMD3(1, 2, 3), SIMD3(4, 5, 6), SIMD3(7, 8, 9)],
                             parts: [.init(materialSlot: 2, indices: [0, 1, 2])], source: .init(fileName: "a.glb"))
        let data = try MeshBinary.encode(mesh)
        // header 56 + strings "Tri"+"a.glb" (8 bytes, already aligned) + 1 part (8) + 3 positions (36) + 3 indices (12)
        #expect(data.count == 56 + 8 + 8 + 36 + 12)
        let bytes = [UInt8](data)
        #expect(Array(bytes[0..<4]) == Array("VSMH".utf8))
        #expect(Array(bytes[4..<8]) == [1, 0, 1, 0]) // version 1, flags: has source
        #expect(Array(bytes[8..<24]) == [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        #expect(Array(bytes[24..<28]) == [3, 0, 0, 0])
        #expect(Array(bytes[64..<72]) == [2, 0, 0, 0, 3, 0, 0, 0]) // part: material slot 2, 3 indices
        #expect(Array(bytes[72..<76]) == [0x00, 0x00, 0x80, 0x3F]) // first position x = 1.0f, little-endian
        #expect(try MeshBinary.decode(data) == mesh)
    }

    @Test func meshBinaryKeepsInvalidCountsForValidateToReport() throws {
        let mesh = StageMesh(name: "Odd", positions: [SIMD3(0, 0, 0)], normals: [SIMD3(0, 0, 1), SIMD3(0, 0, 1)],
                             parts: [.init(materialSlot: -1, indices: [0, 5])])
        #expect(try MeshBinary.decode(try MeshBinary.encode(mesh)) == mesh)
    }

    @Test func corruptMeshBytesThrowInsteadOfCrashing() throws {
        let data = try MeshBinary.encode(SampleDocuments.boxMesh(name: "Box", size: SIMD3(1, 1, 1)))
        // Every truncation, plus an extra byte, plus huge counts.
        for length in stride(from: 0, to: data.count, by: 7) {
            #expect(throws: (any Error).self) { try MeshBinary.decode(data.prefix(length)) }
        }
        #expect(throws: (any Error).self) { try MeshBinary.decode(data + [0]) }
        var huge = data
        huge.replaceSubrange(24..<28, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: (any Error).self) { try MeshBinary.decode(huge) }
        var badMagic = data
        badMagic[0] = 0
        #expect(throws: (any Error).self) { try MeshBinary.decode(badMagic) }
    }

    // MARK: Problems are reported, not fatal

    @Test func damagedPackageLoadsWithProblems() throws {
        let package = try edgeCasePackage()
        var contents = try writer.fileContents(of: package)
        let meshes = package.document.meshes.sortedByID
        let multi = try #require(meshes.first { $0.name == "Two parts" })
        let bare = try #require(meshes.first { $0.name == "" })
        let multiPath = VStageFormat.meshPath(for: multi.id), barePath = VStageFormat.meshPath(for: bare.id)
        contents.files[multiPath] = nil                                   // missing mesh file
        contents.files[barePath]!.removeLast(4)                           // truncated mesh file
        contents.files["textures/wood.png"]![0] = 0                       // checksum mismatch
        contents.files["meshes/stray.bin"] = Data([1, 2, 3])              // unlisted file

        let result = try reader.read(contents)
        #expect(result.problems.contains(.missingFile(multiPath)))
        #expect(result.problems.contains(.checksumMismatch(barePath)))
        #expect(result.problems.contains { if case .unreadableMesh(path: barePath, _) = $0 { true } else { false } })
        #expect(result.problems.contains(.checksumMismatch("textures/wood.png")))
        #expect(result.problems.contains(.unlistedFile("meshes/stray.bin")))
        // validate() ran: the node now points at meshes that did not load.
        let meshNode = try #require(result.document.nodes.first { $0.name == "Mesh node" })
        #expect(result.validationIssues.contains(.unknownMesh(meshNode.id, multi.id)))
        #expect(result.validationIssues.contains(.unknownMesh(meshNode.id, bare.id)))
        #expect(result.document.meshes.count == 1)
    }

    @Test func invalidDocumentIsReturnedWithItsValidationIssues() throws {
        var package = try demoRigPackage()
        let hall = try #require(package.document.nodes.first { $0.name == "Hall" })
        package.document.layers.removeAll { $0.id == hall.layerID }
        package.gdtfFiles = [:]
        let result = try reader.read(try writer.fileContents(of: package))
        #expect(result.package.document == package.document)
        #expect(result.validationIssues.contains(.unknownLayer(hall.id, hall.layerID!)))
        #expect(result.problems.contains(.missingResource("gdtf/Generic@Generic_Spot@1.0.gdtf")))
    }

    @Test func fatalErrors() throws {
        var contents = try writer.fileContents(of: try edgeCasePackage())
        var noManifest = contents
        noManifest.files["manifest.json"] = nil
        #expect(throws: VStageError.missingManifest) { try reader.read(noManifest) }

        var garbage = contents
        garbage.files["manifest.json"] = Data("not json".utf8)
        #expect(throws: VStageError.self) { try reader.read(garbage) }

        var badDocument = contents
        badDocument.files["document.json"] = Data("{\"info\": 3}".utf8)
        #expect(throws: VStageError.self) { try reader.read(badDocument) }

        contents.files["manifest.json"] = try manifestJSON(contents) { $0["formatVersion"] = 99 }
        #expect(throws: VStageError.newerFormatVersion(99)) { try reader.read(contents) }

        // An unsafe resource name is skipped and listed, not thrown (FIX-B; ResourceNameSafetyTests).
        #expect(try writer.fileContents(of: VStagePackage(document: StageDocument(), textures: ["../evil": Data()])).skippedResources == ["textures/../evil"])
        #expect(throws: VStageError.self) { try reader.read(contentsOf: URL(fileURLWithPath: "/nonexistent/x.vstage")) }
    }

    /// A hand-edited document.json whose child lists form cycles (in the scene and inside a symbol)
    /// must load and report them, not hang in validate().
    @Test(.timeLimit(.minutes(1))) func cyclicTreeIsReportedNotHung() throws {
        var (doc, layer) = makeEmptyDoc()
        let symbol = SymbolDefinition(name: "S")
        try doc.addSymbol(symbol)
        let a = StageNode(name: "A", kind: .group), b = StageNode(name: "B", kind: .group)
        try doc.insert(a, into: .symbol(symbol.id))
        try doc.insert(b, into: .node(a.id))
        let x = try doc.add(group("X", layer: layer)), y = try doc.add(group("Y", layer: layer), under: x)
        var contents = try writer.fileContents(of: VStagePackage(document: doc))

        var json = try #require(JSONSerialization.jsonObject(with: contents.files["document.json"]!) as? [String: Any])
        var nodes = try #require(json["nodes"] as? [[String: Any]])
        for i in nodes.indices {
            switch nodes[i]["id"] as? String {
            case b.id.uuidString: nodes[i]["childIDs"] = [a.id.uuidString] // B → A → B
            case y.uuidString: nodes[i]["childIDs"] = [x.uuidString]       // Y → X → Y
            default: break
            }
        }
        json["nodes"] = nodes
        contents.files["document.json"] = try JSONSerialization.data(withJSONObject: json)

        let result = try reader.read(contents)
        #expect(result.validationIssues.contains(.brokenParentLink(a.id)))
        #expect(result.validationIssues.contains(.brokenParentLink(x)))

        // The one-pass scene queries the renderer uses must not recurse forever on the cycle either:
        // each node is visited once.
        let loaded = result.package.document
        #expect(Set(loaded.worldTransforms().keys) == [x, y])
        #expect(Set(loaded.visibleSceneNodeIDs()) == [x, y])
        #expect(loaded.visibleSceneNodeIDs().count == 2)
    }

    // MARK: Migration hook

    @Test func migrationHookUpgradesAnOlderVersion() throws {
        let package = try edgeCasePackage()
        var contents = try writer.fileContents(of: package)
        // Fake an older "version 0" where the title sat at the top level of document.json.
        contents.files["manifest.json"] = try manifestJSON(contents) { $0["formatVersion"] = 0 }
        var doc = try #require(JSONSerialization.jsonObject(with: contents.files["document.json"]!) as? [String: Any])
        var info = try #require(doc["info"] as? [String: Any])
        doc["legacyTitle"] = info.removeValue(forKey: "title")
        doc["info"] = info
        contents.files["document.json"] = try JSONSerialization.data(withJSONObject: doc)

        // No step registered: refused with a clear error, never a crash.
        #expect(throws: VStageError.noMigration(fromVersion: 0)) { try reader.read(contents) }

        var migrations = VStageMigrations.standard
        migrations.register(VStageMigration(from: 0) { context in
            var info = context.document["info"] as? [String: Any] ?? [:]
            info["title"] = context.document.removeValue(forKey: "legacyTitle")
            context.document["info"] = info
        })
        let result = try VStageReader(migrations: migrations).read(contents)
        #expect(result.originalFormatVersion == 0)
        #expect(result.wasMigrated)
        #expect(result.manifest.formatVersion == VStageFormat.currentVersion)
        #expect(result.problems == [])
        // The JSON tree passes through JSONSerialization; every field, doubles and dates included, survives.
        #expect(result.package == package)

        let failing = VStageMigrations([VStageMigration(from: 0) { _ in throw CocoaError(.fileReadCorruptFile) }])
        #expect(throws: VStageError.self) { try VStageReader(migrations: failing).read(contents) }
    }

    private func manifestJSON(_ contents: VStageFileContents, _ edit: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: contents.files["manifest.json"]!) as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }
}
