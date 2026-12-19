# F-02 handoff: notes for cards F-03 to F-07

These are from the agent that built the document model in `Packages/VisionStageCore` (commits `15cb1d9`, `e604d47`, `445d4c5`, merged into `phase0`). It has 60 tests.

## The model
- **`StageDocument`** (a value type; `Sendable`, `Equatable`, `Codable`) holds:
  - info and display units
  - design layers, in order
  - classes, including a built-in "None" class
  - tables for materials, meshes, record formats, hanging positions and GDTF fixture types
  - symbol definitions
  - a flat node table plus `sceneRootIDs`
- **`StageNode`** carries its ID, kind, transform, layer, class, visibility and lock flags, plus `attachmentPoint`, record fields and `foreignData`. Only the document's methods can change `parent` and `childIDs`.
- **`NodeKind`** has nine cases: group, symbolInstance, parametric, freeGeometry, fixture, lightSource, camera, annotation and focusPoint.
- **`FixtureData`** holds:
  - the GDTF reference and mode name (the mode lives on the fixture, not inside the patch)
  - `DMXPatch`, with one (break, universe, address) per DMX break; address 0 means not patched
  - fixture ID, unit number, focus point, hanging position, colour, gobo and multipatch
- **Editing API:**
  - `insert` throws if the ID already exists.
  - `removeNode` returns what `insertSubtree` needs to put the branch back.
  - `moveNode` returns the old parent and index.
  - `updateNode`, `setLayer`, and add/update/remove/restore for symbols.
- **Queries:** world transforms, effective visibility, layer, class and kind filters, and `validate()`.
- **`SampleDocuments.demoRig()`** builds a fixed sample document with fixed IDs.

## Conventions
- **Model space is metres, right-handed, Z up** (as in MVR, GDTF and CAD). Display units are for display only.
- Encoding is mostly synthesized, so adding a new non-optional field needs a migration.
- Enums encode with a `type` key, and tables encode as arrays sorted by ID, so the output is deterministic.
- Mesh vertices are single precision, so importers must recentre large meshes.

## Notes per card
- **F-03 (file format):**
  - Meshes currently encode inline; the writer must split them into `meshes/`.
  - The reader must call `validate()`.
  - 10,000 nodes produce 5.6 MB of JSON, which argues for compact transforms or a binary format.
- **F-04 (commands):**
  - Build undo on top of `removeNode`/`insertSubtree` and `moveNode`'s return values.
  - Deleting a node leaves dangling focus-point and multipatch references, and `validate()` reports them. The command decides whether to clear them, and undo must restore them.
- **F-05 (units):** `LengthUnit.metresPerUnit` exists. Parsing and formatting are up to F-05.
- **F-06 (catalog):** parametric objects and fixtures already have a `catalogProductID`.
- **F-07 (renderer):** rotate the scene root by −90° about X, so model (x, y, z) becomes RealityKit (x, z, −y). Meshes are a separate table: load each one once and instance it.

## Open items
- World transforms ignore `attachmentPoint`; that needs GDTF moving parts.
- MVR `MappingDefinition`, `Connections` and `Protocols` are kept only as opaque data.
- Sheets and viewports aren't modelled.
- Patch-conflict checks belong to Phase 4.

## Added after F-03 (the `.vstage` format, merged into `phase0`)
- **Layout:** a `.vstage` is a folder holding `manifest.json` (version, units, and a size and CRC for each file), a compact `document.json`, and binary meshes in `meshes/<UUID>.vsmesh`. `VStageFormat.swift` and `MeshBinary.swift` document it.
- **Reading:** the reader returns `problems` (validation issues and missing or corrupt files) alongside the document, and throws only on fatal errors.
- **Change detection:** the fixture `Tests/Fixtures/v1/demo-rig.vstage` is compared byte for byte. If a model change alters the saved JSON, that test fails, and that is the signal to bump the format version and add a migration. Never regenerate the existing fixture.
- **F-07/F-08:** `worldTransforms()` and `visibleSceneNodeIDs()` have no cycle guard. Check `problems` before rendering, or harden both functions.
- **F-08:**
  - Set `info.modifiedAt` before saving, because the writer doesn't stamp times.
  - Declare the UTType `com.weprods.visionstage.document` (extension `vstage`, conforming to `com.apple.package`), and map the document to a folder `FileWrapper`.
