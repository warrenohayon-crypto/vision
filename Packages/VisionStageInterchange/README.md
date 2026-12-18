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
| `MVR/`, `DXF/`, `Mesh/` … | I-02 … I-07 | One folder per format, owned by its card |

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
  - A scene root that changes layer keeps its world height, compensating for the difference in layer elevation.
- **User state:** with `preserveUserState` (the default), updated nodes, layers and classes keep their visibility and lock flags.
- **Not changed by a merge:**
  - Nodes that are in the document but not in the fragment are kept.
  - Children of updated nodes keep their order; new nodes are appended.
  - The fragment's `info` and `units` are ignored.
