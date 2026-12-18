# VisionStageInterchange

Importers and exporters for other apps' files, on top of `VisionStageCore`. It uses Foundation, simd and Compression only, so it builds and tests on the Mac:

```
cd Packages/VisionStageInterchange && swift build && swift test
```

## Layout

| Folder | Owner | What |
|---|---|---|
| `Framework/` | I-01 | `Importer`/`Exporter` protocols, `ImportOptions`, `InterchangeReport`, `FormatRegistry` (detection), progress |
| `Normalization/` | I-01 | `CoordinateConversion` (units + up-axis), `MeshRecentring`, `FragmentNormalizer`, `DocumentBounds`, `DeterministicID`, `ImportFinisher` |
| `Merge/` | I-01 | `ImportMergeCommand`: puts a fragment into a document as one undo step; re-import updates in place |
| `Shared/Zip/` | I-01 | `ZipArchive` (read, STORE + DEFLATE, CRC-checked) and `ZipWriter`, lifted from the R-01 spike |
| `Shared/GLB/` | I-02 | `MeshAsset`: a small pure-Swift glTF/GLB reader for meshes inside archives (node transforms baked); `EmbeddedMeshDecoder` hook for other mesh formats |
| `Shared/XML/` | I-02 | Tiny DOM on `XMLParser` (external entities off) |
| `MVR/`, `GDTF/` | I-02 | `MVRImporter`, `GDTFImporter`, `GDTFReader` (shared by both), `FixtureCatalogMatcher` |
| `Mesh/` | I-06 | `ImportedScene` (the loaders' format-neutral output), `MeshSceneLoader` + `MeshLoaderSet` (bytes in, scene out), `MeshSceneBuilder` (scene → fragment), `MeshSceneImporter`, USD/FBX unit metadata (`USDLayerMetadata`, including binary crate) |
| `MVR/`, `DXF/` … | I-02 … I-07 | One folder per format, owned by its card |

The Model I/O, GLTFKit2 and Assimp loaders live in the sibling package `Packages/VisionStageMeshImport` (see its README), so this package stays free of binary dependencies.

## Flow

1. `registry.importFile(at:options:progress:)`: detects the format, runs the importer, then `ImportFinisher` recentres far-away meshes, fills `report.bounds`, warns about implausible sizes and validates the fragment.
2. The app shows `result.report` and `ImportMergeCommand(result, options:).plan(for: document).summary` (added, updated and moved counts).
3. Then `store.apply(ImportMergeCommand(result, options: options))`, which is a single undo step. If `plan.isNoOp` (an unchanged re-import), the app can skip this step.

## Rules for importer authors

- **Never edit the user's document.** Return an `ImportResult` (fragment + report).
- **Normalize yourself, per asset.** Call `options.resolveSourceSpace(fileUnit:fileUpAxis:fallback:)` for each asset (an MVR scene is mm Z-up, its GLBs are m Y-up). It applies the user's overrides and records the origin of each choice: file, override or assumed. Put `resolved.notes` into the report, and convert with `resolved.conversion`:
  - Transforms: `transform(_:)`, which conjugates (`C·T·C⁻¹`).
  - Points: `point(_:)`.
  - Normals: `direction(_:)`.
  - Lengths: `length(_:)`.
  - Meshes: `mesh(_:)`.
  - If your content is only transforms and meshes, build it in source space and call `FragmentNormalizer.convert` once.
- **Y-up → Z-up** is +90° about X: source (x, y, z) becomes model (x, −z, y). A test checks that this is the exact inverse of F-07's render rotation.
- **Large coordinates:** pack positions from Double with `MeshRecentring.pack` and put the offset into the item transform. Packing Float data that is already far from the origin is too late, because the precision is already gone.
- **Stable IDs:**
  - Reuse source UUIDs (MVR).
  - Otherwise derive IDs with `DeterministicID.make(...)` (UUIDv5) from stable keys: a DXF handle, a layer name, a glTF node path. Then a re-import updates nodes instead of duplicating them.
  - Never change `DeterministicID.namespace`.
- **Report:** use the `report.converted/approximated/lost(category, message:, source:)` calls. Counts are exact; messages are capped at 50 per category. Use `report.merge(_:categoryPrefix:)` for nested reports (GDTF inside MVR).
- **Cancellation:** call `progress.report(_:phase:)` or `progress.checkCancellation()` every few thousand items, and let `CancellationError` propagate.
- **Format settings:** format-specific options go in `options.formatSettings["<format>.<name>"]`.

## Merge semantics (re-import)

- **Matching by ID:** a node whose ID exists is replaced in place, and moved if its parent changed. Layers, classes, symbols, meshes, materials, record formats, hanging positions and fixture types are upserted by ID.
- **Matching by name:** layers (with `.sourceLayers`) and classes are matched by name when their IDs are unknown (`matchByName`).
- **Layer placement:**
  - `.sourceLayers`: the file decides each node's layer.
  - `.newLayer` / `.existingLayer`: only new nodes go to the target; updated nodes keep their layer.
  - Nodes without a usable layer go to a layer named after the file (or the `.newLayer` name). With `matchByName`, an existing layer of that name is reused, so re-importing a layerless OBJ/STL/glTF does not create a second layer.
  - A scene root that changes layer keeps its world height, compensating for the difference in layer elevation.
- **User state:** with `preserveUserState` (the default), updated nodes, layers and classes keep their visibility and lock flags.
- **Not changed by a merge:**
  - Nodes that are in the document but not in the fragment are kept.
  - Children of updated nodes keep their order; new nodes are appended.
  - The fragment's `info` and `units` are ignored.
- **Known limits:**
  - Re-import restores the file's hierarchy, so nodes the user regrouped in VisionStage are moved back out.
  - Nodes deleted in the source stay in the document. Removing them needs provenance, such as a per-source tag; that is future work.

## MVR and GDTF (I-02)

- **Register:** `FormatRegistry(importers: [MVRImporter(), GDTFImporter(), …])`. Both take the `ProductCatalog` (default `.bundled`) and optional `meshDecoders` by extension.
- **Mapping:** see the doc comment on `MVRImporter`. Layers, classes, positions, symdefs and nodes keep their MVR UUIDs; truss, support, video screen and projector become parametric objects with the file's geometry; elements not interpreted stay as XML in `foreignData["mvr.<Element>"]`.
- **Fixture types** carry `GDTFFixtureType.details` (core, optional): geometry tree with beams, models (with mesh IDs for glTF models, scaled to the model's size), footprint per DMX break, physical data.
- **Patch:** address `0` = unpatched (skipped); a fixture with no non-zero address has `patch == nil`. Absolute addresses are read as 1-based (R-01's assumption).
- **Format settings:** `mvr.gltfUnit` (`mm`/`cm`/`m`/`in`/`ft`) and `mvr.gltfUpAxis` (`y`/`z`) for exporters that write glTF in other units; `mvr.loadGDTFGeometry`, `mvr.matchCatalog`, `gdtf.loadGeometry`. The import options' unit and axis overrides apply to the scene, not to glTF meshes.
- **Not yet:** 3DS meshes (reported as lost until I-06 passes a `"3ds"` decoder), textures, GDTF primitive models (`File=""`), `ChildPosition` kinematics (kept as `attachmentPoint`), `Connections`/`Protocols`/`MappingDefinition` semantics (kept as XML).
- **Real files:** `VISIONSTAGE_MVR_SAMPLES=<folder> swift test --filter RealMVRSample` runs the opt-in checks (currently `basic_gdtf.mvr` from the spec repo). Never commit those files.

## Notes for the next cards

- **I-06 (3DS for MVR):** expose a data-based 3DS loader as an `EmbeddedMeshDecoder` returning a `MeshAsset` in the file's own units (3DS in MVR is mm, Z up), and pass it as `MVRImporter(meshDecoders: ["3ds": …])` and `GDTFImporter(meshDecoders:)`.
- **I-03 (MVR export):** write `foreignData["mvr.*"]` back as XML, `GeometryItem.sourceID` as the `Symbol` UUID, symbol content node items as the `Symdef` child list. GDTF model meshes are referenced only from `GDTFFixtureType.details.models[].meshID`; `MeshRecentring` and `FragmentNormalizer` do not walk them (they are never recentred).
- **I-02 follow-up (MVR meshes via I-06):** MVR meshes can also be loaded with a `MeshLoaderSet` (`loadScene(data:fileName:)` then `MeshSceneBuilder.geometryItems(of:into:conversion:idKey:)`), using `SourceSpace.mvrScene` / `.gltf` / `.threeDSInMVR` (R-01 §4.4).
- **I-04 (DXF):**
  - Map `$INSUNITS` to a `LinearUnit`. With no `$INSUNITS` (R12), pass `fileUnit: nil` so the unit is "assumed" and the dialog asks.
  - Derive IDs from handles with `DeterministicID`.
  - The file name as the ID key collides for two different files with the same name and changes on rename. Consider a key the user can confirm on re-import.
- **I-04 (DXF), done:** `DXF/DXFImporter.swift`; register it with `registry.register(DXFImporter())`. One node per entity (IDs from handles), 3DFACEs batched per layer and colour, named blocks as symbols, anonymous blocks (dimensions) expanded inline. Every node keeps `foreignData["dxf.handle"]`; insert attributes are in `foreignData["dxf.attribute.<TAG>"]`. Settings: `dxf.sourceKey` (ID key instead of the file name) and `dxf.importPaperSpace`. Fixtures and their ezdxf ground truth are in `Tests/Fixtures/DXF` (`make_fixtures.py` regenerates them). `DocumentBounds` now includes 2D curves.
- **I-05 (DXF export):** write `dxf.handle` back where present so AutoCAD round trips keep handles; layer-0 symbol content has `layerID == nil`.
- **I-05 (DXF export), done:** `DXF/DXFExporter.swift`; register it with `registry.register(DXFExporter())`.
  - Writes ASCII AC1027 (AutoCAD 2013), UTF-8. Meshes become POLYFACE (one entity per mesh, split at 32767 vertices). Classes go to XDATA (`VISIONSTAGE` app ID) unless layer suffixes are asked for. Products and fixtures without geometry become one `VS_…` block per product type, holding a box and ATTDEFs (NAME, PRODUCT, MODEL, FIXTURE_ID, UNIT, PATCH, MODE).
  - Hidden layers are written off (negative ACI), never frozen: the importer folds frozen into `isVisible`, and the model has no frozen state.
  - Settings: `dxf.unit` (`mm` by default, or `cm`/`m`/`in`/`ft`), `dxf.view` (`3d` or `plan`), `dxf.meshes` (`polyface` or `3dface`), `dxf.classLayers` and `dxf.xdata`. `foreignData["dxf.handle"]` is reused when it is free.
  - Audit: `Scripts/audit_dxf_export.py --run` exports via `swift test --filter DXFExport` and checks every file with ezdxf (`pip install ezdxf`). It fails on audit errors or fixes and checks geometry against the `.expect.json` files. Pass files or folders instead of `--run` to audit any DXF.
- **I-06 (generic 3D), done:**
  - Whole-file imports go through `MeshSceneImporter` → `MeshSceneBuilder`: one root group named after the file, then groups and geometry nodes, built in source space and converted once.
  - IDs are keyed by `["mesh3d", fileName]` plus each node's name path. The ID-key caveat from I-04 applies: renaming the file creates new nodes.
  - A node that both draws meshes and has children gets an extra `<name> geometry` child.
  - `ImportFinisher` now ignores `missingLayer` issues (layerless nodes are normal in a fragment; the merge assigns the layer). This was a one-line change to a shared file.
  - **I-07:** when exporting USD, author `metersPerUnit = 1` (R-03 §3.2); readers treat an unauthored value as centimetres.
- **I-08 (UI):**
  - Show `report`, `report.bounds` and the `plan(for:).summary` before applying.
  - `centreOnOrigin` and `centreOnFloor` recompute from the bounds, so a changed file shifts every root on re-import. Store `summary.originOffset` and pass `.translate(offset)` next time.
- **Shared files:** every format card edits `Package.swift` (for dependencies such as GLTFKit2 and Assimp) and may add formats in `InterchangeFormat.knownFormats`. Keep those edits small to avoid merge conflicts.