- **Importers:** speed up vertex packing in `MeshBinary` before importing large meshes.
- **F-06 added** the parametric types `barrier` and `mobileStage` in `Catalog/CatalogObjectType.swift`.

## Added after F-04 (commands and undo, merged into `phase0`)
- **`DocumentStore`** is a `@MainActor` class that conforms to `Observable`. It provides:
  - `apply(_:coalescingKey:)`, `undo()` and `redo()`
  - `endCoalescing()` and `cancelCoalescing()` (cancelling reverts a drag without leaving it redoable)
  - `isDirty`, `savePoint` and `markSaved(at:)`
  - `revision` and `lastEvent`
  - `addChangeObserver`, which reports each change with its origin: apply, undo, redo, cancel or replace.
- **`DocumentChange`** has `added`, `removed`, `changed` and `tables`.
- **F-07 (renderer):**
  - `changed` can include nodes that end up equal. Compare against the last rendered node to tell a transform-only change from a geometry change.
  - Descendants of a moved node aren't listed.
  - A change to `.layers` or `.classes` means re-checking visibility and elevation.
  - A node changed inside a symbol's content affects every instance of that symbol.
  - Origin `.replace` means rebuild everything.
- **F-08 (app):**
  - `DocumentGroup` needs an `UndoManager` bridge.
  - Use the gesture's ID as `coalescingKey`, call `endCoalescing()` when the drag ends and `cancelCoalescing()` when it's cancelled.
  - Don't read `store.document` in `body`, because that re-renders on every drag sample.
- **Adding fields:** a new `StageDocument` field must also be added to `DocumentTables`, `DocumentTablesEdit` and the tests' `referenceChange`.
- **`import Observation`** in the core module is accepted.

## Added after F-07 (the renderer package `VisionStageRender`, merged into `phase0` and linked into the app)
- **API:**
  - `DocumentRenderer(options:catalog:)`. Its `root` (rotated −90° about X) goes into the RealityView.
  - `attach(to: store)` builds the document and follows the store's changes.
  - Taps map back with `nodeID(for:)`. `setSelection(_:)` draws the outline and `setDisplayScale(_:)` regrows small hit boxes.
- **Fixture convention:** a hanging fixture's origin is its mounting point, with the body below and the beam along −Z. On the floor it needs a 180° rotation in its transform; the renderer doesn't guess from height. Followspots, hazers and SFX units stand on their origin.
- **Not handled yet:** outlines and hit boxes for groups; `isLocked`; textures; `attachmentPoint`; beams for fixtures inside symbols.
- **F-10 (performance):** every change rebuilds the beam mesh and recomputes world transforms, including each drag sample. Document meshes are built on the main thread. The signposts are `DocumentBuild` and `DocumentUpdate`, and `renderer.statistics` counts work.
- **Interchange (I-01):** the `VisionStageInterchange` README holds the notes for I-02, I-04, I-06 and I-08.

---

## F-08 (merged into phase0): the app runs on the core
- App edits a `StageDocument` via `DocumentStore`; `DocumentGroup` with UTType `com.weprods.visionstage.document` (`.vstage` package), declared in `VisionStage/Info.plist`.
- `VisionStage/Document/*.swift` hold UI-free logic (editor + undo bridge, overview totals, transforms, folder mapping). A macOS harness that compiles those files exists in the F-08 scratchpad; reuse the pattern for app-logic tests.
- `VisionStage/SpaceRig.swift` wraps `DocumentRenderer` (replaces SceneCache). The 3D space follows the active document; closes when its window closes.
- Demo rig: `SampleDocuments.festivalDemo()` in core. `CatalogProduct.makePlacedNode`.
- Catalog source moved to `Packages/VisionStageCore/Tools/CatalogGenerator/CatalogSource/`.
- Event venue/date/capacity stored in `foreignData["visionstage.event.*"]` (stopgap; needs a real field).
- Inspector axes are core axes: X left/right, Y depth, Z up. Montage = Suspendu / Posé only.
- Signposts: `SpaceOpen`, `ApplyScale` (app); `DocumentBuild`, `DocumentUpdate` (renderer).

