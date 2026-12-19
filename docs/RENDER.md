# Photoreal rendering (card X1-01)

How the Mac app makes a photoreal still. Read `docs/research/R-08.md` first: it chose Cycles, run out of process, Mac only.

## What the user gets

- **Mac only.** File › Render… (⌥⌘R) and a "Render…" toolbar button (camera aperture icon) in the document window.
- **The image** is a still of the document from the 3D view's current camera (same position, direction and 50° vertical field of view).
- **Settings:** resolution (720p to 4K, or custom), samples (32, 128, 256, 1024), denoise, haze, fixture output, work lights, exposure.
- **While it renders:** a progress bar with phase and sample count, and Cancel.
- **When it's done:** Save PNG…, Share, or New Render.
- **Without Blender:** the sheet says Blender is needed and links to blender.org. It offers "Locate Blender…" and "Check again".
- **iPad and Vision Pro have no render command yet.** PLAN.md says they will send jobs to a Mac. The scene translation is in a platform-neutral package so that a job can be built on those devices later.

Code:
- `Packages/VisionStageRenderJob`: the scene translation, the progress parser and the macOS process runner, with tests.
- `VisionStage/Render/PhotorealRenderView.swift`: the UI.
- Two one-line hooks: `StageWorkspaceView` (`.photorealRender(editor:objects:)`) and `VisionStageApp` (`.commands { PhotorealRenderCommands() }`).

## Pipeline

```
StageDocument + RenderCamera + RenderSettings
   └─ RenderSceneBuilder (all platforms)
        ├─ scene.glb   I-07 ExportSceneBuilder + RenderedProductGeometry → GLTFSceneWriter (glTF Y up)
        └─ scene.json  RenderSceneDescription: camera, principled materials, lights, haze, settings
   └─ BlenderRenderJob (macOS)
        Blender -b --factory-startup --python-exit-code 3 --python visionstage_cycles_render.py -- scene.json
        stdout "VSRENDER {json}" lines → RenderProgressParser → progress bar
        → render.png (checked: a real PNG of the requested size)
```

- **Spaces.** `scene.json` is in model space: metres, Z up. The GLB is in glTF space, Y up. Blender's glTF importer converts (x, y, z) to (x, −z, y), which puts the geometry back in model space. The app's camera is in RealityKit stage space; `RenderCamera(stagePosition:stageForward:stageUp:)` converts it.
- **Materials.**
  - Every export material gets a unique name (`VS<n> <name>`). The driver script finds it after import and sets its Principled BSDF: base colour, metallic, roughness, alpha, and emission colour and strength.
  - Emissive materials (LED walls, fixture lenses) use `RenderSettings.emissionStrength`.
  - Not handled: textures and per-face materials.
- **Fixtures become spot lights**, one per beam the 3D view draws (`ProductGeometry.beams(for:in:)`, same apex and direction):
  - **Placement.** The emitter goes where the beam leaves the fixture's own geometry (its world bounding box, plus 5 cm), not at the beam apex. The 3D view's apex, or a GDTF fixture's origin, is often inside the body, which then shadows the light completely. That was the first e2e render's bug. A unit test checks every festival-demo emitter, and the e2e compares a fixtures-only render with an unlit one.
  - **Photometrics.** These come from the fixture type's GDTF `Beam` when there is one: beam and field angle, lumens and colour temperature.
  - **Catalog fixtures** have no photometrics. They use the 3D view's cone angle and about 30 lm per catalog watt, and are marked `estimated`. The app lists this in the result's notes.
  - **Colour:**
    - the fixture's own CIE xy colour, else
    - the GDTF lamp's colour temperature, else
    - the 3D view's beam tint.
  - **Units.** Cycles' spot power = 4π · (Φ / Ω) / 683 W. Its spot is specified like a point light, and the cone only masks it (`Photometry.spotPower`).
  - **Left out.** Lasers, hazers and SFX are not lights. Blinders and strobes have no beam cone in the 3D view, so they give no light; they still glow.
  - **Not modelled yet:** dimmer, pan/tilt, zoom and gobos. Every fixture is at full output.
