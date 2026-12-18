# VisionStageRender

Builds a RealityKit entity tree from a VisionStageCore `StageDocument` and keeps it in step with
`DocumentStore` changes (card F-07). This package imports RealityKit and nothing UI-specific, so it
builds for visionOS, macOS and iOS 26. It tests on the Mac with `swift test`.

## Use

```swift
let renderer = DocumentRenderer()            // options: beams, helpers, hit-size and highlight settings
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
| `statistics` | Full builds, content builds, transform writes, entity count and beam builds. |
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
  - **`beams`**: the merged beam layer, in model space.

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
- All cones are merged into one entity, with one mesh part per quantised colour.
- Blending is additive (`UnlitMaterial.Program`, `blendMode = .add`) after `prepareBeamMaterials()`, and alpha before it.
- The layer is rebuilt after every change.

Dimmer, pan/tilt, zoom, gobos, falloff and haze are Phase 4. Use `.off` to hide beams.

## Incremental updates

Product meshes that no node or symbol template uses any more are dropped after each update, so a width drag doesn't keep one mesh per intermediate size.

- **Rebuild decisions.** Each node keeps the last rendered `StageNode` and a geometry key: kind, class look, referenced materials, mesh and symbol versions, and GDTF type. After a change:
  - A transform change writes the transform only. Descendants follow through the hierarchy.
  - A changed key rebuilds that node's content only.
  - A node that ends up equal does nothing.
- **Table changes:**
  - Layers re-check elevation and visibility.
  - Classes re-check visibility and rebuild nodes whose class look changed.
  - Materials, meshes and fixture types rebuild the nodes that use them.
- **Symbol content changes** bump the symbol's version, which rebuilds every instance, nested ones included.
- **Moves** between parents, the scene and symbols reparent, create or drop entities.
- **`.replace`** rebuilds everything.
- **The tests check equivalence** after random apply, undo, redo and cancel sequences: the incremental tree must equal a fresh build.

## Tests

```sh
swift test                                          # 35 tests
VISIONSTAGE_RENDER_OUT=/some/folder swift test      # also writes demo-rig.png there
```

The render test draws the demo rig with `RealityRenderer` offscreen, using test-only lights and camera.