## I-06 (merged into phase0): generic 3D import
- Core types in `VisionStageInterchange/Mesh/`: `ImportedScene`, `MeshSceneLoader`, `MeshLoaderSet`, `MeshSceneBuilder`, `MeshSceneImporter`.
- Package `Packages/VisionStageMeshImport` (linked into the app): Model I/O (USD*, OBJ, STL, PLY) always; GLTFKit2 (glTF/GLB) and Assimp (FBX, 3DS, DAE) only when `Vendor/*.xcframework` exist. Fill them with `scripts/fetch-gltfkit2.sh` and `scripts/build-assimp.sh`; then `touch Package.swift` (SwiftPM caches the manifest). `MeshImportLoaders.loaderSet` / `.all` lists what's compiled in.
- **TestFlight/archive builds must run both Vendor scripts first**, or glTF/FBX/3DS/DAE import is silently absent.
- MVR can load meshes via `MeshLoaderSet.loadScene(data:fileName:)` + `MeshSceneBuilder.geometryItems(...)`.
- `ImportFinisher` no longer flags nodes without a layer (merge assigns it).

## I-04 (merged into phase0): DXF import
- `VisionStageInterchange/DXF/DXFImporter.swift`; the app must `registry.register(DXFImporter())` (I-08 wires it).
- ASCII R12–R2018 and binary DXF. One node per entity, IDs from handles (`foreignData["dxf.handle"]`); named blocks → symbols; anonymous blocks/dimensions expanded inline; 3DFACEs batched per layer+colour. Settings `dxf.sourceKey`, `dxf.importPaperSpace`.
- Fixtures + ezdxf truth in `Tests/Fixtures/DXF` (`make_fixtures.py`). Perf: `DXF_PERF=1 swift test -c release --filter DXFPerformance`.
- **Known Core issue:** inserting into a symbol or under a node copies the whole child list → quadratic for huge blocks (150k lines in one block: 3.4 s). Fix in `StageDocument` after F-10 lands.
- `SIMD4<Double>.xyz` is now an internal helper in `DXF/DXFGeometry.swift`; don't redeclare it.

## I-03 (merged into phase0): MVR/GDTF export
- `MVRExporter` writes MVR 1.6; GLB writer in Interchange (reuse it for I-07 glTF export). See README "MVR export (I-03)".
- **App wiring still to do (after I-08):** copy `ImportResult.gdtfFiles` into `VStagePackage.gdtfFiles` on import; pass them back as `ExportOptions.gdtfFiles` on export. Without it every GDTF is reported lost on export.
- Re-importing an exported MVR into the source loses non-MVR parameters (decks/stairs → free geometry, truss params, placeholder GDTFs). The import UI should warn or offer per-kind skip.
- Catalog fixtures without GDTF get a generated placeholder GDTF (box + beam + one dimmer per break).
- Optional XSD check: `VISIONSTAGE_MVR_XSD=<mvr 1.6 xsd>`; determinism digests: `VISIONSTAGE_PRINT_DIGESTS=1`.

## I-08 (merged into phase0): Import / Export UI
- `VisionStage/ImportExport/`: `InterchangeSetup.swift` (`AppInterchange.registry` — register new importers/exporters here; DXF import and MVR export registered), pipelines, controller, views. Menu "Importer / Exporter", ⇧⌘I / ⇧⌘E.
- `AppLogicTests/` (repo root): Mac package compiling the app's ImportExport + Document files; `cd AppLogicTests && swift test`. Opt-in MVR sample: `VISIONSTAGE_MVR_SAMPLES=<folder>`. After changing Vendor binaries: delete `.build` and run with `--manifest-cache none`.
- Known gaps: OBJ `.mtl` / glTF `.bin` neighbours unreadable on iPad/Vision Pro (only the picked file is accessible); export shares one file (so write `.glb`, not `.gltf`+`.bin`).
- I-08b (running) wires GDTF bytes, re-import warnings, stored centring offset, French report text.

