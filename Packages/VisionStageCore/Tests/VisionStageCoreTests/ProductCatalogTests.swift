import Foundation
import Testing
import VisionStageCore

/// Card F-06. Field-by-field parity with the Phase 0 Swift catalog needs that code, so it runs in
/// `Tools/generate-catalog.sh` (write or `--check`); here the spot values below were copied from
/// `Tools/CatalogGenerator/CatalogSource/ProductLibrary.swift`.
@Suite("Product catalog")
struct ProductCatalogTests {
    let catalog = try! ProductCatalog.loadBundled()

    @Test func bundledCatalogHas623Products() {
        #expect(catalog.products.count == 623)
        #expect(ProductCatalog.bundled == catalog)
    }

    @Test func idsAreUnique() {
        #expect(catalog.duplicateIDs.isEmpty)
        #expect(Set(catalog.products.map(\.id)).count == catalog.products.count)
    }

    @Test func duplicateIDsAreReportedAndFirstWins() {
        let a = CatalogProduct(id: "x", brand: "A", model: "One", category: .lighting, family: "F", shape: .ledPar, width: 1, height: 1, depth: 1)
        var b = a; b.brand = "B"
        let c = CatalogProduct(id: "y", brand: "C", model: "Two", category: .audio, family: "F", shape: .wedge, width: 1, height: 1, depth: 1)
        let dupes = ProductCatalog(products: [a, c, b, b])
        #expect(dupes.duplicateIDs == ["x"])
        #expect(dupes.product(id: "x")?.brand == "A")
    }

    /// Every product ID `StageViewModel.loadDefaultStage()` places (from
    /// `grep -oE 'put\("[^"]+"' VisionStage/StageViewModel.swift | sort -u`).
    static let demoRigIDs = [
        "ampeg-svt-cl-8-10", "chauvet-professional-strike-array-4", "clay-paky-sharpy", "d-b-audiotechnik-m4",
        "digico-sd7-quantum", "dw-collector-s-series-kit", "generique-distro-powerlock-400-a",
        "generique-ecran-led-lateral-3-5-m", "generique-escalier-h160-cm", "generique-mur-led-10-5-6-m",
        "generique-regie-foh-3-3-m", "generique-rolling-riser-2-4-2-4-m-h40", "generique-scene-12-10-m-h150",
        "glp-impression-x4-bar-20", "l-acoustics-k2", "l-acoustics-kara-ii", "l-acoustics-ks28",
        "look-solutions-unique-2-1", "ma-lighting-grandma3-full-size", "magicfx-co2-jet", "magicfx-sparkular",
        "marshall-jcm800-stack", "martin-atomic-3000-led", "martin-mac-aura-xb", "nord-stage-4-stand",
        "prolyte-st-roof-14-12-m", "robe-megapointe", "robert-juliat-cyrano-2500", "shure-sm58-pied", "sony-hdc-3500",
    ]

    @Test(arguments: demoRigIDs)
    func demoRigIDResolves(_ id: String) {
        #expect(catalog.product(id: id) != nil, "Demo rig product \(id) is missing")
    }

    @Test func categoryCountsMatchTheSwiftCatalog() {
        let expected: [CatalogCategory: Int] = [
            .audio: 79, .backline: 22, .control: 26, .lighting: 174, .power: 12, .rigging: 17,
            .sfx: 15, .staging: 85, .truss: 139, .venue: 12, .video: 42,
        ]
        for category in CatalogCategory.allCases {
            #expect(catalog.products(in: category).count == expected[category], "\(category)")
        }
    }

