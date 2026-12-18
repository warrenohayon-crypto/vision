# VisionStageRender

Builds a RealityKit entity tree from a VisionStageCore `StageDocument` and keeps it in step with
`DocumentStore` changes (card F-07). This package imports RealityKit and nothing UI-specific, so it
builds for visionOS, macOS and iOS 26. It tests on the Mac with `swift test`.

## Use

```swift
let renderer = DocumentRenderer()            // options: beams, helpers, hit-size, highlight, instancing
await renderer.prepare(store.document)       // optional: builds imported meshes off the main actor (F-10)
renderer.attach(to: store)                   // builds store.document, then applies every change event
content.add(renderer.root)                   // in a RealityView (or a RealityRenderer)
await renderer.prepareBeamMaterials()        // optional: switches beams to additive blending

// Taps and drags
if let id = renderer.nodeID(for: tappedEntity) { renderer.setSelection([id]) }
renderer.setDisplayScale(1 / 50)             // regrow small hit boxes for a 1:50 tabletop model
```

Without a store, call `renderer.load(document)` once, then
`renderer.apply(change, to: newDocument, origin:)` for each change.

## Public API

| API | What it does |
|---|---|
| `DocumentRenderer(options:catalog:)` | Creates the renderer. `catalog` defaults to `ProductCatalog.bundled`. |
| `root` | The entity to add to the scene. It is rotated −90° about X, so model (x, y, z) shows at RealityKit (x, z, −y). |
| `prepare(_:)` | Async, optional (F-10). Builds the document's imported meshes off the main actor, so a following `load`, `attach` or mesh import finds them ready instead of building them on the main thread. Await it right before; prepared meshes are dropped after the next build that could use them. |
| `load(_:)` | Full build. |
| `apply(_:to:origin:)` | Incremental update. `origin` `.replace` rebuilds everything. |
| `attach(to:)` | Follows a `DocumentStore`. |
| `nodeID(for:)` | Maps any hit entity back to its scene node. A tap on symbol content selects the instance. |
| `entity(for:)` | The node's entity, which carries its local transform. |
| `contentEntity(for:)` | The node's geometry entity, which carries the collision and input target. |
| `hitShape(for:)` | The node's `HitShape`: boxes in node space, minimum size, and whether boxes grow to a real-world minimum. |
| `selectionBounds(for:)` | The box the outline goes around, without beams. |
| `beamHints(for:)` | The node's beam hints. |
| `modelTransform(of:)` | The node's transform in model space. |
| `setSelection(_:)` | Draws a yellow outline as a child of each selected node's entity. The outline follows moves, is redrawn on rebuilds and is removed with the node. |
| `setDisplayScale(_:)` | Regrows small hit boxes and the outline thickness for the display scale. |
| `prepareBeamMaterials()` | Builds the additive beam material (async). |
| `waitForPendingWork()` | Waits for collision that is generated asynchronously. |
| `statistics` | Full builds, content builds, transform writes, entity count, beam updates, and per update the geometry-key checks (`lastUpdateKeyChecks`) and nodes whose beams or instances were recomputed (`lastUpdateBeamNodes`). |
| `instancedNodeCount` | Nodes drawn as product instances (`RenderOptions.instancing`). |
| `beamCount`, `beamBucketCount` | How many beams there are and how many colour buckets they use. |
| `StageNodeComponent` | Marks each scene-node entity with its `NodeID`. |
| `RenderEntityName` | The names of the entities the renderer creates. |
| `RenderOptions`, `HitShape`, `ModelSpec`, `BeamHint`, `RenderColor` | Value types. |

## Entity tree

