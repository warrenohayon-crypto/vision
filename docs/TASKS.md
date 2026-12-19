# VisionStage: tasks for agents

These cards break down [PLAN.md](PLAN.md) (version 2: VisionStage as a complete stage-design suite). To hand one to an agent, paste the **agent brief** below followed by the card.

- **Research spikes (R)** can start today, in parallel with everything else. They produce a short report and a prototype, not app changes.
- **Phase 0 (P0)** fixes the current prototype for the first headset test.
- **Phase 1 (F, foundation)** and **Phase 2 (I, interchange)** are full cards.
- **Phases 3–6** are epics with their first cards; split them further when the foundation exists.

## Agent brief (paste this before every card)

> You are working on VisionStage, a visionOS 26 app (SwiftUI + RealityKit) in `/Users/eliranelisha/Vision`. Sources are in `VisionStage/`. The Xcode project uses synchronized folders, so new `.swift` files placed in `VisionStage/` join the app target automatically; do not edit `project.pbxproj` unless the card says so. Swift settings: Swift 5 mode, default actor isolation MainActor, approachable concurrency.
>
> Read `docs/PLAN.md` for context. Do only your card. Touch only the files the card lists. If you must change another file, keep the change minimal and say so in your report. Do not commit unless told to.
>
> **Verify** with `scripts/typecheck-app.sh` from the repo root (or your worktree root). It must print nothing and exit 0. It type-checks the app together with the local packages (`VisionStageCore`, plus `VisionStageInterchange` and `VisionStageRender` once they exist) for the visionOS simulator.
>
> This proves compilation only. It does not check the plist, the project file, or runtime behaviour. If the visionOS simulator platform is installed (`xcrun simctl list runtimes | grep -i vision`), also build with `xcodebuild -project VisionStage.xcodeproj -scheme VisionStage -sdk xrsimulator build` and run it. Otherwise list what still needs a simulator or device check.
>
> **Report:** what you changed (files), how you verified it, what you could not verify, and anything you noticed outside your card.

## Human checklist (no agent can do these)

| ID | Task | How |
|---|---|---|
| H1 | Install the visionOS platform in Xcode. Without it, `xcodebuild` finds no destination; this blocks simulator runs and device installs. | Xcode → Settings → Components → visionOS 26.x (and the simulator). |
| H2 | Choose a signing team. `DEVELOPMENT_TEAM` is empty. | Xcode → target VisionStage → Signing & Capabilities → Team. Any Apple ID works for a 7-day install; TestFlight needs a paid team. Check that `WeProds.VisionStage` registers; change it only if it doesn't. |
| H3 | Check the headset's OS. The app requires visionOS 26.2 or newer. | Headset: Settings → General → About. If it's older, have an agent lower `XROS_DEPLOYMENT_TARGET`. |
| H4 | Prepare the headset. | Turn on Settings → Privacy & Security → Developer Mode, then pair in Xcode → Window → Devices and Simulators. |
| H5 | Collect real test files: 3–5 real Vectorworks projects, as `.vwx` plus MVR, DWG/DXF, IFC and FBX exports, and WYSIWYG files with their MVR and DWG exports if WYSIWYG can produce them. | Put them in a private folder outside git (customer data). The importers are built and tested against these. |
| H6 | ~~Link the core package to the app~~: **done** by `scripts/link-local-package.py <Folder>`; VisionStageCore was linked on 19 Dec. Run the same script for `VisionStageRender` and `VisionStageInterchange` when they are merged. | Xcode → project → VisionStage target → General → Frameworks → add the local package `Packages/VisionStageCore`. Agents should not hand-edit the project file for this. |
| H7 | Add the Mac and iPad destinations (after F-01). | Xcode → VisionStage target → General → Supported Destinations → add Mac (Designed for… or native macOS) and iPad, as decided in F-09. |
| H8 | Business decisions: ODA membership for DWG (see R-02); licence review for any LGPL or GPL dependency before it is adopted. | Owner and legal. |
| H9 | ~~Ask CAST about MVR in WYSIWYG~~: no longer needed. R-09 confirmed MVR import, merge and export. | — |
| H10 | Request Apple's multicast networking entitlement (`com.apple.developer.networking.multicast`) once a paid developer account exists. It is needed for sACN on Vision Pro and iPad (R-07). | Apple Developer → Account → request the entitlement. |
| H11 | Ask the Open Design Alliance whether the Drawings SDK supports visionOS. Do this before paying for a membership (R-02). | Contact ODA sales. |

## Lanes and file ownership

Agents working in parallel conflict when they edit the same file. Run cards in the same lane **one at a time**; cards in different lanes can run in parallel. Use a separate git worktree or branch per agent and merge each wave before starting the next.

