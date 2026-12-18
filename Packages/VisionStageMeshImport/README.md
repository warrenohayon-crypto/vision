# VisionStageMeshImport

Mesh loaders for generic 3D import (card I-06). The package sits on top of `VisionStageInterchange`, following R-03's recommended stack:

| Loader | Formats | Library |
|---|---|---|
| `ModelIOSceneLoader` | USD, USDA, USDC, USDZ, OBJ, STL, PLY | Apple Model I/O (system framework) |
| `GLTFSceneLoader` | glTF, GLB | GLTFKit2 0.5.15 (MIT), using its `GLTFAsset` data model |
| `AssimpSceneLoader` | FBX, 3DS, COLLADA (DAE) | Assimp 6.0.6 (BSD-3), trimmed to these three importers |

Each loader turns a file, or bytes in memory, into an `ImportedScene`. That scene holds a node tree, meshes and materials, still in the file's own units and axes. Everything after that step is pure Swift and lives in the interchange package (`Sources/VisionStageInterchange/Mesh/`):

- `MeshSceneBuilder` resolves the unit and up-axis, builds the fragment, assigns deterministic IDs and converts it once.
- `MeshSceneImporter` wraps a loader as an `Importer`.
- `MeshLoaderSet` gives the MVR importer the embedded GLB and 3DS files as data.

## Export (I-07)

The package also registers the generic 3D exporters, because they need the renderer's procedural product models (`VisionStageRender`) and this is the one package that already sees both the interchange package and the app:

- `MeshImportLoaders.register(in:)` also calls `MeshExporters.register(in:)`: GLB, glTF, USDZ, OBJ and STL.
- `RenderedProductGeometry` adapts `ProductGeometry` (in `VisionStageRender`) to the interchange `ProceduralGeometrySource`. It builds the same truss, decks, roofs and fixtures as the 3D view, without beams or effects, as plain arrays. RealityKit is linked through the renderer but no RealityKit object is created, so exports run off the main actor.
- The writers themselves are pure Swift in `VisionStageInterchange/Mesh/Export` (see that README).
- Tests: `MeshExportTests` round-trips an off-centre, asymmetric probe through the Model I/O loaders (OBJ, STL, USDZ), the interchange glTF reader (GLB) and RealityKit (`Entity(contentsOf:)` for USDZ, an independent check of `metersPerUnit` and `upAxis`), and checks signed volume, so mirroring or inside-out faces fail.
- `scripts/validate-exports.sh` runs the Khronos glTF validator and `usdchecker --arkit --strict` on exports of the demo documents.

## Setup

The two binaries are **not committed**. They go into the git-ignored `Vendor/` folder:

```
Packages/VisionStageMeshImport/scripts/fetch-gltfkit2.sh   # downloads GLTFKit2 0.5.15 and checks its sha256 (seconds)
Packages/VisionStageMeshImport/scripts/build-assimp.sh     # downloads Assimp v6.0.6, checks its sha256 and builds 5 slices (~2 min)
cd Packages/VisionStageMeshImport && swift build && swift test
```

- `build-assimp.sh` needs `cmake` and `ninja` on `PATH`: run `python3 -m venv v && v/bin/pip install cmake ninja`, then add `v/bin` to `PATH`.
- Each binary is optional. `Package.swift` includes GLTFKit2 or Assimp only if its XCFramework is in `Vendor/`, and defines `VS_HAS_GLTFKIT2` or `VS_HAS_ASSIMP` to match. Without them the package still builds, with Model I/O only, and the tests for the missing loaders are skipped. `MeshImportLoaders.all`, `.hasGLTF` and `.hasAssimp` report what was compiled in.
- **After you add or remove `Vendor/`, run `touch Package.swift` (or `rm -rf .build`).** SwiftPM caches the manifest result and doesn't notice the folder change: a build that started without `Vendor/` keeps skipping the GLTF and Assimp tests until the manifest is re-evaluated. Xcode works the same way; use File › Packages › Reset Package Caches.
- `scripts/typecheck-app.sh` at the repo root type-checks this module for the visionOS simulator, with or without `Vendor/`.
- **Why scripts instead of a `url:` binary target for GLTFKit2:** SwiftPM's own download hung in our build environment, while `curl` worked. The script pins the same URL and checksum as GLTFKit2's own manifest, so the result is identical and reproducible.
- **Why the Assimp binary isn't committed:** its five slices take 35 MB, in static libraries of 3.9 MB per macOS and visionOS slice and 9 MB per iOS slice. The build starts from a checksum-verified source tarball, so it is reproducible. The output bytes are not checked against a hash, because static libraries embed build paths.

