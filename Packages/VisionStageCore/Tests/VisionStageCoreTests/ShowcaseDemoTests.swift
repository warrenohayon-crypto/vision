import Foundation
import simd
import Testing
@testable import VisionStageCore

/// DEMO-02: the showcase demo ("New from Demo Rig") gives every panel real, clean data.
@Suite("Showcase demo")
struct ShowcaseDemoTests {
    let doc: StageDocument
    let catalog = ProductCatalog.bundled
    /// The app's channels-per-product table, read the way `PatchChannelCounts` reads it.
    var footprints: PatchFootprints {
        var channels: [String: Int] = [:]
        for (key, value) in doc.foreignData where key.hasPrefix(SampleDocuments.showcaseChannelKeyPrefix) {
            channels[String(key.dropFirst(SampleDocuments.showcaseChannelKeyPrefix.count))] = Int(value)
        }
        return PatchFootprints(catalogFallback: channels)
    }

    init() throws { doc = try SampleDocuments.showcaseDemo(createdAt: Date(timeIntervalSince1970: 1_800_000_000)) }

    private func nodes(where match: (StageNode) -> Bool) -> [StageNode] { doc.nodes.filter(match) }
    private func spans() -> [StageNode] { nodes { TrussSection.resolve($0, catalog: catalog) != nil } }