| Lane | Owns |
|---|---|
| **A: app and window** | `VisionStageApp.swift`, `Info.plist`, the toolbar in `ContentView.swift` |
| **B: 3D scene** | `StageImmersiveView.swift` and the files card P0-01 splits out of it |
| **C: data and panel** | `StageModels.swift`, `StageViewModel.swift`, `ContentView.swift` (except the toolbar), `LibraryBrowserView.swift` |
| **D: geometry** | `ProductModelFactory.swift` |
| **E: catalog** | `ProductLibrary.swift`, `LibraryModels.swift` |
| **Core** (from Phase 1) | `Packages/VisionStageCore/`: the document model, file format, commands and geometry. It is platform-neutral and has **no** RealityKit or SwiftUI imports, so agents can build and test it on the Mac with `swift test`. |
| **Interchange** (from Phase 2) | `Packages/VisionStageInterchange/`: one folder per format. Each importer is its own card, so importers can run in parallel. |
| **Render** (from Phase 1) | `VisionStage/Render/`: turns the core document into RealityKit entities. |

**Verifying core and interchange cards:** run `cd /Users/eliranelisha/Vision/Packages/VisionStageCore && swift build && swift test` (and the same in `VisionStageInterchange`). These are real tests that run, unlike the app's type-check.

---

# Phase 0: first headset test

**Waves.** Cards in a wave can run in parallel. Start a wave only after the previous one is merged.

| Wave | Cards |
|---|---|
| 1 | P0-01 (B), P0-02 (A), P0-03 (C), P0-04 (E) |
| 2 | P0-05 (C, touches one line in B), P0-06 (B), P0-07 (C overview), P0-08 (B floor). P0-05 and P0-07 both edit `ContentView.swift`, but in different views, so expect at most a small merge. |
| 3 | P0-09 → P0-10 → P0-11, one at a time (they share `SceneCache.swift` and `StageEntityBuilder.swift`) |
| 4 | P0-12 (B), P0-13 (docs) → human device session |

---

### P0-01: Split the 3D scene file (refactor, no behaviour change)
- **Lane:** B · **Depends on:** nothing · **Size:** S
- **Files:** `VisionStage/StageImmersiveView.swift` → new `SceneCache.swift`, `StageEntityBuilder.swift`, `FloorGrid.swift` in `VisionStage/`
- **Why:** most Phase 0 cards edit this 179-line file. Splitting it first lets those cards run with fewer merge conflicts.
- **Do:**
  - Move `SceneCache` to `SceneCache.swift`.
  - Move `StageEntityBuilder` to `StageEntityBuilder.swift`.
  - Move `makeFloor()` into a `FloorGrid` enum with `static func make() -> Entity` in `FloorGrid.swift`.
  - Keep `StageImmersiveView` (the view and its gestures) in `StageImmersiveView.swift`.
- **Done when:** behaviour is unchanged, the type-check passes, and the diff contains only moves plus the call to `FloorGrid.make()`.
- **Don't:** change any logic.

### P0-02: App configuration fixes
- **Lane:** A · **Depends on:** nothing · **Size:** S
- **Files:** `VisionStage/Info.plist`, `VisionStage/VisionStageApp.swift`, `VisionStage/ContentView.swift` (only `toolbarContent`)
- **Confirmed problems:**
  1. `Info.plist` sets `UISceneInitialImmersionStyle` to `UIImmersionStyleFull`, but the scene allows only `.mixed` (`.immersionStyle(selection: .constant(.mixed), in: .mixed)`).
  2. `.windowStyle(.plain)` removes the glass background from the control window.
  3. The open/close 3D button starts a `Task` on every tap with no guard. A double tap can open twice or close mid-open, and the `.error` and `.userCancelled` results are ignored.
- **Do:**
  1. Set the plist value to `UIImmersionStyleMixed`.
  2. Use `.windowStyle(.automatic)`.
  3. Add an `isTogglingImmersive` state: disable the button while a request is in flight, handle `.opened`, `.userCancelled` and `.error`, and show a short alert on error.
- **Done when:** the type-check passes; the plist is valid (`plutil -lint VisionStage/Info.plist`); the button can't start a second request while one is in flight.
- **Needs a device check:** rapid taps, closing with the Digital Crown, then reopening.

