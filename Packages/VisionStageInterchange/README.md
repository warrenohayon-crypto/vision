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
| `Mesh/Export/` | I-07 | Generic 3D export: `ExportScene` + `ExportSceneBuilder`, writers for glTF/GLB, USDA/USDZ, OBJ+MTL, STL, `MeshExporter`, `ProceduralGeometrySource` |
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

## MVR export (I-03)

- **Register:** `FormatRegistry(exporters: [MVRExporter()])`. For tests and previews, `MVRExporter().exportData(document, scope:options:)` returns the bytes and the report. The same document and options always give the same bytes.
- **GDTF bytes:** `ImportResult.gdtfFiles` (MVR and GDTF importers) holds the original `.gdtf` bytes, keyed by `GDTFFixtureType.fileName`.
  - The app (I-08b, `StageEditor`) keeps them with the document and saves them in `VStagePackage.gdtfFiles`.
  - On export, the app passes them back as `ExportOptions.gdtfFiles`. Each is embedded byte for byte.
  - A fixture type without bytes keeps its `GDTFSpec` and is reported as lost; the receiving application uses its own copy.
- **Mapping:** see the doc comment on `MVRExporter`. In short:
  - IDs are written as MVR UUIDs.
  - The scene is in millimetres, Z up, with exact decimal text (`MVRNumber`): no exponents and no rounding, so a re-import is bit for bit.
  - The XML kept in `foreignData["mvr.*"]` goes back in its XSD position.
  - One GLB is written per mesh and material set. `asset.extras.visionstage` carries the mesh ID, name, source and material IDs, so a re-import keeps the same table rows.
  - Generated `Symbol` UUIDs, and `UnitNumber` 0 (both required by the XSD), are read back as nil.
- **Catalog fixtures without a GDTF** are written as `Fixture`s with a generated placeholder GDTF (`GDTFPlaceholder`):
  - It holds a box model of the product's size, a beam, and one dimmer channel per DMX break used.
  - This keeps the patch, IDs, focus and position, which a `SceneObject` would lose.
  - It is reported as approximated so the user replaces it with the manufacturer's file.
- **Parametric objects without imported geometry** are written as a box of their size: parameters first, then the catalog product, then the renderer's defaults. This is reported as approximated. Decks are written as their real pieces (D1-01).
- **Parametric parameters (PERF-02)** go into VisionStage's own `UserData` block (`MVR/MVRUserData.swift`): `<Data provider="VisionStage" ver="1">` with one `<Parametric uuid="…" geometry="…">` JSON entry per parametric object (type, parameters, catalog product, function, mode, position, and whether the MVR geometry was generated). Entries are sorted by UUID and the JSON has sorted keys, so exports stay deterministic.
  - Other applications ignore the block and see the plain geometry. Another provider's `UserData` blocks kept from an import are written back next to it; VisionStage's own block is never kept, so round trips do not pile up copies.
  - The importer restores the parameters when the object's `Geometries` still match the digest (name, matrix, layer, class, GDTF and children stay what the file says), drops the geometry the exporter generated with its meshes, and reports objects another application changed (they keep the file's geometry). A block with a newer `ver` is not read (reported).
- **Not exported, and reported:**
  - lights, cameras and annotations (written as a group if they have exported children)
  - 2D curves, records, layer and class colours, textures
  - fixture-only fields on a fixture that has its own geometry (written as a `SceneObject`)
  - a focus or multipatch whose target is not exported
- **Scope limits:**
  - **Kinds that come back differently.** Lights, cameras and annotations do not come back. Parametric objects come back as they were from a VisionStage export (PERF-02); from a file without VisionStage's block (another application's export, or an object it changed), decks, stairs and other non-MVR parametric types re-import as free geometry.
    - On re-import into the source document, `ImportMergeCommand` replaces those nodes with what came back. Today that replacement is destructive: catalog-only fixtures, for example, gain a placeholder GDTF type.
    - Without VisionStage's block, truss, support, video screen and projector objects keep their kind, but lose their parameters. If they had no imported geometry, they gain a box mesh.
    - **Fixture types without GDTF bytes.** A fixture type exported without its GDTF bytes comes back as a placeholder type with an ID derived from its file name. Its fixtures are then relinked to that placeholder; nothing else about them changes. Types imported from GDTF files always have derived IDs, so with their bytes they re-import unchanged.
    - The UI should warn about this, or offer a per-kind skip (I-08). `demoRigReimportChangesOnlyWhatMVRCannotHold` pins what changes.
  - **Symbol content.** It re-imports as one geometry node per symbol, with an ID derived from the symbol. Richer content (several nodes, groups, fixtures) comes back flattened, and the original content nodes stay as well. Only documents whose symbol content already has that shape re-import as a no-op.
  - **Hidden content.** Hidden objects, layers and classes are left out unless `includeHidden` is set. `targetSpace` is ignored.