## I-05 (merged into phase0): DXF export
- `DXFExporter` (AC1027), registered in `AppInterchange`. Meshes as POLYFACE (`dxf.meshes=3dface` alt); classes in XDATA app ID `VISIONSTAGE` (`dxf.classLayers` for Layer-Class names); `dxf.unit` (mm default), `dxf.view=plan`, `dxf.xdata`.
- Products without geometry → `VS_<type>` blocks with attributes NAME, PRODUCT, MODEL, FIXTURE_ID, UNIT, PATCH, MODE.
- Audit: `Packages/VisionStageInterchange/Scripts/audit_dxf_export.py --run` (needs `pip install ezdxf`).
- Limits: no frozen layer state in the model; lights/cameras/focus points not exported; groups flattened.

## I-08b (merged into phase0)
- `StageEditor` holds original GDTF bytes (opened package + imports); save and MVR export use `gdtfFiles(for:)`. Held files only grow; undo drops them from the next save via unused fixture types.
- `ImportExport/ReimportImpact.swift`: re-import loss detection + per-kind "keep existing" skips.
- Centring offset stored in document `foreignData` keyed by option+format+file name; "Même décalage que l'import précédent".
- `ImportExport/ReportFrench.swift`: ~100 English report templates matched by exact wording → French. **If you change a report message's English wording in a package, update this file** (unmatched text falls back to English). Untranslated list in the I-08b report.
- `StageFileDocument` has testable steps: `makeSnapshot`, `wrapper(for:)`, `read(_:)`.

## F-09 (merged into phase0): iPad + native macOS
- One target, native SwiftUI macOS (no Catalyst). Deployment iOS/macOS 26.0, visionOS 26.2. Mac sandboxed with user-selected read-write.
- `VisionStage/Viewport/`: `StageWorkspaceView` (3D/Plan switch + inspector), `OrbitCamera`, `GestureComposer`, `PlanGeometry`. Mac: drag orbit, shift/option-drag or two-finger scroll pan, wheel/pinch zoom. iPad: 1-finger orbit, 2-finger pan, pinch zoom. No object dragging on Mac/iPad yet.
- `PlatformSupport.swift` (`.stageLeading`/`.stageTrailing` toolbar placements). visionOS code behind `#if os(visionOS)`.
- Scripts: `scripts/typecheck-app.sh [visionos|macos|ios|all]` (enforces MemberImportVisibility); `scripts/test-app-logic.sh` (48 checks); `scripts/render-viewport.sh` (offscreen render). Real Mac build: `xcodebuild build -scheme VisionStage -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO` succeeds.
- iOS device build stops in `realitytool` compiling unused `RealityKitContent` without the iOS runtime. Mac demo rig: File → "Nouveau depuis le rig de démo". AppIconFlat set is empty.

## I-07 (merged into phase0): GLB/glTF/USDZ/OBJ/STL export
- Writers in `VisionStageInterchange/Mesh/Export/` (pure Swift). Procedural product geometry from `VisionStageRender/Model/ProductGeometry.swift`. MeshImport depends on Render; `MeshExporters.register(in:catalog:)` — registered in `AppInterchange`.
- USDZ = hand-written USDA in an aligned zip, `metersPerUnit = 1`, Y up. glTF embeds data (one file). OBJ writes `.mtl` beside it — `ExportedFile.companions`; the export sheet shares all files and saves a folder.
- Validation: `Packages/VisionStageMeshImport/scripts/validate-exports.sh` (Khronos validator + `usdchecker --arkit`).
- AppLogicTests: after manifest/dependency changes, `rm -rf .build && swift test --manifest-cache none`.