### P0-03: Stable keys for enums (needed before any saving)
- **Lane:** C · **Depends on:** nothing · **Size:** M
- **Files:** `VisionStage/StageModels.swift`, `VisionStage/LibraryModels.swift` (`LibraryCategory` only), and the display call sites in `ContentView.swift` and `LibraryBrowserView.swift`
- **Confirmed problem:** `ElementType`, `ElementColor` and `LibraryCategory` use French display text as their `rawValue` (for example "Scène principale", "Bleu"), and the UI shows `rawValue` directly (`ContentView.swift` lines 94, 121, 220, 287, 304, 311, 390, 397, 415; `LibraryBrowserView.swift` lines 34, 106, 212). Once projects are saved, any translation or rename breaks old files.
- **Do:**
  - Give each case a stable ASCII `rawValue` in English camelCase (for example `mainStage`, `blue`).
  - Add a `displayName: String` property that returns the current French text, unchanged, for now.
  - Replace every UI use of `.rawValue` with `.displayName`.
  - Keep `SceneCache`'s signature as it is; it may keep using `rawValue`.
- **Done when:** the type-check passes; `grep -n "rawValue" VisionStage/ContentView.swift VisionStage/LibraryBrowserView.swift` finds no display uses; the UI text is unchanged.
- **Don't:** translate anything yet (English and French come in epic P3).

### P0-04: Catalog integrity
- **Lane:** E (plus one function in C) · **Depends on:** nothing · **Size:** S
- **Files:** `VisionStage/ProductLibrary.swift`, `VisionStage/StageViewModel.swift` (`loadDefaultStage` only)
- **Confirmed problems:**
  - `ProductLibrary` builds its lookup with `uniquingKeysWith: { first, _ in first }`, so duplicate IDs are dropped silently.
  - `loadDefaultStage()` calls `assertionFailure` on an unknown ID, which crashes Debug builds and silently skips the item in Release.
- **Do:**
  - Add `ProductLibrary.validate() -> [String]` that reports duplicate IDs.
  - Call it in `#if DEBUG` at startup and print the problems instead of crashing.
  - In `loadDefaultStage`, replace `assertionFailure` with a log line plus a visible placeholder element (a generic box named "Missing: <id>").
  - Add a `static let` comment block explaining that product IDs are persisted keys and must never change once saving ships (F-03).
- **Done when:** the type-check passes; a deliberately misspelled ID in the demo shows a placeholder instead of crashing (test it, then revert the misspelling).

### P0-05: Select by ID instead of a copied element
- **Lane:** C (plus one line in B) · **Depends on:** P0-01, P0-03 · **Size:** M
- **Files:** `VisionStage/StageViewModel.swift`, `VisionStage/ContentView.swift`, `VisionStage/StageImmersiveView.swift` (tap gesture only)
- **Confirmed problem:** `selectedElement` is a copy of an array element, kept in sync by hand in `toggleActive`, `removeElement`, the drag handler and `ElementDetailView`'s `.onChange(of: element)`. That causes write-back loops and stale state.
- **Do:**
  - Replace it with `@Published var selectedID: UUID?` and a computed `selectedElement`.
  - Give the editor a `Binding<StageElement>` into `elements` by index, and remove the `.onChange` write-back.
  - Update the tap gesture to set `selectedID`.
- **Done when:** the type-check passes; `grep -n "selectedElement =" VisionStage` finds no assignments; selecting in the sidebar and in 3D both drive the editor.
- **Don't:** migrate to `@Observable` here (that is optional later).

### P0-06: Hit boxes for roofs, tents and decks, plus a lock flag
- **Lane:** B · **Depends on:** P0-01, P0-03 · **Size:** M
- **Files:** `VisionStage/StageEntityBuilder.swift`, `VisionStage/StageModels.swift` (add one field)
- **Confirmed problem:** `makeEntity` gives every non-light element one collision box the size of its full visual bounds. The demo's "ST Roof 14×12 m" is a solid box around almost the whole stage, and the FOH tent encloses both consoles. Taps and drags meant for fixtures inside should hit the roof or tent instead.
- **Do:**
  - For structural shapes (roof systems, tents, and any shape whose bounds exceed about 4 m in two axes), build collision from the actual parts: one box per leg or tower and per top beam, using the child entities' bounds. Leave the interior empty.
  - Add `isLocked: Bool` to `StageElement`, with a default value so decoding stays compatible.
  - The demo's roof, deck and tent start locked; locked elements can be selected but not dragged (the drag card P0-09 checks the flag).
  - Add a lock toggle to the element editor.
- **Done when:** the type-check passes; in the simulator, tapping a moving head under the roof selects the moving head.

### P0-07: Correct the totals and the overview layout
- **Lane:** C · **Depends on:** P0-03 · **Size:** S
- **Files:** `VisionStage/ContentView.swift` (`StageOverviewView` only)
- **Confirmed problems:** `totalWeight` and `totalPower` add up every element, including hidden ones. Weight mixes items on the ground (deck, generator, container) with flown load. Elements without a product count as 0 with no warning. The stat cards sit in one `HStack` and get truncated.
- **Do:**
  - Count only active elements.
  - Show **flown weight** (elements above 2.5 m, using `StageEntityBuilder.hangHeight`) separately from **ground weight**.
  - Show "N items without data" when a product or its figures are missing.
  - Keep the existing "approximate" disclaimer near the totals.
  - Switch the cards to a 2- or 3-column `LazyVGrid`.