- **Determinism across processes:** `VISIONSTAGE_PRINT_DIGESTS=1 swift test --filter exportDigests` prints SHA-256 digests of three exports. Compare them across runs.
- **XSD:** `VISIONSTAGE_MVR_XSD=/path/to/mvr.xsd swift test --filter validatesAgainstTheXSD` validates three exported documents with `xmllint`. The schema comes from the gdtf-share/mvr repository and is not committed.
  - The XSD makes `Gobo` and `ScaleHandeling` empty types. The spec text gives `Gobo` a file name, and VisionStage writes it, so a document with gobos fails that one XSD rule.
- **Importer changes made for the round trip:**
  - scene matrices parse exactly in the default mm, Z-up space
  - `UnitNumber` 0 imports as nil
  - glTF primitives that share accessors share vertices
  - unit-length normals are not renormalised
  - glTF `emissiveFactor` is read
  - a `SceneObject` holding only an exporter-generated `Symbol` imports as a symbol instance. The `Symbol` must sit at the origin, and its `uuid` must be the generated one or missing. A third-party file with such an object therefore also imports it as an instance. A free-geometry node holding only one bare symbol item comes back as an instance too.

## Generic 3D export (I-07)

- **Register:** the app calls `MeshImportLoaders.register(in: &registry)` (package `VisionStageMeshImport`), which also registers `MeshExporters.exporter()`: GLB, glTF, USDZ, OBJ and STL appear in `registry.exportableFormats`. That exporter uses the renderer's product models (`RenderedProductGeometry`). A bare `MeshExporter()` from this package writes catalog products as boxes of their size, reported as approximated.
- **Pipeline:** `ExportSceneBuilder` (document or selection → `ExportScene` in model space) → `ExportScene.converted(to:)` (file space) → a writer. Writers are pure Swift and deterministic.
- **Selection:** `ExportScope.nodes(ids)` exports those nodes with their descendants; a node whose parent is not exported keeps its world placement (layer elevation included).
- **Options** (for the export UI):
  - `ExportOptions.targetSpace`: unit and up-axis. `MeshExporter.defaultSpace(for:)` gives the default (glTF/GLB/USDZ/OBJ metres Y up, STL millimetres Z up, matching what the I-06 importers assume), and `MeshExporter.acceptsTargetSpace(_:)` says whether to offer the choice (not for glTF, which the spec fixes to metres Y up).
  - `formatSettings[MeshExportSettings.includeCatalogProducts] = "false"` leaves catalog products and parametric objects without their own mesh out.
  - `formatSettings[MeshExportSettings.objWriteMaterials] = "false"` writes the OBJ without a `.mtl`.
  - `includeHidden` as for MVR.
- **Companion files:** OBJ writes `<name>.mtl` next to the `.obj`. `exportFiles(...)` returns every file (main file first); the share sheet must offer all of them. `.gltf` embeds its buffer as a data URI, so it is one file.
- **What each format holds:**
  - glTF/GLB: node hierarchy (TRS; sheared matrices are baked into the meshes below), shared meshes, PBR base colour, metallic, roughness, emissive, `BLEND` + double-sided for translucent materials. No extensions, no textures.
  - USDZ: one USDA root layer (`metersPerUnit`, `upAxis`, `defaultPrim` always authored), `Xform` per node with `xformOp:transform`, a `Mesh` per material part bound to a `UsdPreviewSurface`. Sheared matrices are baked as for glTF (RealityKit misplaces a sheared `xformOp:transform`; the edge-case test caught it). Stored, 64-byte aligned (`ZipWriter(alignment:)`). Meshes are written once per placement (no USD instancing yet).
  - OBJ: one object per placement with world positions, `usemtl` per part; MTL with `Kd`, `d`, `Ke`, `Pr`, `Pm` (linear values).
  - STL (binary): all triangles in world space; no materials or hierarchy.
- **Not exported, and reported:** light beams and effects, helper glyphs (focus points without geometry, lights, cameras), annotations, 2D curves, textures.
- **Validation:** `Packages/VisionStageMeshImport/scripts/validate-exports.sh` writes every format for the festival demo, the demo rig, a probe and an edge-case document, then runs the Khronos glTF validator (npm `gltf-validator`, pinned) and `usdchecker --arkit --strict`. It exits non-zero on any error.
- **Shared file touched:** `Shared/Zip/ZipWriter.swift` gained an opt-in `alignment` parameter; without it the output is byte for byte what it was.

## Notes for the next cards

- **I-06 (3DS for MVR):** expose a data-based 3DS loader as an `EmbeddedMeshDecoder` returning a `MeshAsset` in the file's own units (3DS in MVR is mm, Z up), and pass it as `MVRImporter(meshDecoders: ["3ds": …])` and `GDTFImporter(meshDecoders:)`.
- GDTF model meshes are referenced only from `GDTFFixtureType.details.models[].meshID`. `MeshRecentring` and `FragmentNormalizer` do not walk them, so they are never recentred.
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
- **I-08 / I-08b (UI), done:** the app keeps GDTF bytes, shows the report and merge summary before applying, warns about re-import losses (with per-kind skips), and stores the centring offset in `foreignData` for re-imports. See `VisionStage/ImportExport/`.
- **Shared files:** every format card edits `Package.swift` (for dependencies such as GLTFKit2 and Assimp) and may add formats in `InterchangeFormat.knownFormats`. Keep those edits small to avoid merge conflicts.
