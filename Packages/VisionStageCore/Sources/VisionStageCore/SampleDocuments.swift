import Foundation

/// Sample documents built in code, for tests (F-02, F-03 round trip) and for renderer bring-up (F-07).
/// IDs are deterministic, so two builds of the same sample are equal.
public enum SampleDocuments {
    /// A small show: venue mesh, a deck, a roof with two truss spans, 20 patched fixtures on two
    /// hanging positions, a focus point, a symbol with two instances, a camera, an annotation,
    /// a work light and an inventory record format.
    public static func demoRig() throws -> StageDocument {
        var ids = DeterministicIDs()
        var doc = StageDocument(info: DocumentInfo(title: "Demo rig"), units: DocumentUnits(displayUnit: .millimeter))

        // Layers and classes
        let venueLayer = DesignLayer(id: ids.next(), name: "Venue")
        let stageLayer = DesignLayer(id: ids.next(), name: "Stage")
        let riggingLayer = DesignLayer(id: ids.next(), name: "Rigging")
        let lightingLayer = DesignLayer(id: ids.next(), name: "Lighting")
        doc.layers = [venueLayer, stageLayer, riggingLayer, lightingLayer]

        let venueClass = StageClass(id: ids.next(), name: "Venue")
        let deckClass = StageClass(id: ids.next(), name: "Deck")
        let trussClass = StageClass(id: ids.next(), name: "Truss")
        let roofClass = StageClass(id: ids.next(), name: "Roof")
        let spotClass = StageClass(id: ids.next(), name: "Lighting-Spot")
        let washClass = StageClass(id: ids.next(), name: "Lighting-Wash")
        for c in [venueClass, deckClass, trussClass, roofClass, spotClass, washClass] { doc.classes.upsert(c) }

        // Materials and the imported mesh (a 40 × 30 × 12 m hall shell, recentred on its floor).
        let concrete = StageMaterial(id: ids.next(), name: "Concrete", baseColor: StageColor(red: 0.55, green: 0.55, blue: 0.52), roughness: 0.9)
        let aluminium = StageMaterial(id: ids.next(), name: "Aluminium", baseColor: StageColor(red: 0.8, green: 0.8, blue: 0.82), metallic: 1, roughness: 0.35)
        let blackDeck = StageMaterial(id: ids.next(), name: "Black deck", baseColor: StageColor(red: 0.05, green: 0.05, blue: 0.05), roughness: 0.7)
        for m in [concrete, aluminium, blackDeck] { doc.materials.upsert(m) }
        doc.classes[trussClass.id]?.materialID = aluminium.id

        let venueMesh = boxMesh(id: ids.next(), name: "Hall", size: SIMD3(40, 30, 12), source: .init(fileName: "venue.glb", contentHash: "sha256:demo"))
        doc.meshes.upsert(venueMesh)

        // Libraries
        let inventory = RecordFormat(id: ids.next(), name: "Inventory", fields: [
            .init(name: "Owner", type: .string, defaultValue: .string("House")),
            .init(name: "Weight", type: .double),
            .init(name: "Asset tag", type: .string),
        ])
        doc.recordFormats.upsert(inventory)

        let frontPosition = HangingPosition(id: ids.next(), name: "Front truss")
        let rearPosition = HangingPosition(id: ids.next(), name: "Rear truss")
        doc.hangingPositions.upsert(frontPosition)
        doc.hangingPositions.upsert(rearPosition)

        let spotType = GDTFFixtureType(id: ids.next(), gdtfFixtureTypeID: UUID(uuidString: "6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E01"), revision: "1.0",
                                       name: "Generic Spot", manufacturer: "Generic", fileName: "Generic@Generic_Spot@1.0.gdtf",
                                       modes: [.init(name: "Standard", footprint: 16), .init(name: "Basic", footprint: 8)])
        let washType = GDTFFixtureType(id: ids.next(), gdtfFixtureTypeID: UUID(uuidString: "6B1A8D52-0D6E-4C5D-9A0E-5A3F0C1D2E02"), revision: "1.0",
                                       name: "Generic Wash", manufacturer: "Generic", fileName: "Generic@Generic_Wash@1.0.gdtf",
                                       modes: [.init(name: "Standard", footprint: 12)])
        doc.fixtureTypes.upsert(spotType)
        doc.fixtureTypes.upsert(washType)

        // Venue (imported mesh)
        try doc.add(StageNode(id: ids.next(), name: "Hall", kind: .geometry(.mesh(MeshReference(meshID: venueMesh.id, materials: [concrete.id]))),
                              transform: StageTransform(translation: SIMD3(0, 5, 0)), layerID: venueLayer.id, classID: venueClass.id, isLocked: true))

        // Deck: 12 × 8 m at 1.2 m, centred upstage of the origin.
        var deck = StageNode(id: ids.next(), name: "Main deck", kind: .parametric(ParametricObject(typeID: .deck, parameters: [
            "width": .length(12), "depth": .length(8), "height": .length(1.2), "legs": .bool(true),
        ], catalogProductID: "deck-2x1")), transform: StageTransform(translation: SIMD3(0, 4, 0)), layerID: stageLayer.id, classID: deckClass.id)
        deck.setRecordValue(.string("ACME-DECK-001"), format: inventory.id, field: "Asset tag")
        deck.setRecordValue(.double(1450), format: inventory.id, field: "Weight")
        try doc.add(deck)

        // Roof with two truss spans as children (same layer).
        let roofID = try doc.add(StageNode(id: ids.next(), name: "Ground-support roof", kind: .parametric(ParametricObject(typeID: .roof, parameters: [
            "width": .length(14), "depth": .length(10), "clearance": .length(9), "trussProfile": .string("F44"),
        ])), transform: StageTransform(translation: SIMD3(0, 4, 0)), layerID: riggingLayer.id, classID: roofClass.id))
        for (name, y, position) in [("Front truss", -3.0, frontPosition), ("Rear truss", 3.0, rearPosition)] {
            try doc.add(StageNode(id: ids.next(), name: name, kind: .parametric(ParametricObject(typeID: .truss, parameters: [
                "length": .length(12), "profile": .string("F34"),
            ], hangingPositionID: position.id)), transform: StageTransform(translation: SIMD3(0, y, 8)),
                                  layerID: riggingLayer.id, classID: trussClass.id), under: roofID)
        }

        // Focus point at centre stage, deck height + 1.5 m.
        let focusID = try doc.add(StageNode(id: ids.next(), name: "Centre stage", kind: .focusPoint(FocusPoint()),
                                            transform: StageTransform(translation: SIMD3(0, 4, 2.7)), layerID: lightingLayer.id))

        // 20 fixtures in two groups, hanging under the truss (fixture bodies hang, so they sit below the chord).
        let fixtureGroups: [(String, Double, HangingPosition, GDTFFixtureType, StageClass, Int)] = [
            ("Front fixtures", 1, frontPosition, spotType, spotClass, 101),
            ("Rear fixtures", 7, rearPosition, washType, washClass, 201),
        ]
        var nextAddress = 1
        for (groupName, y, position, type, cls, firstID) in fixtureGroups {
            let groupID = try doc.add(StageNode(id: ids.next(), name: groupName, kind: .group,
                                                transform: StageTransform(translation: SIMD3(0, y, 7.8)), layerID: lightingLayer.id, classID: cls.id))
            let footprint = type.modes[0].footprint ?? 1
            for i in 0..<10 {
                let fixture = FixtureData(gdtf: GDTFReference(fixtureTypeID: type.id), modeName: type.modes[0].name,
                                          patch: DMXPatch(universe: 1, address: nextAddress), fixtureID: "\(firstID + i)",
                                          fixtureIDNumeric: firstID + i, unitNumber: i + 1, function: cls.name,
                                          focusPointID: focusID, hangingPositionID: position.id)
                nextAddress += footprint
                try doc.add(StageNode(id: ids.next(), name: "\(type.name) \(i + 1)", kind: .fixture(fixture),
                                      transform: StageTransform(translation: SIMD3(-5.4 + Double(i) * 1.2, 0, 0)),
                                      layerID: lightingLayer.id, classID: cls.id), under: groupID)
            }
        }

        // A symbol (monitor wedge, drawn as a 2D outline) with two instances.
        let wedge = SymbolDefinition(id: ids.next(), name: "Monitor wedge")
        try doc.addSymbol(wedge)
        try doc.insert(StageNode(id: ids.next(), name: "Wedge outline", kind: .geometry(FreeGeometry(curves: CurveSet(curves: [
            .polyline(points: [SIMD2(-0.3, -0.2), SIMD2(0.3, -0.2), SIMD2(0.3, 0.2), SIMD2(-0.3, 0.2)], isClosed: true),
        ])))), into: .symbol(wedge.id))
        for x in [-2.0, 2.0] {
            try doc.add(StageNode(id: ids.next(), name: "Wedge", kind: .symbolInstance(SymbolInstance(symbolID: wedge.id)),
                                  transform: StageTransform(translation: SIMD3(x, 0.8, 1.2), rotationAboutZDegrees: 180),
                                  layerID: stageLayer.id))
        }

        // Camera, annotation, work light.
        try doc.add(StageNode(id: ids.next(), name: "FOH view", kind: .camera(CameraSettings(fieldOfView: 50)),
                              transform: StageTransform(translation: SIMD3(0, -20, 3)), layerID: venueLayer.id))
        try doc.add(StageNode(id: ids.next(), name: "DSC", kind: .annotation(Annotation(text: "DSC", textHeight: 0.2)),
                              transform: StageTransform(translation: SIMD3(0, 0, 1.2)), layerID: stageLayer.id))
        try doc.add(StageNode(id: ids.next(), name: "Work light", kind: .lightSource(LightSource(type: .point, intensity: 5000)),
                              transform: StageTransform(translation: SIMD3(0, 4, 10)), layerID: riggingLayer.id))
        return doc
    }