- **Done when:** the type-check passes; hiding an element changes the totals.

### P0-08: Single-plane floor grid
- **Lane:** B (`FloorGrid.swift` only) · **Depends on:** P0-01 · **Size:** S
- **Confirmed problem:** the floor is 1 plane plus 62 separate line entities.
- **Do:** replace it with one plane whose material draws the 1 m grid. Use a generated `TextureResource` (a small tiled grid image built in code) on an `UnlitMaterial` or `PhysicallyBasedMaterial`, with texture coordinates scaled so one tile equals 1 m. Keep it 30×30 m, semi-transparent, and at the same position.
- **Done when:** the type-check passes; the floor is a single entity; the grid looks the same in the simulator.

### P0-09: Fix dragging
- **Lane:** B · **Depends on:** P0-05, P0-06 · **Size:** M
- **Files:** `VisionStage/StageImmersiveView.swift`, `VisionStage/SceneCache.swift` (add a helper to move an entity directly)
- **Confirmed problems:**
  - The drag sets the element's X/Z to the pinch location, so its origin jumps to your fingers (flown items jump the most).
  - It calls `model.updateElement` on every frame, so the whole control panel re-renders up to 90 times a second.
- **Do:**
  - On drag start, record the element's starting position and the starting pinch point in root space.
  - On change, apply only the X/Z difference to the entity directly, through `SceneCache`, without touching the model, with 10 cm snapping. Keep the height.
  - On end, write the final position to the model once.
  - Refuse to drag locked elements.
- **Done when:** the type-check passes; in the simulator, an off-center drag doesn't jump, and the panel updates only when you let go.

### P0-10: Labels only when needed, and a selection highlight
- **Lane:** B · **Depends on:** P0-05, P0-06 · **Size:** M
- **Files:** `VisionStage/StageEntityBuilder.swift`, `VisionStage/SceneCache.swift`
- **Confirmed problems:**
  - Every element always shows a 7 cm extruded 3D text label that faces one direction.
  - The cache signature includes `name`, so each keystroke while renaming rebuilds the whole model.
  - Selecting an element shows nothing in 3D.
- **Do:**
  - Remove the label from the model build, and drop `name` from the geometry signature.
  - Keep a single label entity owned by `SceneCache` that follows the selected element. Make it face the viewer (`BillboardComponent`) and stay a readable size.
  - Add a visible selection highlight, such as an outline box or a tint on the selected element's container.
  - `SceneCache.sync` takes `selectedID` as a parameter.
- **Done when:** the type-check passes; renaming doesn't rebuild geometry; only the selected element has a label.

### P0-11: Hung vs standing, and type-change rebuilds
- **Lane:** B · **Depends on:** P0-06, P0-10 · **Size:** S
- **Files:** `VisionStage/StageEntityBuilder.swift`, `VisionStage/SceneCache.swift`, `VisionStage/StageModels.swift`
- **Confirmed problems:**
  - Any lighting element above 2.5 m (except followspots) is flipped upside down. That includes items that should stand on an elevated platform, such as a followspot base station on a raised FOH riser.
  - The cache signature uses `productID ?? type`, so changing the type of a catalog product never rebuilds it, even though the builder branches on type.