- **Document light sources** map directly: point, spot, sun and area.
- **Studio lights.** There is no sky or HDRI: three square area lights (key, fill, back) are sized from the set's bounds, and the set "Work lights" lux applies at their distance. The world is near-black.
- **Haze** is a homogeneous Principled Volume box around the set (density 0.02 per metre by default, anisotropy 0.4). It uses single scattering only (`volume_bounces = 0`), as in R-08.
- **Cycles settings:**
  - device: Metal GPU when present, else CPU
  - adaptive sampling
  - OpenImageDenoise on the GPU
  - 6 bounces
  - colour management: Blender's default (AgX)
  - output: 8-bit RGB PNG

## Licence decision

R-08 recommends **embedding Cycles (Apache-2.0) as our own helper tool**. It says **do not bundle Blender (GPL)**. Building standalone Cycles and its dependencies is a 2–3-week job that R-08 could not start (no cmake or git-lfs). So this card ships an interim that keeps to R-08's line:

- **Blender is not bundled, linked or redistributed.** The user downloads it from blender.org. VisionStage only finds it (/Applications, ~/Applications, or a copy the user locates) and runs it as a separate process with command-line arguments. That is an arm's-length use of a separate program. The app's own code links no GPL code.
- **The driver script** (`Resources/visionstage_cycles_render.py`) is our own code. It uses Blender's Python API, so it is licensed **GPL-2.0-or-later** (SPDX header in the file). It ships as a plain data file that only Blender executes.
  - Because we hold its copyright, distributing it inside an App Store build raises no third-party GPL conflict. The App Store's GPL problems arise when someone else's GPL code is in the binary.
  - Whether Blender's licensing FAQ requires bpy scripts to be GPL could not be confirmed: blender.org/about/license returned 403 to automated fetches. Licensing the script GPL is the conservative choice either way.
- **Rendered images belong to the user.** That is Blender's long-standing position on output; **not re-verified here [U]**.
- **To review (PLAN risk 3):**
  - a lawyer's look at "App Store app that drives a user-installed GPL program"
  - the GPL notice for the script in `Acknowledgements.md` once the product decision is made
- **The R-08 end state is unchanged:** replace Blender with our own Apache-2.0 Cycles helper reading the same `scene.json`. The description format is renderer-neutral on purpose: model space, physical units, a principled material model.

## Sandbox decision

The Mac app is sandboxed: `ENABLE_APP_SANDBOX`, user-selected files read-write. The options were tested or weighed as follows.

| Approach | Works? | TestFlight / Mac App Store | Notes |
|---|---|---|---|
| **A. Spawn the user's `/Applications/Blender.app/Contents/MacOS/Blender` with `Process` (chosen)** | **Yes, tested** (below) | Allowed technically: the child inherits the app's sandbox. **App Review risk [U]**: guideline 2.5.2 forbids downloading or executing code that changes the app's features, and depending on a separately installed app can be questioned. Expect to explain it as "optional integration with a free third-party app", as some Mac apps do. | The child runs inside our sandbox: its HOME is our container, and it can read /Applications and write only to our container. Files are exchanged through `FileManager.default.temporaryDirectory`, which is in the container. The PNG leaves through the save panel or Share. |
| B. User picks Blender.app (`fileImporter`), remembered by path | **Untested.** The picker grants read access; whether the sandbox then lets the app execute a binary outside /Applications was not tried. | Same as A | Implemented as "Locate Blender…" for a Blender outside /Applications. A **security-scoped bookmark** would keep access across launches. It needs the `com.apple.security.files.bookmarks.app-scope` entitlement, which the target doesn't have yet, so that path is untested. Without it, the user locates Blender again after a relaunch, unless it is in /Applications (tested readable and executable from the sandbox). ~/Applications is searched too, but the sandbox may not allow reading it (**untested**). |
| C. Our own Cycles helper embedded in `Contents/MacOS`, signed with `app-sandbox` + `inherit` | Not built (R-08 §8 has the recipe) | **Best for the App Store.** Everything ships in the app, nothing external is executed. | The R-08 target. Apache-2.0, needs a dependency licence audit and a precompiled or runtime Metal kernel decision. |
| D. Unsandboxed Developer ID build (notarised, direct download) | Would work | **Not** for the Mac App Store; fine for direct distribution | Simplest for power users. It would also allow launching Blender without the sandbox's file limits. |
| E. XPC service / privileged helper outside the sandbox | Possible | An XPC service inside the bundle is sandboxed too. A non-sandboxed launchd helper isn't App Store-compatible. | No benefit over A or C here. |