- **`root`** (named `document`, rotated −90° about X), which holds:
  - **`node_<UUID>`**: one per scene node, with `StageNodeComponent` and the node's local transform. A scene root's transform also includes its layer's elevation. `isEnabled` is on when the node, its layer and its class are all visible, so the hierarchy gives the document's effective visibility. Its children are:
    - **`content`**: the node's merged geometry, `CollisionComponent`, `InputTargetComponent` and `HoverEffectComponent`.
    - **`selection`**: the outline, present only while the node is selected.
    - The child nodes' `node_…` entities.
  - **`beams`**: the beam layer, in model space: one child per colour bucket, each one instanced draw.
  - **`instances`**: with `RenderOptions.instancing`, one child per product spec drawing every scene node with that product as a GPU instance (the node's `content` then has collision but no model).

## How things are built

- **Products** (parametric nodes and fixtures) come from a port of the app's `ProductModelFactory`, including the Phase 0 cover fix.
  - **Primitives are collected as data.** They are merged into one `MeshResource` per product spec, with one part per material. Every node with the same spec shares that resource; the demo's ten identical spots draw one mesh.
  - **Spec resolution order:** the node's parameters come first (`width`, `height`, `depth`, `length`, `clearance`, truss `profile`, `quantity`, `hung`), then the catalog product, then type defaults.
  - **Fixtures without a catalog product** get a shape guessed from the GDTF type name.
- **Document meshes** become one `MeshResource` per mesh and version, shared by every node that uses it. Material slots resolve in this order: the node's reference, the class material, the class colour, then grey.
- **Symbol instances** clone a per-symbol template, so their meshes are shared. Nested and inline symbols work, and symbol cycles are guarded.
- **Curves** are drawn as thin tubes in the node's XY plane. **Annotations** use `generateText`, flat in XY unless they are billboards. **Cameras, focus points and plain lights** get small markers (`showHelpers`).

## Hit shapes (lessons from P0-06 and the review fix `d42b3c3`)

- **Structures** (roofs, mobile stages, tents, and anything over 4 m in two axes) get one box per part: leg, tower, top span or deck top. The inside stays empty.
- **Canopies and covers** get no box.
- **Structural parts** are never grown to the real-world minimum hit size.
- **Fixtures** get a box of the product's own size, below the mounting point, without the beam.
- **Ordinary objects** get one box around their solid geometry, which `setDisplayScale` grows so it stays tappable.
- **Large imported meshes** (a venue shell) use their triangles (`generateStaticMesh`, async), because any box would enclose the stage. The collision sits on each mesh entity, so the item's transform, scale included, applies.

## Fixture convention

- **Hanging light fixtures** (the app's `hangableShapes`: moving heads, pars, battens, strobes, blinders, profiles, fresnels, lasers, tubes and panels): the origin is the mounting point. The body hangs below it, with the beam along local −Z, as in GDTF.
- **Hanging fixtures on the floor** need a 180° rotation about X in their transform. The renderer does not guess from height, as the Phase 0 app did.
- **Floor equipment** (followspots, hazers, SFX units) stands on its origin.

## Beams (`RenderOptions.beams`, default `.simple`)

This is the first version from R-06:

- One cone per beam hint, aimed at the fixture's focus point when it has one.
- One shared unit cone; each quantised colour is one entity with a `MeshInstancesComponent` whose instances are the beams' transforms (apex, direction, radius and length) (F-10).
- Blending is additive (`UnlitMaterial.Program`, `blendMode = .add`) after `prepareBeamMaterials()`, and alpha before it. Beams don't write depth, so they never hide each other.
- After a change only the dirty beams are recomputed and only their instance slots are written: fixtures under a moved or rebuilt node, fixtures aiming at a moved focus point, and every beam after a layer or class-visibility change. F-07 recomputed every world transform and regenerated one merged mesh of all beams per change, including each drag sample.

Dimmer, pan/tilt, zoom, gobos, falloff and haze are Phase 4. Use `.off` to hide beams.

## Incremental updates

Product meshes that no node or symbol template uses any more are dropped after each update, so a width drag doesn't keep one mesh per intermediate size.

- **Rebuild decisions.** Each node keeps the last rendered `StageNode` and a geometry key: kind, class look, referenced materials, mesh and symbol versions, and GDTF type. After a change:
  - A transform change writes the transform only. Descendants follow through the hierarchy.
  - A changed key rebuilds that node's content only.
  - A node that ends up equal does nothing.
- **Table changes** (F-10: the old and new tables are diffed, and only nodes that use a changed entry are re-keyed; an unrelated edit checks no node):
  - Layers re-check elevation and visibility.
  - Classes re-check visibility (only nodes of classes whose visibility changed) and rebuild nodes whose class look changed.
  - Materials (directly or through a class's material), meshes and fixture types rebuild the nodes that use them.
- **Symbol content changes** bump the symbol's version, which rebuilds every instance, nested ones included.
- **Moves** between parents, the scene and symbols reparent, create or drop entities.
- **`.replace`** rebuilds everything.
- **The tests check equivalence** after random apply, undo, redo and cancel sequences, on the demo rig and on 300-object stress documents (with and without instancing): the incremental tree, the beam geometry and the GPU instance buffers must equal a fresh build. Offscreen renders check that partial instance updates draw the same picture.

## Tests

```sh
swift test                                          # 45 tests
VISIONSTAGE_RENDER_OUT=/some/folder swift test      # also writes demo-rig.png there
```

The render test draws the demo rig with `RealityRenderer` offscreen, using test-only lights and camera.

## Benchmark (F-10)

```sh
swift run -c release VisionStageBench                      # all stress profiles × 500 / 2,000 / 10,000 objects
swift run -c release VisionStageBench --instancing         # the same with RenderOptions.instancing
swift run -c release VisionStageBench --probe              # instancing and LOD experiments
swift run -c release VisionStageBench --no-beams           # with beams off, to separate their frame cost
swift run -c release VisionStageBench --profiles mixed --sizes 2000 --runs 9 --json out.json
```

Method, machine and numbers are in `docs/PERF.md`; raw output is in `docs/perf/`.