- **Do:**
  - Add `mounting: Mounting` (`.auto`, `.hung`, `.standing`) to `StageElement`, defaulting to `.auto` (today's behaviour) so decoding stays compatible.
  - Show it in the editor.
  - Flip only `.hung` elements, or `.auto` elements that are above the hang height and have a hangable shape.
  - Include `type` and `mounting` in the signature.
- **Done when:** the type-check passes; an elevated control-style item stays upright; changing the type rebuilds the model.

### P0-12: Scale modes, recenter, and a control inside the 3D space
- **Lane:** B · **Depends on:** P0-09, P0-10, P0-11 · **Size:** L
- **Files:** `VisionStage/StageImmersiveView.swift`, `VisionStage/SceneCache.swift`, `VisionStage/StageViewModel.swift` (scale state)
- **Problem:** the rig is life-size (about 21 m wide and 9 m tall), you stand 3 m from the stage, and FOH is 7 m behind you, inside a normal room. You can't see the whole thing.
- **Do:**
  - Add `displayScale` to the view model: overview 1:50, tabletop 1:20 (the default), and walk 1:1.
  - Put a presentation entity above `scene.root` that applies this scale. Element coordinates stay in real metres.
  - In tabletop modes, place the model about 1 m in front of the user at table height (about 0.8 m). In walk mode, keep today's placement.
  - Keep hit targets and the label at a minimum real-world size (about 3–4 cm) whatever the scale.
  - Add "Recenter" to place the model in front of the user again.
  - Add a small control in the space (a SwiftUI attachment or ornament) with scale, recenter, "show panel" (reopens the main window if it was closed) and exit.
- **Done when:** the type-check passes; in the simulator, the default view shows the whole rig on a table; you can still select and drag at 1:20; the drag (P0-09) still works because it uses root-space coordinates.

### P0-13: Device test checklist and timing markers
- **Lane:** docs (plus a few lines anywhere) · **Depends on:** nothing (finish before the device session) · **Size:** S
- **Files:** new `docs/DEVICE_TEST.md`, plus `os_signpost` calls in `StageImmersiveView.swift` and `SceneCache.swift` only after P0-12 merges
- **Do:**
  - Write the session checklist:
    - Install and launch.
    - Three open/edit/close cycles.
    - Rapid taps on the 3D button.
    - Close with the Digital Crown, then reopen.
    - Tap a fixture under the roof.
    - Drag, then hide, restore and delete an item.
    - Each scale mode.
    - 15 minutes of continuous use, seated and standing.
    - Readability of the window over passthrough.
    - Beam artifacts.
    - Exit without walking backward.
  - Add what to measure: time for the space to open, frame time with RealityKit Trace in Instruments, entity count, memory, and heat. Add a results table to fill in.
  - Add signposts around space open, `SceneCache.sync` and the model builds.
- **Done when:** the checklist exists and the signposts compile.

**→ Human device session** using `docs/DEVICE_TEST.md`. Record the numbers before starting Phase 1. They feed F-07 (mesh merging) and F-10 (performance baseline).

---

# Research spikes (start now, in parallel)

Each spike is one agent. Output: a report in `docs/research/<ID>.md` covering findings, a recommendation, licence, effort estimate and risks, plus an optional throwaway prototype in `spikes/<ID>/` (never in the app). None of them touch app code, so all can run at once.

### R-01: MVR and GDTF deep dive
Read the MVR and GDTF specifications (DIN SPEC 15800, github.com/mvrdevelopment/spec, gdtf-share.com).
- **Document:** the archive layout; `GeneralSceneDescription.xml` (layers, groups, scene objects, fixtures, truss, video screens, supports, symbols, matrices, units); how geometry is referenced (glTF/GLB and 3DS); GDTF structure (geometry tree, DMX modes, wheels, physical data).
- **Prototype:** a Swift command-line tool that unzips an MVR (any sample MVR from the spec repo or the internet) and prints its object tree and fixture count.
- **Recommend:** how each MVR object type maps to VisionStage objects (the F-02 model).

### R-02: DWG and DXF options
Compare four routes:
- DXF only, with our own parser and writer (the spec is public from Autodesk).
- The ODA Drawings SDK: cost tiers, iOS/visionOS/macOS support, static linking, App Store terms.
- LibreDWG: GPL licence consequences.
- Server-side conversion: privacy implications.

**Prototype:** parse a sample DXF with entities, blocks, layers and 3D faces in Swift. **Recommend** a route and give a cost estimate for ODA.

### R-03: Generic 3D import
Evaluate four sources:
- Apple Model I/O and RealityKit: USD, USDZ, OBJ, STL, PLY and ABC on visionOS, macOS and iOS.
- glTF/GLB libraries (for example GLTFKit2).
- Assimp built for visionOS, macOS and iOS as an XCFramework: formats covered (FBX, 3DS, DAE, …), binary size, licence (BSD).
- The Autodesk FBX SDK: platforms and licence.

**Prototype:** load one file per format into a RealityKit entity in a Mac command-line tool or a test. **Recommend** the stack.

### R-04: Geometry kernel
Evaluate:
- Manifold (mesh booleans, Apache 2.0).
- OpenCASCADE (B-rep, STEP, fillets; LGPL static-linking issues on the App Store).
- libigl or CGAL (licences).
- Writing our own extrude, sweep, loft and revolve over meshes.

**Prototype:** build Manifold for macOS and visionOS and union two boxes from Swift. **Recommend** what Phase 3 should use.

### R-05: IFC import
Evaluate IfcOpenShell (LGPL) and alternatives for importing venue and architecture models. Recommend whether IFC is Phase 2 or later.

### R-06: Volumetric beams and previz rendering on visionOS
- How to render convincing light beams, gobos and haze in RealityKit on Vision Pro within the frame budget: ShaderGraph or custom materials, additive blending, instancing.
- Survey how previsualizers do it.

**Prototype:** 50 moving-head beams in a RealityKit scene with frame-time numbers (simulator only, so label them as such). **Recommend** an approach.

### R-07: Art-Net and sACN input
- Receiving Art-Net and sACN on visionOS, iPadOS and macOS: Network framework, multicast entitlement (`com.apple.developer.networking.multicast`), local-network permission, UDP throughput for 64+ universes.

**Prototype:** a Mac command-line tool that receives sACN and prints channel values. **Recommend** an architecture.

### R-08: Photoreal rendering
Evaluate options for still and video renders:
- A Metal path tracer (our own, or an open-source one).
- Apple's ray-tracing APIs.
- Exporting to USD and rendering in an external renderer.

Recommend a route and say which devices it runs on (Mac first).

### R-09: Competitor feature matrix
Build a feature matrix of Vectorworks Spotlight, AutoCAD, WYSIWYG, Depence, Capture and SketchUp for stage design: drafting, modeling, lighting, previz, rendering, paperwork and interchange. Mark each feature as **must** (v1.0), **should** or **later** for VisionStage. This becomes the backlog for Phases 3–6.

---

# Phase 1: foundation

The goal is a platform-neutral core that every feature builds on. F-01 comes first; after it, cards in the core lane go one at a time unless a card says otherwise, and render-lane cards run in parallel with them.

### F-01: Create the core package
- **Lane:** Core · **Depends on:** nothing · **Size:** S
- **Files:** new `Packages/VisionStageCore/` (`Package.swift`, `Sources/VisionStageCore/`, `Tests/VisionStageCoreTests/`)
- **Do:**
  - Create a Swift package targeting visionOS 26, macOS 26 and iOS 26, with Swift tools 6.x and strict concurrency.
  - It has **no** imports of RealityKit, SwiftUI or UIKit (Foundation, simd and Spatial only).
  - Add one placeholder test.
- **Done when:** `swift build && swift test` pass in the package folder.
- **Then:** the human does H6.

### F-02: Document model
- **Lane:** Core · **Depends on:** F-01 and R-01 (read its mapping section) · **Size:** L
- **Do:**
  - A `StageDocument` holding units (mm, m, ft-in), design layers, classes, a scene graph of nodes (group, symbol instance, parametric object, free geometry, fixture, light source, camera, annotation), symbol definitions, a materials table and record fields (key/value metadata per node).
  - Transforms are double-precision (`simd_double4x4`).
  - Every node has a stable `UUID`, a name, a layer, a class and a visibility flag.
  - Parametric objects are stored as type ID plus parameters (`Codable`).
  - Free geometry is a mesh reference (vertices, indices, normals, UVs, material slots) or a 2D curve set.
  - Value types throughout, and `Sendable`.
- **Done when:**
  - Tests build a sample document (deck, truss, roof, 20 fixtures, one imported mesh) in code.
  - Tests check the tree, lookups by ID, layer and class filtering, and world-transform calculation.

### F-03: Native file format `.vstage`
- **Lane:** Core · **Depends on:** F-02 · **Size:** M
- **Do:**
  - A package format: `manifest.json` (format version, app version, units), `document.json` (or a compact binary; justify the choice), `meshes/` (a binary mesh format), `textures/` and `gdtf/`.
  - Writer, reader and a migration hook keyed on format version.
  - Large meshes stay out of the JSON.
- **Done when:**
  - The sample document round-trips with every field equal.
  - A test loads a checked-in version-1 fixture file.
  - A 10,000-node document saves and loads in a reported time.

### F-04: Command and undo system
- **Lane:** Core · **Depends on:** F-02 · **Size:** M
- **Do:**
  - Every change is a `Command` (apply and inverse): add, delete, transform, set parameter, set layer or class, group or ungroup.
  - A `DocumentStore` (actor or main-actor class) applies commands, keeps undo and redo stacks, coalesces drags into one undo step, and publishes changes as a diff (added, removed and changed IDs) so renderers update incrementally.
- **Done when:** tests cover apply, undo and redo for each command, coalescing, and diff correctness.

### F-05: Units, precision and snapping math
- **Lane:** Core · **Depends on:** F-02 · **Size:** M
- **Do:**
  - Unit conversion and formatting (mm, cm, m, ft-in with fractions) and parsing of typed input such as `12'6"`, `3.5m` and `3500`.
  - Snap candidates: grid, endpoint, midpoint, centre, intersection, face, and distance along a line. They are pure functions over geometry, so every device can use them.
- **Done when:** the tests for parsing, formatting and each snap type pass.

### F-06: Catalog as data
- **Lane:** Core plus E · **Depends on:** F-02 · **Size:** M
- **Do:**
  - Move today's 623 products from `ProductLibrary.swift` into a bundled JSON resource in the core package, loaded by a `ProductCatalog` type.
  - Keep the current IDs, and flag duplicates in a test.
  - Products map to parametric object types or fixture types.
  - Leave the app's `ProductLibrary` as a thin wrapper until F-08 removes it.
- **Done when:** the tests show 623 products, unique IDs, and all of today's demo-rig IDs resolve.

### F-07: Document-to-RealityKit renderer
- **Lane:** Render · **Depends on:** F-02, F-04 · **Size:** L
- **Files:** new `VisionStage/Render/`
- **Do:**
  - A `DocumentRenderer` that builds RealityKit entities from a `StageDocument` and applies `DocumentStore` diffs incrementally.
  - Reuse `ProductModelFactory` for parametric products; meshes come from document mesh data.
  - Merge static geometry per object (see R-06 and the Phase 0 performance numbers).
  - Hide nodes by layer and class.
  - Selection highlight; collision built from parts (the lessons of P0-06).
- **Done when:** the app type-checks; a test document renders in the simulator (or on a device) with the same look as today's demo.

### F-08: Move the app onto the core
- **Lane:** C and B · **Depends on:** F-03, F-04, F-06, F-07, H6 · **Size:** L
- **Do:**
  - Replace `StageViewModel`'s element array with a `DocumentStore`.
  - Make the sidebar a layer, class and scene tree; make the inspector edit node parameters through commands.
  - Open and save `.vstage` with `DocumentGroup` (Files and iCloud); convert today's demo rig into a sample document.
  - Delete `StageElement` once nothing uses it.
- **Done when:** the app opens, edits, undoes and saves a `.vstage` document; the demo looks as before.

### F-09: One app on three devices
- **Lane:** A · **Depends on:** F-08 and H7 · **Size:** L
- **Do:**
  - Make the app build for macOS and iPadOS as well as visionOS.
  - Put platform-specific code behind `#if os(visionOS)`.
  - On Mac and iPad, give the 3D view a `RealityView` in a window with orbit, pan and zoom camera controls, plus a top-down 2D plan view.
  - Document the decision between native macOS and "Designed for iPad" in the report.
- **Done when:** the app builds for all three platforms, and the same `.vstage` file opens on each.

### F-10: Performance baseline
- **Lane:** Render · **Depends on:** F-07 · **Size:** M
- **Do:**
  - A generator for stress documents with 500, 2,000 and 10,000 objects (truss-heavy, fixture-heavy).
  - A benchmark mode that logs build time, entity count and frame time with signposts.
  - Instancing for repeated parts, and level of detail for distant fixtures.
- **Done when:** the numbers are recorded in `docs/PERF.md` for the simulator, and the Mac and device numbers are added by the human.

---

# Phase 2: interchange v1

Importers live in `Packages/VisionStageInterchange/`, which depends on the core package. Every importer returns a `StageDocument` fragment plus an `ImportReport` listing what was converted, what was approximated and what was lost. **Importers in different format folders can be built in parallel.** Test against the public samples and the real files from H5 (never commit customer files).

### I-01: Interchange package and framework
- **Lane:** Interchange · **Depends on:** F-02 · **Size:** S
- **Do:**
  - Create the package.
  - Define the `Importer` and `Exporter` protocols, `ImportReport`, format detection by extension and magic bytes, and a merge function that places an imported fragment into a document (new layer, units conversion, origin alignment).
- **Done when:** `swift test` passes with a fake importer.

### I-02: MVR and GDTF import
- **Lane:** Interchange/mvr · **Depends on:** I-01, R-01 · **Size:** L
- **Do:**
  - Unzip the archive and parse `GeneralSceneDescription.xml` into layers, groups, symbols, fixtures (with GDTF reference, DMX patch and focus), truss, supports and video screens.
  - Load the referenced glTF, GLB or 3DS geometry into document meshes.
  - Parse GDTF into fixture types (geometry tree, DMX modes, beam data).
  - Match fixtures to the catalog by manufacturer and name where possible.
- **Done when:** the sample MVRs from the spec repo and the H5 Vectorworks MVRs import with correct object counts and positions (checked against Vectorworks screenshots), and the report lists anything unsupported.

### I-03: MVR and GDTF export
- **Lane:** Interchange/mvr · **Depends on:** I-02 · **Size:** M
- Write a valid MVR (XML plus GLB geometry plus GDTF) from a document.
- **Done when:** a round trip VisionStage → MVR → VisionStage keeps the counts, positions and patch, and the human confirms the file opens in Vectorworks (and grandMA3 or WYSIWYG if available).

### I-04: DXF import
- **Lane:** Interchange/dxf · **Depends on:** I-01, R-02 · **Size:** L
- **Do:**
  - Parse ASCII DXF, mapping layers to layers.
  - Entities: LINE, ARC, CIRCLE, LWPOLYLINE, POLYLINE, SPLINE, TEXT, MTEXT, DIMENSION (as geometry), HATCH (outline), INSERT and BLOCK (as symbols), 3DFACE, MESH and POLYFACE.
  - Units from `$INSUNITS`.
- **Done when:** sample DXFs and the H5 DXF exports from Vectorworks and AutoCAD import with layers and blocks intact.

### I-05: DXF export
- **Lane:** Interchange/dxf · **Depends on:** I-04 · **Size:** M
- Write 2D plan geometry and 3D faces with layers and blocks.
- **Done when:** the files open in a DXF viewer; the human checks them in AutoCAD or Vectorworks.

### I-06: Generic 3D import
- **Lane:** Interchange/mesh · **Depends on:** I-01, R-03 · **Size:** L
- Use Model I/O (USD, USDZ, OBJ, STL, PLY), the chosen glTF library, and Assimp (FBX, 3DS, DAE and others) as R-03 recommends. Convert everything to document meshes with materials, keep the node hierarchy as groups, and handle unit scaling.
- **Done when:** one sample file per format imports with the right size and orientation (Y-up vs Z-up handled).

### I-07: Generic 3D export
- **Lane:** Interchange/mesh · **Depends on:** I-06 · **Size:** M
- Export USDZ (Model I/O or RealityKit), glTF/GLB, OBJ and STL, using the whole document or a selection.
- **Done when:** a USDZ export opens in AR Quick Look on iPhone and glTF passes the Khronos validator.

### I-08: Import UI
- **Lane:** A and C · **Depends on:** F-08, I-01 · **Size:** M
- **Do:**
  - Add an Import command on every platform: file picker, format detected, options (units, origin, which layer), progress, and the import report shown at the end.
  - Export uses the share sheet with a format picker.
- **Done when:** a human can import an MVR on the headset and on the Mac and export a USDZ.

### I-09: DWG through ODA (only if H8 approves)
- **Lane:** Interchange/dwg · **Depends on:** H8, R-02 · **Size:** L
- Wrap the ODA Drawings SDK as an XCFramework and map DWG entities through the same code as DXF (I-04).

---

# Phases 3–6: epics (split into cards when Phase 1 is done)

Split each epic using the R-09 feature matrix. The first card of each epic is suggested.

| Epic | Contents | First card |
|---|---|---|
| **D1 Parametric stage objects** | Deck (with legs and skirts), truss (straight, corner, circle, towers), roof systems, LED walls (cabinet grid), screens, line arrays (with splay angles), barriers, stairs, rigging points and motors | A parametric deck object in the core, with its renderer |
| **D2 2D drafting** | Lines, arcs, polylines, splines, offsets, trims, dimensions, text, hatches, symbols; a top, front and side plan view | 2D curve entities plus the plan-view renderer |
| **D3 Sheets and plots** | Sheet layers, viewports, title blocks, scales, PDF plot export | PDF export of one viewport at a set scale |
| **D4 Free-form modeling** | Extrude, push/pull, sweep, loft, revolve, booleans (from R-04), mesh editing, sculpting in the headset with hands | Extrude a 2D profile into a solid, with undo |
| **D5 Spatial design tools** | Headset-native tools: draw a truss line in the air, place fixtures on truss with snapping, measure with hands, walk mode, viewpoints | Snap a fixture to a truss in the headset |
| **L1 Fixtures and patch** | GDTF fixture types, DMX modes, universe and address patching, conflict detection, focus points, channel and instrument schedules | DMX patch editor with conflict detection |
| **L2 Live previz** | Art-Net/sACN input (R-07), pan, tilt, dimmer, colour, gobo and zoom per GDTF, volumetric beams (R-06), haze | Drive one fixture's pan, tilt and dimmer from sACN |
| **L3 Cues and looks** | Store and recall looks, a simple cue list with timing, video on LED walls | Store and recall a look |
| **X1 Rendering** | Path tracer (R-08), materials library, lights, camera paths, render queue | Single-frame render on Mac |
| **P1 Production data** | Equipment lists, rigging loads per point (labelled as estimates), power per phase, CSV and PDF reports | Equipment list from the document, exported as CSV |
| **P2 Collaboration** | SharePlay review, shared projects, comments in 3D | SharePlay session with a shared viewpoint |
| **P3 Presentation** | Client presentation mode, option A/B layouts, dark-venue immersion, English and French, onboarding | Presentation mode |
| **C1 Commercial** | StoreKit subscriptions, TestFlight, App Store assets, privacy, legal review of brand names | TestFlight build |