    /// A closed box mesh centred on X/Y with its base at Z = 0, 24 vertices, one material slot.
    public static func boxMesh(id: MeshID = MeshID(), name: String, size: SIMD3<Float>, source: StageMesh.Source? = nil) -> StageMesh {
        let h = SIMD3(size.x / 2, size.y / 2, 0)
        let lo = SIMD3<Float>(-h.x, -h.y, 0), hi = SIMD3<Float>(h.x, h.y, size.z)
        // Each face: normal and four corners (counter-clockwise seen from outside).
        let faces: [(SIMD3<Float>, [SIMD3<Float>])] = [
            (SIMD3(0, 0, -1), [SIMD3(lo.x, lo.y, lo.z), SIMD3(lo.x, hi.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(hi.x, lo.y, lo.z)]),
            (SIMD3(0, 0, 1), [SIMD3(lo.x, lo.y, hi.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(lo.x, hi.y, hi.z)]),
            (SIMD3(0, -1, 0), [SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(lo.x, lo.y, hi.z)]),
            (SIMD3(0, 1, 0), [SIMD3(hi.x, hi.y, lo.z), SIMD3(lo.x, hi.y, lo.z), SIMD3(lo.x, hi.y, hi.z), SIMD3(hi.x, hi.y, hi.z)]),
            (SIMD3(-1, 0, 0), [SIMD3(lo.x, hi.y, lo.z), SIMD3(lo.x, lo.y, lo.z), SIMD3(lo.x, lo.y, hi.z), SIMD3(lo.x, hi.y, hi.z)]),
            (SIMD3(1, 0, 0), [SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(hi.x, lo.y, hi.z)]),
        ]
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for (normal, corners) in faces {
            let base = UInt32(positions.count)
            positions += corners
            normals += Array(repeating: normal, count: 4)
            uvs += [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return StageMesh(id: id, name: name, positions: positions, normals: normals, uvs: uvs, parts: [.init(indices: indices)], source: source)
    }
}

/// Generates UUIDs 00000000-0000-4000-8000-000000000001, …002, … (valid v4 layout, deterministic).
/// A `prefix` fills the first group, so different samples don't share IDs.
struct DeterministicIDs {
    private var counter: UInt64 = 0
    private let prefix: UInt32

    init(prefix: UInt32 = 0) { self.prefix = prefix }

    mutating func nextUUID() -> UUID {
        counter += 1
        return UUID(uuidString: String(format: "%08X-0000-4000-8000-%012llX", prefix, counter))!
    }

    mutating func next<Tag>() -> StageID<Tag> { StageID(nextUUID()) }
}