**Tested on this Mac** (Apple M4, macOS 26, Blender 5.2.2 LTS): a minimal app bundle signed ad hoc with `com.apple.security.app-sandbox` + `files.user-selected.read-write` launched Blender with `Process` and rendered with Cycles on Metal. `NSHomeDirectory()` and Blender's HOME were the container. A bare command-line tool with the sandbox entitlement can't start (SIGTRAP): it needs a bundle with an `Info.plist`.

A sandboxed Blender's kernel cache lives in **our container**, not in the user's own Blender cache. **The first render after install (or after a Blender update) compiles Cycles' Metal kernels:**
- about 2 minutes on this M4 for a tiny scene (measured)
- possibly more for the stage scene's features (volumes, many lights)

The UI shows "Preparing the renderer… The first render can take a few minutes." Later renders reuse the cache. A pre-warm on first launch is a possible follow-up.

## Measurements (Apple M4, 10-core GPU, Blender 5.2.2)

| Render | Where | Time (launch to PNG) |
|---|---|---|
| Festival demo, 64×36, 1 spp: **first render, cold kernel cache** | sandboxed harness app | **179 s** (about 173 s preparing the renderer) |
| Festival demo, **1920×1080, 128 spp**, haze, OIDN, warm cache | sandboxed harness app | **34.9 s** (33 s sampling); 27 lights, 1.2 MB GLB, translation 0.02 s |
| Festival demo, 640×360, 32 spp, haze, OIDN, warm cache | `swift test` (not sandboxed) | 3.8 s |
| Festival demo, 640×360, 64 spp, haze, OIDN, warm cache | `swift test` | 4.5 s |
| Cancel during sampling (1280×720, 4096 spp) | `swift test` | process gone 0.21 s after cancel |

The "sandboxed harness app" is a minimal `.app` signed ad hoc with the app's sandbox entitlements. It runs `RenderSceneBuilder` and `BlenderRenderJob` exactly as the app does. The real app's UI was built (xcodebuild) but not clicked through.

Scene translation of the festival demo (about 230 nodes) takes well under a second. Tests: `cd Packages/VisionStageRenderJob && swift test`. End-to-end, opt-in:

```
VISIONSTAGE_BLENDER_E2E=1 VISIONSTAGE_RENDER_OUT=/tmp/x1 swift test --filter BlenderEndToEnd
# VISIONSTAGE_RENDER_SIZE=1920x1080 VISIONSTAGE_RENDER_SAMPLES=128 VISIONSTAGE_RENDER_CAMERA=3,-20,6,0,7,4
```

Evidence: `docs/notes/X1-01-festival-640x360-64spp.png` (the e2e still, warm cache, 4.5 s).

## Open issues

- **Fixture state.** No dimmer, pan/tilt, zoom, gobos or IES yet (Phase 4 data); every fixture is at full output. Catalog fixtures' output is an estimate.
- **Washes are faint** next to spots: a 52° cone spreads the same estimated lumens. Real GDTF data fixes it per fixture.
- **Light units.** They are physical, but the 3D view (RealityKit) and the render will look different. Photometric calibration is its own task (R-08 §10).
- **The app's UI was built but never clicked through.** The sheet, Save PNG, Share and Locate Blender are unverified at run time. The render job itself was run from a sandboxed harness.
- **Aspect.** The render uses the chosen resolution's aspect with the 3D view's vertical field of view, so a 16:9 render of a narrower window shows more on the sides than the view.
- **Quitting the app mid-render** leaves Blender running until it finishes, and leaves its temporary folder (in the container's tmp).
- **Localisation.** Package messages (errors, notes) are English only; the localisation agent picks up the view's `Text`/`Button` literals.
- **Release checks.** `scripts/prepare-release.sh` runs no package tests, so this package's tests run only by hand (`swift test`).
- **Bookmarks.** Persisting a Blender outside /Applications needs the app-scope bookmark entitlement.
- **App Review.** Executing a user-installed program (A) is a review risk. The long-term answer is C, our own Cycles helper.
- **Cold kernel compile.** It is not pre-warmed; the first render waits about 2 minutes or more.
- **Send from iPad and Vision Pro.** A job is `scene.glb` + `scene.json`, which an iPad can build today. The transport to a Mac (iCloud, local network) is not built.
- **Video and render queue.** Out of scope for this card (the X1 epic).
