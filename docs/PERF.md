# Performance baseline (F-10)

Measured on the Mac with the renderer package's benchmark. The Vision Pro numbers are still to be
recorded by a person (see [Recording device numbers](#recording-device-numbers)).

## Summary

- **Edits are now proportional to what moved, not to the document.** At 10,000 objects a single
  transform change went from 12–25 ms to about 0.5 ms of renderer time, and a 120-sample truss drag
  from 1.5–2.8 s to 55–75 ms in total (0.45–0.6 ms per sample, inside a 90 Hz frame). At 2,000 objects
  a drag sample costs about 0.1 ms.
- **Unrelated table edits no longer touch every node** (adding a material at 10,000 objects:
  26–36 ms → 4–5 ms; no node is re-keyed).
- **Instancing is justified.** Frame time at the fixed camera is dominated by the number of model
  entities, not triangles. Drawing repeated products as GPU instances gives a pixel-identical picture
  and cuts the Mac frame time from about 52–62 ms to 9–15 ms at 10,000 objects, and from about 12–14 ms
  to 3–6 ms at 2,000. It ships as the opt-in `RenderOptions.instancing` (off by default, see risks).
- **A fixture level of detail is not justified yet.** Replacing every fixture body with a box saves only
  20–35 % alone and 11–26 % on top of instancing.
- **Building document meshes off the main actor helps only a little here.** `prepare(_:)` takes the
  100k-triangle venue off the main thread (about 7 ms at 500 objects). Building entities dominates the
  full build (about 35 µs per object), and that has to happen on the main actor. The app must call
  `prepare(_:)`; nothing changes until it does.

## Method

**Machine.** Apple M4, 24 GB, macOS 26.6.2 (25G83), Xcode 26.6, Swift 6.2, release build
(`swift run -c release`). Mains power, no other heavy work running. No visionOS simulator runtime is
installed (`xcrun simctl list runtimes | grep -i vision` prints nothing; checklist H1), so there are no
simulator numbers.

**Documents.** `StressDocuments.make(_:objects:)` (VisionStageCore) builds documents with exactly
500, 2,000 or 10,000 scene objects (nodes; groups and focus points count) from real catalog products,
deterministically:

| Profile | Content |
|---|---|
| `trussHeavy` | 62 % truss (3 m box-truss spans in rows of 8 at 8 m trim, a chain hoist under every other span), 12 % decks, 4 % misc, the rest fixtures |
| `fixtureHeavy` | 16 % truss, 6 % decks, 2 % misc, about 76 % fixtures |
| `mixed` | 25 % truss, 12 % decks, 8 % line arrays (hangs of 12), 14 % LED panels (walls of 16 × 8), 4 % barrier-symbol instances, 4 % misc, the rest fixtures |
| `meshHeavy` | like `mixed`, plus 12 % imported mesh objects: one ~97k-triangle venue shell and 24 shared ~3.9k-triangle props |

Fixtures are moving heads, washes, pars, battens, strobes and blinders from the bundled catalog, with
four gel colours and DMX patches. They hang as **children of truss spans** and aim at focus points (one
per 25 fixtures). Truss rows keep going back (2.5 m apart), so the 10,000-object grids are very deep.

**Benchmark.** `Packages/VisionStageRender/Sources/VisionStageBench` uses only the renderer's public
API, so the same harness measured both versions. For each profile and size it measures:

- **Full build:** `load(document)` into a new renderer.
- **Edits, renderer time only:** the store applies the command, and only `renderer.apply` is timed.
  - Single move: one leaf fixture.
  - 120-sample drags, one coalesced interaction each: the truss span with the most children (with its fixtures), a focus point, and a deck.
  - A class colour edit (the Hoist class).
  - Adding an unused material.
- **Scene:** entity count, model entities, unique meshes and mesh parts (a draw-call proxy).
- **Memory:** `phys_footprint` after one build, minus the footprint with the document and RealityKit already loaded, measured in a child process.
- **Frame time:** an offscreen `RealityRenderer` at 1920 × 1080 with one directional light and a fixed camera at front of house (6 m right, 6 m up, 26 m from the stage), additive beams prepared. The time runs from `updateAndRender` to its completion callback, which includes RealityKit's CPU update and the GPU frame. Ten warm-up frames, then 60 measured.

**Statistics.** Each number is the median of N runs after one discarded warm-up run. N is 5 at 500
and 2,000 objects and 3 at 10,000. Exceptions:

- **Drags:** 2 measured runs (1 at 10,000), each of 120 samples. The per-sample figure is the median of those samples.
- **Single moves:** 15 runs.

Frame times vary by about ±15 % between runs. One outlier was re-run: mixed at 2,000 with instancing measured 9.04 ms, and two re-runs gave 2.83 and 2.88 ms.

Raw output is in `docs/perf/`:

- `before.md` and `before.json`: the F-07 renderer at commit `004b5e7`.
- `after.md` and `after.json`: the default options.
- `after-instancing.md` and `after-instancing.json`: with `RenderOptions(instancing: true)`.
- `probes.md`: the instancing and LOD experiments.

**Reproduce** (from `Packages/VisionStageRender`):

```sh
swift run -c release VisionStageBench --runs 5 --frames 60 --json before-or-after.json
swift run -c release VisionStageBench --instancing
swift run -c release VisionStageBench --probe --profiles fixtureHeavy,mixed --sizes 2000,10000
```

The full matrix takes about 8 minutes per mode.

## Results: before (F-07) → after (F-10)

### Edits (renderer time only, ms)

| profile | objects | single move | span drag, 120 samples (per-sample median) | focus-point drag, 120 | deck drag, 120 | class colour edit | unrelated material add |
|---|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 500 | 0.796 → **0.034** | 95.4 (0.791) → **4.1 (0.034)** | 93.8 → **8.7** | 93.6 → **3.5** | 4.26 → **3.09** | 1.31 → **0.19** |
| fixtureHeavy | 500 | 1.279 → **0.035** | 142.7 (1.185) → **5.5 (0.046)** | 143.8 → **8.2** | 147.4 → **3.8** | 2.77 → **1.07** | 1.74 → **0.21** |
| mixed | 500 | 0.877 → **0.033** | 103.9 (0.862) → **4.4 (0.037)** | 104.9 → **7.6** | 105.5 → **3.5** | 2.79 → **1.50** | 1.39 → **0.20** |
| meshHeavy | 500 | 0.879 → **0.032** | 104.6 (0.869) → **4.5 (0.038)** | 104.7 → **7.9** | 106.1 → **3.5** | 2.62 → **1.23** | 1.45 → **0.20** |
| trussHeavy | 2,000 | 2.500 → **0.106** | 302.5 (2.511) → **13.1 (0.109)** | 492.7 → **17.1** | 298.0 → **11.9** | 17.35 → **13.09** | 4.42 → **0.74** |
| fixtureHeavy | 2,000 | 4.033 → **0.106** | 487.1 (4.021) → **14.5 (0.120)** | 518.3 → **16.5** | 514.4 → **12.5** | 10.53 → **4.01** | 6.36 → **0.81** |
| mixed | 2,000 | 2.717 → **0.102** | 328.4 (2.727) → **12.2 (0.101)** | 325.0 → **16.6** | 329.2 → **11.7** | 11.68 → **5.60** | 5.07 → **0.77** |
| meshHeavy | 2,000 | 2.764 → **0.102** | 327.6 (2.725) → **12.7 (0.106)** | 332.4 → **16.4** | 329.3 → **11.2** | 9.89 → **4.94** | 4.97 → **0.76** |
| trussHeavy | 10,000 | 12.229 → **0.465** | 1508.0 (12.553) → **54.6 (0.455)** | 1541.4 → **61.8** | 3009.5 → **59.9** | 112.05 → **79.08** | 26.73 → **5.07** |
| fixtureHeavy | 10,000 | 25.420 → **0.548** | 2836.6 (23.594) → **65.9 (0.558)** | 2578.8 → **69.9** | 2586.9 → **64.0** | 59.41 → **22.53** | 36.34 → **4.48** |
| mixed | 10,000 | 14.339 → **0.490** | 1714.6 (14.279) → **59.3 (0.497)** | 1715.4 → **64.9** | 1705.5 → **57.8** | 60.43 → **32.98** | 25.94 → **4.03** |
| meshHeavy | 10,000 | 14.394 → **0.447** | 1739.8 (14.429) → **53.3 (0.446)** | 1748.8 → **56.2** | 1727.5 → **54.7** | 57.49 → **26.00** | 28.04 → **3.93** |

### Build, scene and frame

| profile | objects | full build ms | build ms, instancing | model entities (instancing) | mesh parts drawn (instancing) | render MB | frame ms, entities | frame ms, instancing |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 500 | 31.7 → **31.3** | 31.3 | 497 (58) | 1,077 (133) | 10 → 10 | 3.47 → **3.53** | **1.91** |
| fixtureHeavy | 500 | 33.7 → **32.2** | 32.3 | 497 (72) | 1,319 (156) | 10 → 10 | 3.68 → **3.97** | **2.15** |
| mixed | 500 | 34.0 → **33.3** | 33.2 | 519 (112) | 1,176 (193) | 10 → 10 | 3.51 → **3.63** | **2.20** |
| meshHeavy | 500 | 45.4 → **45.2** | 47.2 | 518 (171) | 1,117 (252) | 34 → 34 | 3.80 → **5.93** | **2.77** |
| trussHeavy | 2,000 | 79.7 → **81.1** | 75.2 | 1,997 (74) | 4,295 (158) | 37 → 37 | 11.34 → **13.29** | **3.48** |
| fixtureHeavy | 2,000 | 84.2 → **82.5** | 79.5 | 1,997 (116) | 5,261 (200) | 39 → 38 | 13.18 → **12.67** | **3.82** |
| mixed | 2,000 | 85.4 → **85.3** | 83.4 | 2,127 (313) | 4,743 (399) | 41 → 39 | 13.60 → **11.64** | **9.04** |
| meshHeavy | 2,000 | 100.0 → **99.2** | 104.0 | 2,130 (553) | 4,506 (639) | 64 → 64 | 11.85 → **14.32** | **5.71** |
| trussHeavy | 10,000 | 334.4 → **336.0** | 306.8 | 9,997 (142) | 21,451 (226) | 191 → 187 | 57.14 → **61.74** | **9.51** |
| fixtureHeavy | 10,000 | 490.4 → **420.5** | 332.8 | 9,997 (350) | 26,291 (434) | 213 → 194 | 69.24 → **59.94** | **10.78** |
| mixed | 10,000 | 377.9 → **382.5** | 358.8 | 10,710 (1,374) | 23,780 (1,460) | 205 → 197 | 52.23 → **52.35** | **8.82** |
| meshHeavy | 10,000 | 372.0 → **365.3** | 345.4 | 10,727 (2,581) | 22,587 (2,667) | 225 → 224 | 53.08 → **52.50** | **14.55** |

### Document meshes off the main actor (meshHeavy)

| objects | load ms (meshes built on main) | `prepare` ms (off main, wall) | load ms after `prepare` |
|---:|---:|---:|---:|
| 500 | 45.2 | 70.2 | 38.6 |
| 2,000 | 99.2 | 90.9 | 92.9 |
| 10,000 | 365.3 | 211.9 | 361.1 |

Store cost for comparison (`DocumentStore.apply`, no renderer): single move 0.003 ms; 120-sample drag 0.5, 0.6, 0.7, 1.3, 1.4 ms.


Frame time with default options is unchanged within noise. Beams went from one merged mesh to a few
instanced buckets, so they cost the same to draw. The frame-time gain needs `instancing`.

### What each fix moved

| Fix (commit) | Columns it moves |
|---|---|
| Beams recomputed only for dirty nodes, from entity transforms, so there is no `worldTransforms()` or `visibleSceneNodeIDs()` pass per change (`e8f12d2`) | single move, all drags |
| Instanced beams: a moved fixture rewrites only its instance slots instead of regenerating one merged mesh of every beam (`e8f12d2`) | single move, all drags; the beam share of the frame |
| Table edits re-key only nodes that use a changed class, material, mesh, symbol or fixture type (`e8f12d2`) | class colour edit, unrelated material add |
| `prepare(_:)` builds document meshes off the main actor (`76b3a89`) | meshHeavy load after `prepare` |
| Opt-in product instancing (`5f6bb6b`) | model entities, mesh parts, frame time with instancing |

The remaining class-edit cost is real work: about 2,000 hoists are rebuilt at 10,000 truss-heavy objects.
At 10,000 objects, about 0.4 µs per node is left in a table edit (the "does this node use a changed
entry" scan) and about 0.45 ms per drag sample. The drag sample cost is mostly RealityKit transform
writes and the instance-slot writes for the span's handful of fixtures.

## Instancing and level of detail (probe)

Each variant was rendered at the same fixed camera. "Pixels differing" compares a 960 × 540 capture with
the current entity rendering.

| profile | objects | variant | draw entities | triangles | frame ms (p90) | pixels differing from current |
|---|---:|---|---:|---:|---:|---:|
| fixtureHeavy | 2000 | entities (current) | 2009 | 572176 | 12.18 (14.38) | – |
| fixtureHeavy | 2000 | entities, no collision/input/hover | 2009 | 572176 | 11.35 (13.08) | – |
| fixtureHeavy | 2000 | flattened entities (no hierarchy) | 2009 | 572176 | 11.07 (12.33) | – |
| fixtureHeavy | 2000 | instanced by mesh + materials | 116 | 572176 | 2.76 (3.17) | 0.000 % |
| fixtureHeavy | 2000 | fixtures as boxes (LOD bound) | 2009 | 249884 | 8.04 (8.57) | – |
| fixtureHeavy | 2000 | fixtures > 53 m (median) as boxes | 2009 | 411180 | 10.05 (12.14) | – |
| fixtureHeavy | 2000 | instanced + fixtures as boxes | 81 | 249884 | 2.37 (2.80) | – |
| fixtureHeavy | 2000 | empty scene | 0 | 0 | 1.20 (1.36) | – |
| mixed | 2000 | entities (current) | 2139 | 513348 | 11.46 (13.77) | – |
| mixed | 2000 | entities, no collision/input/hover | 2139 | 513348 | 10.05 (11.86) | – |
| mixed | 2000 | flattened entities (no hierarchy) | 2139 | 513348 | 9.97 (11.68) | – |
| mixed | 2000 | instanced by mesh + materials | 86 | 513348 | 2.31 (2.61) | 0.000 % |
| mixed | 2000 | fixtures as boxes (LOD bound) | 2139 | 373456 | 9.25 (10.48) | – |
| mixed | 2000 | fixtures > 69 m (median) as boxes | 2139 | 443536 | 10.27 (12.43) | – |
| mixed | 2000 | instanced + fixtures as boxes | 51 | 373456 | 2.05 (2.33) | – |
| mixed | 2000 | empty scene | 0 | 0 | 1.21 (1.37) | – |
| fixtureHeavy | 10000 | entities (current) | 10009 | 2864412 | 56.32 (60.29) | – |
| fixtureHeavy | 10000 | entities, no collision/input/hover | 10009 | 2864412 | 53.23 (57.64) | – |
| fixtureHeavy | 10000 | flattened entities (no hierarchy) | 10009 | 2864412 | 54.66 (57.76) | – |
| fixtureHeavy | 10000 | instanced by mesh + materials | 350 | 2864412 | 6.24 (7.09) | 0.000 % |
| fixtureHeavy | 10000 | fixtures as boxes (LOD bound) | 10009 | 1252280 | 40.25 (43.35) | – |
| fixtureHeavy | 10000 | fixtures > 183 m (median) as boxes | 10009 | 2058452 | 49.05 (52.91) | – |
| fixtureHeavy | 10000 | instanced + fixtures as boxes | 315 | 1252280 | 5.30 (6.18) | – |
| fixtureHeavy | 10000 | empty scene | 0 | 0 | 1.36 (1.66) | – |
| mixed | 10000 | entities (current) | 10722 | 2573544 | 73.22 (98.12) | – |
| mixed | 10000 | entities, no collision/input/hover | 10722 | 2573544 | 54.06 (60.72) | – |
| mixed | 10000 | flattened entities (no hierarchy) | 10722 | 2573544 | 56.73 (74.04) | – |
| mixed | 10000 | instanced by mesh + materials | 187 | 2573544 | 4.65 (5.76) | 0.000 % |
| mixed | 10000 | fixtures as boxes (LOD bound) | 10722 | 1873544 | 48.80 (55.51) | – |
| mixed | 10000 | fixtures > 268 m (median) as boxes | 10722 | 2223612 | 51.48 (56.62) | – |
| mixed | 10000 | instanced + fixtures as boxes | 152 | 1873544 | 3.42 (4.00) | – |
| mixed | 10000 | empty scene | 0 | 0 | 1.14 (1.40) | – |


**Reading.**

- **Entity count drives the frame time.** Removing collision, input and hover components gives 5–12 %. Flattening the hierarchy gives about the same. Collapsing entities that share a mesh and material list into `MeshInstancesComponent`s gives 9–15×.
- **Instancing is justified.** The picture is identical (0.000 % of pixels differ).
- **LOD is not justified on the Mac.** Even all fixtures as boxes saves only 20–35 %, and boxes beyond the median distance save 10–17 %. On top of instancing, boxes add 11–26 %. The 73 ms mixed-10,000 baseline row in the probe is a noisy run; the matrix measured 52 ms. Re-check on device: Vision Pro draws in stereo at a higher resolution, so triangles may matter more there.

## What still needs Vision Pro measurements

- **Frame time** at 90 Hz in the immersive space: 500, 2,000 and 10,000 objects, with and without `instancing`, from a standing viewpoint and from above.
- **`MeshInstancesComponent` on visionOS 26.** Beams always use it now; products use it with `instancing`. R-06 flagged forum reports about its maturity. This environment has no visionOS runtime, so instanced rendering is verified only on macOS (offscreen renders match the entity renders pixel for pixel).
- **Hover with `instancing`.** The `content` entity keeps its collision and `HoverEffectComponent` but has no model, so the gaze highlight probably shows nothing. Decide whether to keep instancing off, accept that, or draw a hover proxy.
- **Beams without depth writes over passthrough:** how they look and how they sort.
- **Build and edit times on the M2.** Mac numbers are probably 1.5–2× faster.
- **Memory on device.** Mac `phys_footprint` is about 20 MB per 1,000 objects.
- **Thermal throttling** during a long session at 10,000 objects.

## Recording device numbers

The benchmark executable runs only on the Mac. On the headset, measure the app with Instruments:

1. **Get a stress document into the app.** The app does not use `DocumentRenderer` yet, and has no debug hook for this. Until the app card adds one, a debug-only command can do:
   ```swift
   store.replaceDocument(try StressDocuments.make(.mixed, objects: 2_000))  // .trussHeavy, .fixtureHeavy, .meshHeavy; 500 / 2_000 / 10_000
   ```
   Alternatively, save one from a Mac test or playground with the F-03 writer (`VStageWriter`) and open the `.vstage` file.
2. **Profile.** In Xcode, choose Product → Profile on the device (release build) with the **RealityKit Trace** template, and add the **Points of Interest** instrument.
3. **Read the renderer's signposts** (subsystem `WeProds.VisionStage`, category Points of Interest):
   - `DocumentBuild`: full build. Its message gives the node count.
   - `DocumentUpdate`: each incremental change. A drag shows one per sample.
   - `DocumentPrepare`: `prepare(_:)`, if the app calls it.
4. **Read the frame numbers.** RealityKit Trace shows frame time, GPU time, draw calls and entity counts. Record the median and p90 over 10 seconds while standing still at a fixed spot, and again while dragging a truss span with fixtures for about 2 seconds.
5. **Repeat with `RenderOptions(instancing: true)`.** Check that hover still works.
6. **Add the numbers** to a "Vision Pro" table below, in the same columns as above. Also note:
   - the visionOS version;
   - the device;
   - whether passthrough or a full space was used.

### Vision Pro (to be recorded)

| profile | objects | build ms | drag sample ms | frame ms (p90), entities | frame ms (p90), instancing | notes |
|---|---:|---:|---:|---:|---:|---|
| mixed | 500 | | | | | |
| mixed | 2,000 | | | | | |
| fixtureHeavy | 10,000 | | | | | |

## Open performance risks

- **Full build is about 35 µs per object on the main actor** (10,000 objects: 0.35–0.42 s). Entity creation can't leave the main actor. Options:
  - build in slices across frames;
  - build only what is near the camera first;
  - with instancing, skip content entities for nodes nobody can pick.
- **Imports through `apply` still build meshes on the main thread** unless the app awaits `prepare(newDocument)` before applying the import command.
- **Mesh-table edits** still rebuild every node that uses a changed mesh. A big venue replacement rebuilds its collision asynchronously, as before.
- **Symbol content is not instanced.** Instances clone a template's entities, so a document made mostly of symbol instances keeps one entity per part.
- **Beams of fixtures inside symbols are still not drawn** (an F-07 limitation).
- **A class colour edit rebuilds every member's content.** Each rebuild creates one product spec and mesh per new accent colour. This is fine for colours, but not for a per-node continuous parameter drag (for example, a width drag at 10,000 nodes).
- **Device frame time is unknown.** On the Mac, 10,000 objects without instancing already miss 90 Hz by 5×. On device, assume `instancing` is required above about 1,000 objects until it is measured.
