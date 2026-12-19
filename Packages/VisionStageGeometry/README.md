# VisionStageGeometry (D4-01)

Free-form modeling: extrude closed 2D profiles into solids, and booleans (union, subtract,
intersect) between solids, with the [Manifold](https://github.com/elalish/manifold) kernel that
R-04 recommended (`docs/research/R-04.md`).

## Model

The recipe lives in VisionStageCore (`Modeling/SolidDefinition.swift`): a solid node is a
`.geometry` node whose `FreeGeometry.solid` holds a `SolidDefinition` (`.extrusion` or `.boolean`
with operands) and whose `items` hold one mesh item with the evaluated result. Renderers, the plan
view and every exporter (glTF, USDZ, OBJ, STL, DXF, MVR) see a normal mesh and need no changes.
The field is optional, so documents without solids encode exactly as before (no format bump).

This package evaluates recipes and builds the commands (`SolidModeling`):

| Command | What it does |
|---|---|
| `extrude(_:height:topScale:…)` | Converts the curve node **in place** (same ID, layer, class, placement): the profile moves into the recipe. Curves of further coplanar nodes join the profile (holes) and those nodes are deleted. |
| `setSolid` / `editExtrusion(_:operandPath:…)` | New recipe → new mesh (new `MeshID`); the replaced mesh is removed unless shared. `SetSolidCommand` coalesces, so a height drag is one undo step. `operandPath` edits an extrusion inside a boolean. |
| `replaceProfile(of:with:)` | Takes another node's closed curves as the profile (that node is deleted). |
| `boolean(_:_:…)` | New solid node where the first operand was; the operands are removed from the scene and kept in its recipe (transform relative to the first operand, name, layer, class, source node ID). Operands: extrusions, booleans, or plain closed meshes (kept by `MeshReference`). |
| `releaseOperands` | Puts a boolean's operands back as nodes (original IDs when free). |
| `flatten` | Keeps the mesh, drops the recipe (and operand meshes no one else uses). |
| `backToProfile` | Turns an extrusion into its curves again. |

All functions are pure: run big booleans off the main thread, then apply on the main thread.

## Tessellation

`ExtrusionMesher`: profile loops from `CurveMath.closedLoops`; holes by nesting depth (any
winding, islands in holes allowed); crossing loops are rejected (Manifold checks topology only,
R-04 rule 3). Taper = top scale about each piece's area centroid (exact frustum volume
`hA(1+s+s²)/3`). Caps triangulated by Manifold's triangulator. Smooth wall normals where the
profile turns < 30°, split otherwise; UVs in metres (along the loop × height on walls, x × y on
caps). Welded by position the result is closed and manifold (tests check V − E + F).

Booleans: each operand goes to Manifold as `MeshGL64` with 8 properties (position, normal, UV),
merge vectors from exact position welding and the "has normals" run flag, so normals and UVs are
interpolated through the boolean and cut faces keep outward normals. Operand transforms are
applied in Swift (mirrors flip the winding).

## Manifold vendoring

- `Sources/CManifold/manifold/`: Manifold **v4.0.0** (tag `v4.0.0`, commit
  `2800e3b453e4c16b4c28530d8cdaa6451d423369`): `src/`, `include/`, `bindings/c/` and `LICENSE`,
  unmodified. Added: `bindings/c/include/module.modulemap` (module `CManifold`) and
  `generated/manifold/version.h` (Manifold's CMake generates it).
- `Sources/CManifold/wrappers/`: one translation unit per Manifold `.cpp` that sets
  `#pragma clang fp contract(off)` (Manifold's CMake uses `-ffp-contract=off`) and silences
  warnings, then includes the file. This avoids `unsafeFlags`, which SwiftPM refuses in package
  dependencies, so the app and other packages can depend on this one.
- Serial build (`MANIFOLD_PAR=-1`, no TBB), `MANIFOLD_NO_IOSTREAM`. Source only, no binaries:
  builds for macOS, iOS and visionOS (device and simulator) from the same sources (~11 s clean).
- Licence: Apache-2.0; `src/svd.h` is MIT and `src/disjoint_sets.h` zlib. All three notices are in
  the app's `VisionStage/Acknowledgements.md`.
- Upgrading: replace the four folders from the new tag, update `version.h`, regenerate the
  wrappers (one per `src/*.cpp` and `bindings/c/*.cpp`), update this file and the acknowledgements.

## Tests

`swift test` (29 tests, ~2 s; the debug boolean perf case takes ~1.3 s). Timings with limits:

    GEOMETRY_PERF=1 swift test -c release --filter Performance

M4, release: extrude a 1,000 + 200-vertex profile (with a hole) 1.3 ms; subtract two
10,000-triangle solids (tessellation + boolean + mesh out) 33 ms.
