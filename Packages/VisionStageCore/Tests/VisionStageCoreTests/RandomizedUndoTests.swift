import Foundation
import simd
import Testing
@testable import VisionStageCore

/// Random sequences of commands, undos, redos and coalesced drags against a model timeline of
/// documents. After every step the store's document must equal the model exactly, the reported
/// change must match a brute-force diff, and the document must still validate.
@MainActor
@Suite("Randomized apply/undo/redo")
struct RandomizedUndoTests {
    @Test(arguments: [1, 2, 3, 42, 2026] as [UInt64])
    func randomSequenceMatchesModel(seed: UInt64) throws {
        var rng = SeededGenerator(seed: seed)
        let start = try SampleDocuments.demoRig()
        let store = DocumentStore(document: start, undoLimit: 10_000)

        // Model: a linear timeline of documents and a cursor (the store's position in it).
        var timeline = [start]
        var cursor = 0
        var openKey: Int?
        var counts: [String: Int] = [:]

        var lastEvent: DocumentStore.ChangeEvent?
        store.addChangeObserver { lastEvent = $0 }

        for _ in 0..<400 {
            let before = store.document
            let roll = Int.random(in: 0..<100, using: &rng)

            if roll < 15 {
                let had = cursor > 0
                let change = try store.undo()
                openKey = nil
                #expect((change != nil) == had)
                if had {
                    cursor -= 1
                    expectChange(try #require(change), from: before, to: store.document)
                }
                counts["undo", default: 0] += 1
            } else if roll < 25 {
                let had = cursor < timeline.count - 1
                let change = try store.redo()
                openKey = nil
                #expect((change != nil) == had)
                if had {
                    cursor += 1
                    expectChange(try #require(change), from: before, to: store.document)
                }
                counts["redo", default: 0] += 1
            } else if roll < 28 {
                store.endCoalescing()
                openKey = nil
            } else {
                let (name, command, key) = Self.randomCommand(in: before, rng: &rng)
                do {
                    let change = try store.apply(command, coalescingKey: key)
                    expectChange(change, from: before, to: store.document)
                    #expect(lastEvent?.origin == .apply)
                    if let key, key == openKey {
                        // Merged into the current step: same "before", new "after".
                        timeline[cursor] = store.document
                        timeline.removeSubrange((cursor + 1)...)
                    } else {
                        timeline.removeSubrange((cursor + 1)...)
                        timeline.append(store.document)
                        cursor += 1
                    }
                    openKey = key
                    counts[name, default: 0] += 1
                } catch {
                    #expect(store.document == before, "a failed \(name) must leave the document unchanged")
                    counts["failed \(name)", default: 0] += 1
                }
            }

            #expect(store.document == timeline[cursor])
            #expect(store.undoCount == cursor)
            #expect(store.redoCount == timeline.count - 1 - cursor)
            let issues = store.document.validate()
            #expect(issues.isEmpty, "\(issues)")
            if store.document != timeline[cursor] || !issues.isEmpty { return }
        }

        // Unwind everything and replay it.
        while store.canUndo { try store.undo() }
        #expect(store.document == start)
        #expect(!store.isDirty)
        while store.canRedo { try store.redo() }
        #expect(store.document == timeline.last)

        // Every command type actually ran.
        for name in ["transform", "delete", "add", "move", "group", "ungroup", "layer", "class", "parameter", "table", "multipatch", "drag"] {
            #expect(counts[name, default: 0] > 0, "\(name) never applied (seed \(seed))")
        }
    }

    /// A random command over the current document. Some will fail (cycles, non-parametric nodes);
    /// failures are part of the test.
    static func randomCommand(in doc: StageDocument, rng: inout SeededGenerator) -> (String, any DocumentCommand, Int?) {
        let nodes = doc.sceneNodeIDs()
        func anyNode() -> NodeID { nodes.randomElement(using: &rng) ?? NodeID() }
        func someNodes(_ max: Int) -> [NodeID] { (0..<Int.random(in: 1...max, using: &rng)).map { _ in anyNode() } }
        let layers = doc.layers.map(\.id)
        let classes = doc.classes.sortedByID.map(\.id)
        func randomTransform() -> StageTransform {
            StageTransform(translation: SIMD3(Double.random(in: -10...10, using: &rng), Double.random(in: -10...10, using: &rng),
                                              Double.random(in: 0...10, using: &rng)),
                           rotation: simd_quatd(angle: Double.random(in: -3...3, using: &rng), axis: SIMD3(0, 0, 1)))
        }

        // Adds are weighted up (cases 12–15) so the document does not drain through deletes.
        switch Int.random(in: 0..<16, using: &rng) {
        case 0:
            return ("transform", SetTransformsCommand.setTransforms(Dictionary(someNodes(3).map { ($0, randomTransform()) },
                                                                               uniquingKeysWith: { a, _ in a })), nil)
        case 1:
            // A drag: same key as long as the model keeps it open (key 7 is reused on purpose).
            return ("drag", SetTransformsCommand.setTransform(randomTransform(), of: anyNode(), actionName: "Drag"), 7)
        case 2:
            return ("delete", DeleteNodesCommand(someNodes(2)), nil)
        case 3, 12, 13, 14, 15:
            let parent: NodeParent = Bool.random(using: &rng) || nodes.isEmpty ? .scene : .node(anyNode())
            let focusPoints = nodes.filter { doc.node($0)?.kind.tag == .focusPoint }
            let kind: NodeKind = switch Int.random(in: 0..<4, using: &rng) {
            case 0: .group
            case 1: .focusPoint(FocusPoint())
            case 2: .fixture(FixtureData(focusPointID: focusPoints.randomElement(using: &rng)))
            default: .parametric(ParametricObject(typeID: .deck, parameters: ["width": .length(2)]))
            }
            let node = StageNode(name: "New", kind: kind, transform: randomTransform(), layerID: layers.randomElement(using: &rng))
            let count = doc.childIDs(of: parent)?.count ?? 0
            return ("add", InsertNodeCommand(node, into: parent, at: Int.random(in: 0...count, using: &rng)), nil)
        case 4:
            let target: NodeParent = Bool.random(using: &rng) ? .scene : .node(anyNode())
            return ("move", MoveNodesCommand(someNodes(2), to: target, keepingWorldTransform: Bool.random(using: &rng)), nil)
        case 5:
            return ("group", GroupCommand(someNodes(4)), nil)
        case 6:
            let groups = nodes.filter { doc.node($0)?.kind == .group }
            return ("ungroup", UngroupCommand([groups.randomElement(using: &rng) ?? anyNode()]), nil)
        case 7:
            return ("layer", SetLayerCommand(layers.randomElement(using: &rng), of: someNodes(2),
                                             includingDescendants: Bool.random(using: &rng)), nil)
        case 8:
            return ("class", SetNodeValuesCommand.setClass(classes.randomElement(using: &rng)!, of: someNodes(3)), nil)
        case 9:
            let parametric = nodes.filter { doc.node($0)?.kind.parametric != nil }
            let target = Int.random(in: 0..<4, using: &rng) == 0 ? anyNode() : (parametric.randomElement(using: &rng) ?? anyNode())
            let value: PropertyValue? = Bool.random(using: &rng) ? .length(Double.random(in: 1...20, using: &rng)) : nil
            return ("parameter", SetNodeValuesCommand.setParameter(["width", "depth", "extra"].randomElement(using: &rng)!,
                                                                     to: value, of: [target]), nil)
        case 10:
            let layer = layers.randomElement(using: &rng)!
            let elevation = Double.random(in: -1...3, using: &rng)
            let visible = Bool.random(using: &rng)
            let command = (try? SetDocumentTablesCommand.editLayer(layer, in: doc) { $0.elevation = elevation; $0.isVisible = visible })
                ?? SetDocumentTablesCommand(DocumentTablesEdit(), actionName: "Nothing")
            return ("table", command, nil)
        case 11:
            // Multipatch: point a fixture at another fixture, so deletes have references to clear.
            let fixtures = doc.fixtures().map(\.node.id)
            guard fixtures.count >= 2 else { return ("transform", SetTransformsCommand.setTransforms([:]), nil) }
            let a = fixtures.randomElement(using: &rng)!
            let b = fixtures.filter { $0 != a }.randomElement(using: &rng)!
            return ("multipatch", EditNodeCommand(a) { node in
                guard case .fixture(var data) = node.kind else { return }
                data.multipatchParentID = b
                node.kind = .fixture(data)
            }, nil)
        default:
            preconditionFailure()
        }
    }
}