## App use (not wired yet; I-08)

```swift
var registry = FormatRegistry()
MeshImportLoaders.register(in: &registry)                  // one MeshSceneImporter per loader
let result = try await registry.importFile(at: url, options: options)
let mvrLoaders = MeshImportLoaders.loaderSet               // hand to the MVR importer for embedded GLB/3DS
```

Before the app can do this, the package has to be linked to the app (`scripts/link-local-package.py VisionStageMeshImport`, human checklist H6), and the build has to run the two scripts first (or a CI step has to).

## Units and axes per format

All of these can be overridden with `ImportOptions.unitOverride`, `upAxisOverride` and `additionalScale`. The report records each choice as *file*, *override* or *assumed*; for *assumed*, it also adds a warning.

| Format | Unit | Up | Source of the value |
|---|---|---|---|
| USD/USDA/USDC/USDZ | `metersPerUnit` | `upAxis` | Read from the root layer by `USDLayerMetadata`: text, binary crate (LZ4 and integer-coded field table), or the first layer in a USDZ. When unauthored, USD's own default applies: cm (assumed, with a warning). **Model I/O applies neither the unit nor the axis.** That was R-03's cm-USD 100× bug. |
| OBJ, PLY | — | — | Assumed: metres, Y up. |
| STL | — | — | Assumed: millimetres, Z up (the CAD and 3D-printing convention). |
| glTF/GLB | m | Y | Fixed by the spec. |
| FBX | `UnitScaleFactor` (cm per unit) | `UpAxis`/`UpAxisSign` | Read from the metadata. Assimp 6.0.6 would apply both itself (`correctRootTransform`); we turn that off (`AI_CONFIG_IMPORT_FBX_IGNORE_UP_DIRECTION`), so overrides mean the file's unit. |
| COLLADA | `<unit meter>` | `<up_axis>` | Read from `<asset>`. Assimp's own handling is turned off (`IMPORT_COLLADA_IGNORE_UNIT_SIZE` and `…_UP_DIRECTION`). |
| 3DS | — | — | Assumed: millimetres, Z up, as inside MVR (`SourceSpace.threeDSInMVR`). **Assimp 6.0.6 rotates 3DS to Y-up at the root** (R-03 missed this, because its 3DS file came from Assimp's own exporter). The loader undoes that rotation. |

## Tests and fixtures

`Tests/VisionStageMeshImportTests/Fixtures/` contains 17 small files (88 KB), all produced by `scripts/make-fixtures.py`. They are our own work with no third-party assets:

- Each file holds the same scene: two 1 m cubes on the floor, 3 × 1 × 1 m in all, written in a different format, unit and axis.
- The tests check, for every format: the size and orientation, the unit and axis decision and where it came from, the hierarchy, the materials, re-import idempotence (an equal fragment, and `plan.isNoOp` after merging) and loading from bytes.
- The FBX and 3DS files are written by an untrimmed Assimp command-line tool, taken from Assimp's exporters (`ASSIMP_CLI=…`). `cubes_m_zup.fbx` is that tool's ASCII output with its global settings edited to metres and Z up.
- The USDC files are written by OpenUSD's Python module (`pip install usd-core`).
- Regenerating the files gives the same geometry. The binary FBX and USDC files embed a time stamp or path, so their bytes change.

## Known gaps

- **Not converted:** textures (only their names are kept, reported as approximated), vertex colours (averaged into the base colour), animation, skinning, morph targets, cameras, lights, points and lines, and glTF GPU instancing. Every one of these is reported.
- **Model I/O** merges an OBJ's objects into one mesh, with one part per material, so OBJ groups do not become nodes. STL is loaded unwelded. Point-cloud PLY files are rejected.
- **Nothing has run on visionOS or iOS yet.** Everything there is type-check only: R-03 already flagged that `MDLAsset.canImportFileExtension` is unverified on visionOS.
- **Untrusted files:** Assimp and GLTFKit2 parse them in process. R-03 §8 recommends fuzzing and running imports off the main actor.