    @Test func spotValuesMatchTheSwiftSource() throws {
        // c.light("Robe", "MegaPointe", hybrid, .movingHead, 0.41, 0.68, 0.25, kg: 22, W: 670, ...)
        let mega = try #require(catalog.product(id: "robe-megapointe"))
        #expect(mega == CatalogProduct(id: "robe-megapointe", brand: "Robe", model: "MegaPointe", category: .lighting,
                                       family: "Hybrid", shape: .movingHead, width: 0.41, height: 0.68, depth: 0.25,
                                       weight: 22, power: 670, specs: "470W lamp, beam/spot/wash, 1.8°–42°"))
        #expect(catalog.products.first?.id == "robe-megapointe")

        // Loop-generated truss: Prolyte H30V, 1.5 m, size 0.29, 5.5 kg/m.
        let truss = try #require(catalog.product(id: "prolyte-h30v-1-5-m"))
        #expect(truss.model == "H30V 1.5 m" && truss.family == "Box Truss" && truss.shape == .boxTruss)
        #expect(truss.width == 1.5 && truss.height == 0.29 && truss.depth == 0.29 && truss.weight == 8.25)
        #expect(catalog.product(id: "tomcat-spigoted-20-5-20-5-corner-block")?.shape == .cornerBlock)

        // Loop-generated deck: Litedeck 2×1 m at H20 (kg 30 + 8 × 0.2).
        let deck = try #require(catalog.product(id: "litedeck-2-1-m-h20-cm"))
        #expect(deck.model == "2×1 m H20 cm" && deck.category == .staging && deck.shape == .stageDeck)
        #expect(deck.width == 2 && deck.height == 0.2 && deck.depth == 1 && deck.weight == 31.6)

        // Generated assembled stage and stairs: English text (CONTENT-01), IDs still the slugs of
        // the original French names ("Générique Scène …", "Générique Escalier …").
        let stage = try #require(catalog.product(id: "generique-scene-12-10-m-h150"))
        #expect(stage.brand == "Generic" && stage.model == "Stage 12×10 m H150" && stage.weight == 4200)
        let stairs = try #require(catalog.product(id: "generique-escalier-h160-cm"))
        #expect(stairs.model == "Stairs H160 cm" && stairs.family == "Stairs" && stairs.depth == 2.08)

        let sam = try #require(catalog.product(id: "stageline-sam575"))
        #expect(sam.shape == .mobileStage && sam.weight == 45000 && sam.width == 20.1)
        #expect(catalog.products.last?.id == "generique-loge-dressing-6-3-m")
    }

    /// Product IDs are persisted keys (saved documents refer to them). Tests/Fixtures/catalog-ids-v1.txt
    /// holds every ID, in catalog order, as of CONTENT-01 (the English translation, which kept them).
    /// Adding products at the end is fine (append them to the file); never change or remove a line.
    @Test func productIDsNeverChange() throws {
        let url = fixturesDirectory.appendingPathComponent("catalog-ids-v1.txt")
        let frozen = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(frozen.count == 623)
        #expect(Array(catalog.products.map(\.id).prefix(frozen.count)) == frozen)
    }

    /// The catalog text is English (CONTENT-01). Brand names such as "Bütec" and "Défender" and the
    /// product name "Tour Hazer II" are proper nouns and keep their spelling.
    @Test func catalogTextIsEnglish() {
        let french = try! Regex(#"\b(?:Générique|Scène|Escalier|Praticable|Palan|Caméra|Lampe|Barre|Pont|Retour|Enceinte|couteaux|voies|cardioïde|amplifié|pied|Tente|Régie|Mur LED|Écran|Étincelles|Hybride|Truss carré|lentille|Stack basse|case standard|LED transparent)\b"#)
        for p in catalog.products {
            for text in [p.brand, p.model, p.family, p.specs] {
                #expect(text.firstMatch(of: french) == nil, "\(p.id): \(text)")
            }
        }
    }

    @Test func everyShapeAndCategoryIsUsed() {
        #expect(Set(catalog.products.map(\.shape)) == Set(CatalogShape.allCases))
        #expect(Set(catalog.products.map(\.category)) == Set(CatalogCategory.allCases))
    }

    @Test func stableKeysMatchTheApp() {
        #expect(CatalogCategory.allCases.map(\.rawValue) == [
            "staging", "lighting", "audio", "video", "truss", "rigging", "sfx", "control", "power", "backline", "venue",
        ])
        #expect(CatalogShape.allCases.count == 61)
        #expect(CatalogShape.movingHeadWash.rawValue == "movingHeadWash")
    }

    @Test func productsMapToDocumentObjectTypes() throws {
        func type(_ id: String) throws -> CatalogObjectType { try #require(catalog.product(id: id)).objectType }
        #expect(try type("robe-megapointe") == .fixture)
        #expect(try type("magicfx-sparkular") == .fixture)
        #expect(try type("look-solutions-unique-2-1") == .fixture)
        #expect(try type("prolyte-h30v-1-5-m") == .parametric(.truss))
        #expect(try type("prolyte-st-roof-14-12-m") == .parametric(.roof))
        #expect(try type("stageline-sam575") == .parametric(.mobileStage))
        #expect(try type("litedeck-2-1-m-h20-cm") == .parametric(.deck))
        #expect(try type("generique-escalier-h160-cm") == .parametric(.stairs))
        #expect(try type("generique-mur-led-10-5-6-m") == .parametric(.videoScreen))
        #expect(try type("l-acoustics-k2") == .parametric(.product))
        // Shape decides, not category.
        #expect(try type("robe-robospot-basestation") == .parametric(.product))
        #expect(try type("generique-regie-foh-3-3-m") == .parametric(.tent))
        #expect(try type("generique-pied-de-levage-genie-6-m") == .parametric(.truss))
        #expect(try type("sony-hdc-3500") == .parametric(.product))

        let fixtures = catalog.products.filter { $0.objectType == .fixture }
        #expect(fixtures.count >= 150)
        #expect(fixtures.allSatisfy { $0.category == .lighting || $0.category == .sfx })
    }

    @Test func makeNodeKindCarriesTheProductID() throws {
        let spot = try #require(catalog.product(id: "robe-megapointe")).makeNodeKind()
        #expect(spot.fixture?.catalogProductID == "robe-megapointe")

        let truss = try #require(catalog.product(id: "prolyte-h30v-1-5-m")).makeNodeKind()
        let object = try #require(truss.parametric)
        #expect(object.typeID == .truss && object.catalogProductID == "prolyte-h30v-1-5-m")
        #expect(object[parameter: "width"] == .length(1.5))
        #expect(object[parameter: "height"] == .length(0.29))
        #expect(object[parameter: "length"] == .length(1.5))
        #expect(try #require(catalog.product(id: "prolyte-st-roof-14-12-m")).makeNodeKind().parametric?[parameter: "length"] == nil)

        // Every product can be placed in a document.
        var doc = StageDocument()
        let layer = DesignLayer(name: "Catalog")
        doc.layers = [layer]
        for p in catalog.products {
            _ = try doc.add(StageNode(name: p.model, kind: p.makeNodeKind(), layerID: layer.id))
        }
        #expect(doc.nodes.count == 623)
    }

    @Test func decodingRejectsUnknownKeysAndVersions() {
        let product = #"{"id":"x","brand":"B","model":"M","category":"lighting","family":"F","shape":"%@","width":1,"height":1,"depth":1,"weight":0,"power":0,"specs":""}"#
        let good = #"{"schemaVersion":1,"products":[\#(product.replacingOccurrences(of: "%@", with: "ledPar"))]}"#
        #expect((try? ProductCatalog(data: Data(good.utf8)))?.products.count == 1)

        let badShape = good.replacingOccurrences(of: "ledPar", with: "hologram")
        #expect(throws: DecodingError.self) { try ProductCatalog(data: Data(badShape.utf8)) }

        let badVersion = good.replacingOccurrences(of: #""schemaVersion":1"#, with: #""schemaVersion":2"#)
        #expect(throws: ProductCatalog.LoadError.unsupportedSchemaVersion(2)) { try ProductCatalog(data: Data(badVersion.utf8)) }
    }

    @Test func brandsAreSortedAndFiltered() {
        let trussBrands = catalog.brands(in: .truss)
        #expect(trussBrands == trussBrands.sorted())
        #expect(trussBrands.contains("Prolyte") && !trussBrands.contains("Robe"))
        #expect(catalog.brands().count > trussBrands.count)
    }
}