## F-10 (merged into phase0): performance
- `docs/PERF.md` (tracked) has tables and device-measurement steps; raw data in `docs/perf/`.
- Stress generator (500/2,000/10,000; truss/fixture/mixed/mesh-heavy) and `VisionStageBench` executable.
- Edits are O(changed): single transform 0.01 ms at 10k objects. Renderer no longer holds a document copy; `DocumentRenderer.document` reads the attached store weakly (nil when driven by load/apply; use `isLoaded`).
- `RenderOptions.instancing` (off by default; 4–5× faster frames at 10k) — gaze highlight on instanced products unverified, needs device. `prepare(_:)` builds meshes off the main actor (app doesn't call it yet).
- Beams: instanced per colour via `MeshInstancesComponent`, no depth write. Risks: possible 22% frame regression with beams (unconfirmed); no fallback if MeshInstancesComponent misbehaves on visionOS.

## C1-01 (merged): TestFlight readiness
- Version 0.1.0 (1); `scripts/bump-build.sh`; `ITSAppUsesNonExemptEncryption = NO`; `PrivacyInfo.xcprivacy` (file timestamp 3B52.1, C617.1 for Assimp/GLTFKit2 fstat); bundled `Acknowledgements.md`; placeholder icons from `scripts/make-app-icons.swift`. RealityKitContent removed.
- `scripts/prepare-release.sh [--archive-mac] [--rebuild]` fetches/builds Vendor libs, **clears the global SwiftPM manifest cache** (`~/Library/Caches/org.swift.swiftpm/manifests`), runs all checks; `scripts/verify-archive.sh`. Owner guide: `RELEASE.md`.
- build-assimp.sh now builds a universal (arm64+x86_64) Mac slice — Release Mac archives need it.
- Not done: in-app About; launch title "Stage Vision" vs "VisionStage"; `-autoImmersive` still in release.

## P1-01 (merged): equipment list + fixture schedule CSV
- Core `Reports/`: `StageItems` (shared counting / flown-ground rules — `StageTotals` calls it), `EquipmentList`, `FixtureSchedule`. Interchange `CSV/`: exporters `equipment-csv`, `fixture-schedule-csv`, registered via `registry.registerReportExporters(catalog:)`.
- CSV: RFC 4180, CRLF, UTF-8 BOM, `.` decimals, formula-guard `'` prefix on text cells starting `= + - @`. Report notes not yet in French.

## L1-01 (merged): DMX patch core
- `Patch/PatchFootprints.swift`, `PatchReport.swift` (`doc.patchReport(footprints:)` → entries, coded issues `patch.*`, universe usage), `AutoPatch.swift` (pure plan), `Commands/PatchCommands.swift` (SetPatchAddress, SetPatches, Unpatch, AutoPatch, RenumberFixtures). Patch breaks 0-based, GDTF breaks 1-based — convert only via `PatchFootprints`.
- Catalog fixtures have no DMX footprint data → "unknown footprint" warnings; UI card must decide (channel table / prompt). Build an index rather than calling `issues(for:)` per row.

## P3-01 (merged): English UI + French translation
- English is the source language; `VisionStage/Localizable.xcstrings` (316 keys, 100 % fr, plurals) and `InfoPlist.xcstrings`. All UI strings English literals; non-view text via `String(localized:)`. Numbers follow the user's locale.
- `ReportText.localized(_:language:)` (in ReportFrench.swift): English package text as-is; French via the table.
- **Every new UI string needs a French entry**: run `python3 scripts/check-localization.py` (optionally `--stringsdata <build>`). British spelling (metres, centre, colour).
- Terminology: Flown / Ground-Supported, Mounting, Layer/Class/Scene, Universe/Address/Unpatch, Overview 1:50 / Tabletop Model 1:20 / Full Size 1:1.

## Run everything: `scripts/test-all.sh [--quick]`
Every package's tests + typecheck all platforms + app-logic checks + AppLogicTests + localization. Also run `check-localization.py --stringsdata <DerivedData>/Build/Intermediates.noindex` after a Mac xcodebuild: plain check-localization does NOT catch UI strings missing from the catalog (X1-01 shipped 41 missing).

## CORE-01 (merged): linear bulk inserts, validate, undo
- `IDTable.modify(_:_:)` public. Undo of 150k-line merge 85 s → 0.25 s. Remaining: nested-block cycle check is instances × block size; `DocumentBounds.sceneBounds` slow for nested blocks; mass delete from front O(n) per node.

## D5-01 (merged): snap fixtures to truss
- Core `Snapping/TrussSection.swift` + snap search + reparent-at-drag-end command; Render takes truss profiles from Core. App `NodeDrag` (UI-free). Capture 3 cm / release 6 cm real-world; 0.25 m grid. Mac/iPad: drag starting on selected object moves it.

## CONTENT-01 (merged): English demo + catalog, About, polish
- Demo rig English by default; `festivalDemo(language: .french)` gives French names, same IDs. SR = jardin, SL = cour; PA uses house Left/Right.
- Catalog data English-only; IDs frozen in `Tests/Fixtures/catalog-ids-v1.txt`. Families/"Generic" still shown in French via app table.
- `CommandNames` table localizes Core command action names. About: Mac standard panel; visionOS/iPad `.aboutButton()`. `-autoImmersive` only in DEBUG.

## L1-02 (merged): DMX patch sheet
- `VisionStage/Patch/`; ⇧⌘P (Mac File › Print/Page Setup removed for the shortcut). Channel counts per product in `foreignData["visionstage.patch.channels.<productID>"]`. Index built off main thread, debounced.

## X1-01 (merged): photoreal render on Mac
- Package `VisionStageRenderJob` (scene → GLB + scene.json → user-installed Blender/Cycles as a separate process). Mac-only File › Render… ⌥⌘R. `docs/RENDER.md`. Licence: Blender never bundled; driver script GPL-2.0+ (needs legal look). Sandbox: launching /Applications/Blender.app works; App Store review risk; bookmark entitlement missing for non-/Applications Blender. First render ~3 min (kernel compile).

## D1-01 (merged): parametric stage deck
- Core deck parameters: size tiled from standard platforms (2×1, 2×0.5, 1×1, 1×0.5, 8'×4', 8'×2', 4'×4'), level/raked/per-corner height, legs, top material, skirts/handrails by edge, stair points; derived pieces/legs/area/weight/load note; "Edit Deck" command (coalesces). No .vstage version bump. Old decks convert via "Make Parametric Deck".
- Renderer rebuilds only the edited deck; separate hit boxes for top / legs+skirt / rails.
- Exports: DXF outlines/faces, MVR/glTF/USDZ real geometry, CSV "Deck platform"/"Deck leg" rows.
- Gaps: MVR doesn't carry deck parameters (re-import = geometry); CSV text English-only; plan view shows deck as one object; legs not shared between platforms.

## D2-01 (merged): 2D drafting + plan/elevation views
- Core: curve geometry, Top/Front/Side projections, plan display list, picking/snapping, linear dimensions attached to curve points (follow edits; fall back to stored points if the curve is deleted). Line weights (DXF 370).
- App: Metal `DraftingPlanView` replaces `StagePlanView` (Mac/iPad). Tools: select/move/delete, line, polyline, rect, circle, arc, text, dimension; ortho (O); typed `len`, `len<angle`, `dx;dy`. Elevations select/move only.
- `ViewportObjects`: `planFootprints()` → `objectCorners()`; `plan` is `[PlanProjection: PlanViewTransform]`.
- Gaps: 3D rig builds one entity per curve node (150k-line DXF may stall); plan rebuild ~0.28 s per edit at 150k; single selection; outlines are bbox hulls.
- Translation-merge helper: three-way merge of Localizable.xcstrings via `git show :1/:2/:3` JSON union (conflicts in xcstrings are always mechanical).

## L2-01 (merged): live sACN / Art-Net input
- Package `VisionStageDMX`: sACN (unicast + multicast for patched universes), Art-Net 6454 with ArtPollReply; priority then HTP merge; source timeouts 2.5 s / 10 s; GDTF channel reader (Dimmer, Pan/Tilt 8/16-bit, RGB, CMY, colour wheel, Zoom, Shutter). Test sender `dmx-send`.
- Renderer applies live state over designed beams (beam rotates; no head/yoke). Live values never enter the document.
- App: Live Input panel ⇧⌘L; one document receives at a time. E2E: `scripts/live-input-e2e.sh <dir>` (GPU; not in test-all).
- Multicast entitlement file `Signing/VisionStage-Multicast.entitlements` is OFF; after Apple grants H10 set `VS_MULTICAST_ENTITLEMENTS = Signing/VisionStage-Multicast.entitlements`. ArtPollReply manufacturer code placeholder 0x00FF.

## L3-01 (merged): looks + cue list
- Core: looks (sparse per-fixture states), cues (look ref, fade, delay, follow), OKLab colour fades, playback engine with injected clock; stored in optional document field `lighting` (absent when empty; no format bump — older builds drop looks on re-save).
- Precedence: live DMX > programmer > playback > designed. The app's output hub is the only writer of fixture states to 3D views (LiveInputController and SpaceRig go through it).
- `CuePlaybackController.for(editor)` → `playCue(_:)`, `go()`, `back()`, `release()` (for presentation mode). Panel ⇧⌘K; GO ⌘↩; Back ⇧⌘↩.

## P3-02 (merged): client presentation mode
- Core `presentation` document field (table bit 20): Views (eye, target, scale, layer/class visibility, options) and Options (show/hide overrides, grouped alternatives). Renderer overlay applies visibility without editing the document; `DocumentRenderer.isLocallyVisible` is an INSTANCE method now. Beam strength setting.
- App: Present ⌥⌘P; Views & Options sheet; Mac/iPad full-screen with arrows/PageUp/Down/Space/Home/End, D dark venue, 1–9 options, Esc exit; Vision Pro remote window + tween/fade, `.ultraDark` surroundings in mixed immersion. Editing lock refuses every edit/drag/undo while presenting.
- `StageSpaceControls(session:)`; `SpaceRig.beginDrag` checks the lock.

## D4-01 (merged): extrude + booleans
- Geometry nodes may carry an optional `solid` recipe (extrusion / boolean with operands); node keeps the computed mesh so renderer/exporters/format unchanged.
- Package `VisionStageGeometry` with Manifold 4.0.0 vendored as source (Apache-2.0; svd.h MIT, disjoint_sets.h zlib — in Acknowledgements). Modelling menu: Extrude ⌥⌘E, Union/Subtract/Intersect (two-step pick), Replace Profile, Back to Profile, Release Operands, Flatten. Perf: `GEOMETRY_PERF=1`.

## PERF-02 (merged): big drawings + MVR parameters
- 3D: plain curve nodes merged into chunked meshes (≤4,096 segments/chunk); CPU picking (`rig.nodeID(for:at:)`). 150k-line DXF import→first frame 28.5 s → 2.4 s; 44 entities.
- Plan display list updated in place (≤2,000 nodes per edit; layer/class/symbol edits rebuild in background).
- MVR: VisionStage parametric parameters stored in `<UserData>` and restored on import when geometry still matches; ReimportImpact no longer warns for them.
- Unverified: presentation option overlay toggling on batched curve chunks; visionOS taps on chunks.

## D3-01 (merged): sheets + PDF plots
- Core optional `sheets` field (table bit 24; `DocumentTablesEdit(..., sheets:)`): paper sizes, shared title block (logo ≤512 KB, falls back to event info), viewports (top/front/side, scale, crop, layer/class overrides, line-weight scale, scale bar, north arrow, or equipment table).
- PDF exporter "PDF Sheets" (vector, real text, true scale in points); no sheets → automatic A3 top plan. Sample: `Packages/VisionStageMeshImport/Tests/Outputs/festival-demo-sheets.pdf` (`VISIONSTAGE_WRITE_SHEET_SAMPLE=1 swift test --filter SheetSample`).
- App: Sheets editor (File › Sheets…); Mac File › Print ⌘P (`SheetsCommands`), `ENABLE_RESOURCE_ACCESS_PRINTING`. Editor page redraws on main thread per drag (slow with huge DXFs).

## P1-02 (merged): rigging loads + power (ESTIMATES)
- Core `Production/BeamStatics.swift` (three-moment continuous beam + cut-at-points envelope), `RiggingAnalysis.swift`, `PowerPlan.swift`; disclaimers `ProductionEstimate.rigging/power` (+French). All values in `foreignData` (no format change).
- Exporters `rigging-csv`, `power-csv` (whole document always; disclaimer first row). App: Rigging & Power panel, 3D load markers.
- Gaps: (hoist snapping + rigged demo fixed by DEMO-02) only 8 catalog hoists have WLL; no truss load tables; no 3-phase devices.

## D1-02 (merged): LED walls + line arrays
- Parametric LED wall (cabinets, curve, flown/ground, content image/video stored in package resources while used) and line array (box, frame, splays, trim, site angle, coverage preview labelled approximate). Weights/power via `StageItems`. "LED pixel map (PNG)" exporter. Library sheets + inspector; "Make LED Wall"/"Make Line Array" converts old objects.
- `NumberField` (LEDWall/LEDWallViews.swift) is internal and shared — don't declare another; Sheets uses `SheetNumberField`.

## DEMO-02 (merged): showcase demo + hoist snapping
- "New from Demo Rig" opens `SampleDocuments.showcaseDemo(language:)` / `showcaseDemoPackage` (stable IDs): flown 3-truss grid with 8 hoists (all green), 18 snapped+patched movers (U1, no errors), parametric deck, LED wall with bundled test pattern (`scripts/make-led-test-pattern.py`), 2 K2 arrays, 3 looks / 4 cues, 3 views + LED/projection option, sheet A-101, 11 auto-assigned 400 V circuits. `festivalDemo()` still exists (tests) but isn't offered in the UI.
- Hoists/rigging points snap on top of truss spans (D5-01 code) and reparent in one undo step.
- `scripts/render-viewport.sh` repaired; its plan picture is a simplified outline drawing.

## FIX-C (REVIEW-01 app seams) — merged
- Batched curves refresh on presentation overrides and after parent visibility changes (CurveBatchOverrideTests).
- SheetsModel keeps a pending full rebuild across sheet-only edits; viewport drag draws from a live sheet set.
- LED content: 500 MB cap, background read. Follow-up: resources still held in memory and re-hashed per save (needs file-reference resources in Core writer).
- ContentView window content `.id(ObjectIdentifier(document))`; undo manager re-attached on swap; levelsOfUndo = store undoLimit.
- Import re-plans at Apply if the store revision changed (ImportReviewStalenessTests).
- Saves during a drag write pre-drag state; snapshot reads a lock-protected copy (main.sync remains only for never-shown documents).
- Print targets the sheets model's own window.
- Manual device checks: Revert/iCloud swap (edit, ⌘Z, sheets/patch/import on new doc), Print from non-front window, big LED file on iPad/visionOS, sheet drag smoothness.

## FIX-B (REVIEW-01 MVR/glTF/GDTF) — merged
- GDTF keys stay raw spec in memory; stored as `<safe>~<crc32>.gdtf`, mapped back on read. Writer skips bad resource names into `VStageFileContents.skippedResources` instead of throwing (poisoned docs save again).
- MVR: iterative group/symdef walks (cap 32 group levels, flattened+reported), Double size math, MVRNumber writes "0" for non-finite, DMX universe ≤ 63,999 with saturating `absolute`.
- glTF: `GLTFPreflight` validates buffers/views/accessors/sparse; meshopt refused as unsupported. Assimp: COLLADA preflight (nan in <p> loop), 256 MB cap, watchdog thread (after 2 stuck imports Assimp is refused until restart).
- MeshSceneBuilder drops non-finite triangles/transforms with report lines.
- Opt-in fuzz: `VISIONSTAGE_FUZZ_MVR=<s> swift test --filter MVRFuzz` (Interchange), `VISIONSTAGE_FUZZ_MESH=<s> swift test --filter MeshFuzz` (MeshImport). 0 findings across ~425k cases.
- Follow-ups: French for ~20 new report/error messages (ReportFrench.swift); UI notice when skippedResources non-empty; patch UI universe cap; MeshSceneBuilder recursion on deep USDA/FBX; slow corrupt .usdc in Model I/O.

## FIX-A (REVIEW-01 DXF/geometry) — merged
- Tessellators (CurveGeometry, RenderResources): angles reduced, non-finite → full circle, step/tolerance validated, segment caps (65,536 plan / 4,096 render). Plan grid falls back on non-finite extent.
- VStageReader sanitizer repairs bad transforms/curves/annotations/params/elevations, reports `.repaired(...)`; nesting > 256 flattened keeping world placement.
- DXF: non-finite/huge values dropped as lost; number text nan/inf/1e400 counted in a warning; Int32 clamp; counts bounded; checked m*n; ELLIPSE span reduced; expansion budget 2M created / 20M drawn (setting `dxf.expansionLimit` can only lower it).
- Validation recursion → loop; PatchReport saturating; CoordinateConversion unusable unit → default + warning.
- Opt-in fuzz `VISIONSTAGE_DXF_FUZZ=<n>`; slow fuzz-found fixtures behind `VISIONSTAGE_DXF_SLOW`. 360k iterations, 0 findings.
- Follow-ups: French for 8 new report strings; big imports at 2M budget ≈ 15 s release (consider lower default); plan symbol walk still recursive; parametric counts up to 1e6 slow.