    @Test func isValidDeterministicAndLeavesTheFestivalDemoAlone() throws {
        #expect(doc.validate() == [])
        let again = try SampleDocuments.showcaseDemo(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(again == doc)
        #expect(doc.nodes.ids.allSatisfy { $0.uuidString.hasPrefix("0000DE02-") })
        // The CONTENT-01 festival demo keeps its own IDs.
        #expect(try SampleDocuments.festivalDemo().nodes.ids.allSatisfy { $0.uuidString.hasPrefix("00000F08-") })
    }

    @Test func trussGridIsFlownOnSnappedHoistsWithGreenLoads() throws {
        let spanNodes = spans()
        #expect(spanNodes.count == 3)
        let rigging = RiggingAnalysis(document: doc, catalog: catalog)
        #expect(rigging.runs.count == 3)
        #expect(rigging.runs.allSatisfy { $0.pointIDs.count >= 2 && $0.itemsWithoutWeight.isEmpty && $0.kind != .unstable })
        #expect(rigging.worstSeverity < .red)
        #expect(!rigging.issues.contains { $0.severity == .red })
        #expect(rigging.unriggedFlownItems.isEmpty)
        #expect(rigging.points.count == 8 && rigging.points.allSatisfy { $0.workingLoadLimit != nil && $0.designLoad > 0 })
        // The line arrays are direct loads on their own hoists.
        #expect(rigging.points.filter { $0.runIndex == nil }.allSatisfy { $0.directLoad > 500 })

        // Hoists and hung fixtures sit where the snapper puts them, as children of their span.
        let index = TrussSnapIndex(document: doc, catalog: catalog)
        let settings = TrussSnapSettings(captureDistance: 0.05)
        for span in spanNodes {
            for childID in span.childIDs {
                let child = try #require(doc.node(childID))
                guard child.kind.fixture != nil || TrussMounting.isRiggingPoint(child, catalog: catalog) else { continue }
                let world = try #require(doc.worldTransform(of: childID))
                let mounting = TrussMounting.of(child, world: world, catalog: catalog)
                let snap = try #require(TrussSnapper.snap(.point(world.translation), in: index, mounting: mounting,
                                                          fixtureWorld: world, settings: settings), "\(child.name)")
                #expect(snap.trussID == span.id && snap.worldTransform.isApproximatelyEqual(to: world, tolerance: 1e-9))
            }
        }
        let hung = nodes { $0.kind.fixture != nil && $0.parent != .scene }
        #expect(hung.count == 18)
        // Every hoist is flown (the equipment list and the Inspector's Mounting agree).
        let hoists = nodes { TrussMounting.isRiggingPoint($0, catalog: catalog) }
        #expect(hoists.count == 8 && hoists.allSatisfy { $0.kind.parametric?.parameters["hung"]?.boolValue == true })
        // The PA hangs toe in: each array's front (−Y) turns towards the centre line.
        for array in nodes(where: { $0.kind.parametric.map { LineArrayParameters.isParametricArray($0) } ?? false }) {
            let world = try #require(doc.worldTransform(of: array.id))
            let front = world.apply(toVector: SIMD3(0, -1, 0))
            #expect(front.x * world.translation.x < 0, "\(array.name)")
        }
    }

    @Test func fixturesArePatchedWithoutIssues() throws {
        let fixtures = nodes { $0.kind.fixture != nil }
        #expect(fixtures.count == 21)
        #expect(fixtures.allSatisfy { $0.kind.fixture?.patch?.primary != nil && $0.kind.fixture?.fixtureIDNumeric != nil })
        let report = doc.patchReport(footprints: footprints)
        #expect(report.issues == [])
        #expect(!report.hasErrors)
        #expect(report.entries.count == 21 && report.entries.allSatisfy { $0.isPatched && $0.footprint.channels != nil })
    }

    @Test func parametricObjectsAreThere() throws {
        let decks = nodes { $0.kind.parametric.map { DeckParameters($0) != nil } ?? false }
        #expect(decks.count == 1)
        let deck = try #require(decks.first?.kind.parametric.flatMap { DeckParameters($0) })
        #expect(deck.stairs.count == 2 && deck.system == "Litedeck")
        // A known platform system: the deck has a weight.
        let deckItem = StageItems.items(in: doc, catalog: catalog).first { $0.id == decks[0].id }
        #expect(deckItem?.totalWeight ?? 0 > 0)
        let walls = nodes { $0.kind.parametric.map(LEDWallParameters.isParametricWall) ?? false }
        #expect(walls.count == 1)
        let wall = try #require(walls.first?.kind.parametric.flatMap { LEDWallParameters($0, catalog: catalog) })
        #expect(wall.content == SampleDocuments.showcaseLEDContentName && wall.contentKind == .image)
        #expect(walls.first?.parent != .scene)
        let arrays = nodes { $0.kind.parametric.map { LineArrayParameters.isParametricArray($0) } ?? false }
        #expect(arrays.count == 2)
        let content = try #require(SampleDocuments.showcaseLEDContent)
        #expect(content.count < 16_384 && content.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(try SampleDocuments.showcaseDemoPackage().textures[SampleDocuments.showcaseLEDContentName] == content)
    }

    @Test func programmeViewsSheetAndPower() throws {
        let program = doc.lightingProgram
        #expect(program.looks.count == 3 && program.cues.count == 4)
        #expect(program.missingFixtures(in: doc).isEmpty)
        #expect(program.cues.allSatisfy { program.looks[$0.lookID] != nil })

        let presentation = doc.presentationSetup
        #expect(presentation.viewpoints.map(\.scale) == [.fullSize, .tabletop, .fullSize])
        #expect(presentation.options.count == 2 && presentation.optionGroups.count == 1)
        let walls = nodes { $0.kind.parametric.map(LEDWallParameters.isParametricWall) ?? false }
        let screens = nodes { $0.kind.parametric?.catalogProductID == "fast-fold-ecran-16-9-6-3-4-m" }
        let wall = try #require(walls.first), screen = try #require(screens.first)
        #expect(!screen.isVisible)
        let a = presentation.options[0].id, b = presentation.options[1].id
        #expect(doc.isVisibleInScene(wall.id, overrides: presentation.overrides(viewpoint: nil, activeOptions: [a])))
        #expect(!doc.isVisibleInScene(screen.id, overrides: presentation.overrides(viewpoint: nil, activeOptions: [a])))
        #expect(!doc.isVisibleInScene(wall.id, overrides: presentation.overrides(viewpoint: nil, activeOptions: [b])))
        #expect(doc.isVisibleInScene(screen.id, overrides: presentation.overrides(viewpoint: nil, activeOptions: [b])))

        let sheet = try #require(doc.sheetSet.sheets.first)
        #expect(doc.sheetSet.sheets.count == 1 && sheet.paper == .iso(.a3))
        #expect(sheet.viewports.map(\.content) == [.drawing, .equipmentTable])
        #expect(sheet.viewports[0].scale == 100 && sheet.viewports[0].projection == .top)
        let area = sheet.viewportArea
        for v in sheet.viewports {
            let r = v.paperRect
            #expect(r.origin.x >= area.origin.x && r.origin.y >= area.origin.y, "\(v.name)")
            #expect(r.origin.x + r.size.x <= area.origin.x + area.size.x && r.origin.y + r.size.y <= area.origin.y + area.size.y, "\(v.name)")
        }
        let plan = sheet.viewports[0].paperRect, table = sheet.viewports[1].paperRect
        #expect(plan.origin.x + plan.size.x <= table.origin.x)
        // Room under the plan for its label and scale bar, above the title block.
        #expect(plan.origin.y >= area.origin.y + 8)

        let power = PowerAnalysis(document: doc, catalog: catalog)
        #expect(power.issues == [])
        #expect(power.unassignedWatts == 0 && power.circuits.count > 3 && power.totalWatts > 20_000)
        #expect(power.circuits.allSatisfy { $0.status == .ok })
    }

    @Test func frenchChangesOnlyNames() throws {
        let fr = try SampleDocuments.showcaseDemo(createdAt: Date(timeIntervalSince1970: 1_800_000_000), language: .french)
        #expect(fr.validate() == [])
        #expect(fr.info.title == "Festival d'été — Grande scène")
        #expect(fr.nodes.ids == doc.nodes.ids && fr.sceneRootIDs == doc.sceneRootIDs)
        for n in doc.nodes {
            var french = try #require(fr.nodes[n.id])
            french.name = n.name
            #expect(french.kind == n.kind && french.transform == n.transform && french.parent == n.parent)
        }
        #expect(fr.nodes.contains { $0.name == "Pont face" } && fr.nodes.contains { $0.name == "Moteur lointain cour" })
        #expect(fr.lightingProgram.looks.values.contains { $0.name == "Plein feux" })
        #expect(fr.presentationSetup.options.map(\.name) == ["A : mur LED", "B : écran de projection"])
        #expect(fr.sheetSet.sheets.first?.title == "Plan de dessus et matériel")
        // Every French name is used.
        var english = Set(doc.nodes.map(\.name)).union(doc.layers.map(\.name)).union(doc.classes.values.map(\.name))
        english.formUnion(doc.lightingProgram.looks.values.map(\.name))
        english.formUnion(doc.lightingProgram.cues.map(\.name))
        english.formUnion(doc.presentationSetup.viewpoints.map(\.name))
        english.formUnion(doc.presentationSetup.options.flatMap { [$0.name, $0.group] })
        english.formUnion(doc.sheetSet.sheets.flatMap { [$0.title] + $0.viewports.map(\.name) })
        english.formUnion(PowerSetup(document: doc).circuits.flatMap { [$0.name, $0.distro] })
        english.formUnion([doc.info.title, doc.foreignData[StageDocument.eventVenueKey] ?? ""])
        let unused = Set(ShowcaseDemoNames.french.keys).subtracting(english).subtracting(["Spot", "Wash", "Beam", "Circuit"])
        #expect(unused.isEmpty, "\(unused)")
    }

    @Test func roundTripsThroughTheFileFormatWithItsContent() throws {
        let package = try SampleDocuments.showcaseDemoPackage(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        let contents = try VStageWriter(appVersion: "test").fileContents(of: package)
        let result = try VStageReader().read(contents)
        #expect(result.problems == [])
        #expect(result.document == package.document)
        #expect(result.package.textures == package.textures)
    }
}
