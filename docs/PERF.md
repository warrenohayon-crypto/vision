# Performance baseline (F-10)

Measured on the Mac with the renderer package's benchmark. The Vision Pro numbers are still to be
recorded by a person (see [Recording device numbers](#recording-device-numbers)).

## Summary

- **An edit's cost no longer grows with the document.** Before, every edit walked the whole document
  in two places: the renderer rebuilt all beams, and the store copied its node table because the
  renderer held a second reference to the document. Both are gone.
  - **One transform change:** about 0.01 ms of renderer time at 500, 2,000 and 10,000 objects alike.
    Before, it was 0.8–1.5 ms at 500 objects and 12–21 ms at 10,000.
  - **Truss-span drag at 10,000 objects, end to end:** store plus renderer, 120 samples, 0.03–0.05 ms per
    sample. Before, it was 13–22 ms per sample, which is longer than a 90 Hz frame (11.1 ms) on its own.
  - **Focus-point and deck drags:** at most 6–7 ms over 120 samples at every size. Before, they took
    1.5–2.8 s at 10,000 objects.
- **Unrelated table edits no longer re-key every node.** At 10,000 objects, adding an unused material
  went from 24–48 ms to 4–6 ms, and no node is re-keyed (a guard test checks `lastUpdateKeyChecks == 0`).
- **Instancing is justified; LOD is not.**
  - **Instancing:** frame time at the fixed camera depends on the number of model entities, not on
    triangles. Drawing repeated products as GPU instances gives a pixel-identical picture. At 10,000
    objects it cuts the Mac frame time from 51–73 ms to 10–20 ms in this run (5–15 ms in quieter runs on the same
    machine). At 2,000 objects it goes from 11–16 ms to 4–8 ms.
  - **Off by default:** instancing ships as the opt-in `RenderOptions.instancing`, so the app's frame
    time does not change until it is turned on (see [risks](#open-performance-risks)).
  - **LOD:** a fixture-box level of detail saves only 20–35 % alone and 11–26 % on top of instancing.
- **Building document meshes off the main actor helps only a little.**
  - **Where it helps:** `prepare(_:)` takes the 100k-triangle venue mesh off the main actor, saving
    about 6–7 ms of main-thread load at 500 objects.
  - **Where the time goes:** entity creation dominates the full build, at about 35–45 µs per object, and
    must stay on the main actor.
  - **Not measured:** how much of the `prepare` wall time blocks the main thread (see the
    [prepare table](#document-meshes-off-the-main-actor-meshheavy)).
  - **App work needed:** the app must call `prepare(_:)`; nothing changes until it does.
- **Full build time: no consistent change.** It is about 35–40 ms at 500 objects, 80–145 ms at 2,000
  and 330–600 ms at 10,000 across all runs and versions. Differences between versions are up to ±20 %,
  and they flip direction from one check to the next (see [Statistics](#statistics)).
- **Possible frame-time regression with default options (unresolved).** At 2,000 objects, fixtureHeavy
  measured 16.6 ms after vs 13.7 ms before in an alternating re-check.
  - **Other profiles:** mixed and meshHeavy moved by 2–5 %, inside the noise.
  - **Suspect:** beams. fixtureHeavy has the most of them, and beams now use instancing and no longer
    write depth.
  - **Not settled:** a with/without-beams check (`--no-beams`) was too noisy on this loaded machine.
    Before: 13.8 ms with beams, 13.8 ms without. After: 15.4 ms with beams, 14.5 ms without.
  - **What it needs:** a quiet machine or the device; see [risks](#open-performance-risks).

## Method

**Machine.**
- **Hardware and tools:** Apple M4, 24 GB, macOS 26.6.2 (25G83), Xcode 26.6, Swift 6.2, release build
  (`swift run -c release`), mains power.
- **No simulator:** there is no visionOS simulator runtime (`xcrun simctl list runtimes | grep -i vision`
  prints nothing; checklist H1), so there are no simulator numbers.
- **Background load:** the final matrix ran on a working desktop with a load average of about 4.
  - The runner waited until no compiler was busy before each run.
  - Other agents' builds and tests still overlapped some runs.
  - Edit timings are far above that noise; build and frame times are not (see [Statistics](#statistics)).

**Documents.** `StressDocuments.make(_:objects:)` (VisionStageCore) builds documents deterministically
from real catalog products. Each has exactly 500, 2,000 or 10,000 scene objects (nodes; groups and
focus points count).

| Profile | Content |
|---|---|
| `trussHeavy` | 62 % truss (3 m box-truss spans in rows of 8 at 8 m trim, a chain hoist under every other span), 12 % decks, 4 % misc, the rest fixtures |
| `fixtureHeavy` | 16 % truss, 6 % decks, 2 % misc, about 76 % fixtures |
| `mixed` | 25 % truss, 12 % decks, 8 % line arrays (hangs of 12), 14 % LED panels (walls of 16 × 8), 4 % barrier-symbol instances, 4 % misc, the rest fixtures |
| `meshHeavy` | like `mixed`, plus 12 % imported mesh objects: one ~97k-triangle venue shell and 24 shared ~3.9k-triangle props |

**Fixtures.**
- **Types:** moving heads, washes, pars, battens, strobes and blinders from the bundled catalog, with
  four gel colours and DMX patches.
- **Rigging:** fixtures hang as **children of truss spans** and aim at focus points (one per 25
  fixtures).
- **Depth:** truss rows keep going back, 2.5 m apart, so the 10,000-object grids are very deep.

**Benchmark.** `Packages/VisionStageRender/Sources/VisionStageBench` uses only the renderer's public
API. The same source, built with `-DBASELINE`, measured the F-07 renderer (commit `004b5e7`) in a
separate checkout. For each profile and size it measures:

- **Full build:** `load(document)` into a new renderer.
- **Edits, renderer time:** the store applies the command, and only `renderer.apply` is timed.
  - Single move: one leaf fixture.
  - 120-sample drags, one coalesced interaction each:
    - the truss span with the most children (it carries its fixtures);
    - a focus point (its fixtures re-aim);
    - a deck.
  - A class colour edit (the Hoist class).
  - Adding an unused material.
- **Edits, store time:** `DocumentStore.apply` for the same span drag, first with no renderer, then
  with a renderer loaded and applying each change. The second figure is what an app sees.
- **Scene:** entity count, model entities, unique meshes and mesh parts (a draw-call proxy).
- **Memory:** `phys_footprint` after one build, minus the footprint with the document and RealityKit
  already loaded, measured in a child process.
- **Frame time:** an offscreen `RealityRenderer` at 1920 × 1080 with additive beams prepared.
  - **Scene:** one directional light; a fixed camera at front of house, 6 m right, 6 m up and 26 m from
    the stage.
  - **Timing:** from `updateAndRender` to its completion callback. This includes RealityKit's CPU update
    and the GPU frame.
  - **Sessions:** each session renders 10 warm-up frames, then 60 measured. The figure is the median of
    three fresh sessions.

<a id="statistics"></a>**Statistics.** Each number is the median of N runs after one discarded warm-up run.

- **N:** 5 at 500 and 2,000 objects, 3 at 10,000, and 15 for single moves.
- **Drags:** each run is 120 samples. There are 2 measured runs at 500 and 2,000 objects, but **only 1 at
  10,000**, so the 10,000-object drag figures are single runs. The per-sample figure is the median of
  the samples.
- **Interleaving:** before, after and after + instancing ran interleaved per size, so they saw the same
  machine state.
- **Noise:** under the background load, frame times and full builds vary by up to ±25 % between runs.
  For example, fixtureHeavy at 10,000 has a 708 ms build and a 157 ms p90 frame in the after column, and
  both are outliers, and so is its render-memory drop from 211 to 157 MB (it is not a saving).
- **Re-checks:** these alternate the versions run by run, so slow drift hits them equally.
  - **10,000-object builds** (`raw/build-check-10000.md`): the three versions came within ±10 % of each
    other, and instancing was the fastest. In the matrix, instancing was the slowest. The direction is
    unresolved.
  - **2,000-object frames and builds** (`raw/frame-check-2000.md`):
    - **Builds:** meshHeavy builds were equal (124.5 vs 123.2 ms). That means the matrix's 97 → 145 ms
      was noise. mixed was 13 % slower after.
    - **Frames:** fixtureHeavy frames were 22 % slower after (13.7 → 16.6 ms); the other profiles
      moved by 2–5 %.
  - **Beams on and off, fixtureHeavy at 2,000** (`raw/beam-check-2000.md`): inconclusive; see the
    [summary](#summary).
- **Earlier pass:** a pass on a quieter machine (`first-pass/`) gave the same picture.
  - It ran before the copy-on-write fix (`6f08008`), so its edit times still include about 0.45 ms per
    sample at 10,000 objects that the fix removed.
  - Its build and frame times are the less noisy ones.

**Raw output** (`docs/perf/`):

- `raw/before-*.{md,json}`, `raw/after-*.{md,json}`, `raw/instancing-*.{md,json}`: the final interleaved
  matrix (F-07 renderer; default options; `RenderOptions(instancing: true)`). The tables below come from
  these.
- `raw/build-check-10000.md`, `raw/frame-check-2000.md`, `raw/beam-check-2000.md`: the alternating
  re-checks.
- `first-pass/`: the earlier sequential pass (before `6f08008`).
- `probes.md`: the instancing and LOD experiments.

**Reproduce** (from `Packages/VisionStageRender`):

```sh
swift run -c release VisionStageBench --sizes 2000 --runs 5 --json after-2000.json
swift run -c release VisionStageBench --sizes 2000 --runs 5 --instancing
swift run -c release VisionStageBench --probe --profiles fixtureHeavy,mixed --sizes 2000,10000
swift run -c release VisionStageBench --profiles fixtureHeavy --sizes 2000 --no-beams   # beam share of the frame
# F-07 numbers: check out 004b5e7, copy in this Bench.swift and build with
#   swift build -c release -Xswiftc -DBASELINE
```

The full matrix takes about 8 minutes per mode, most of it at 10,000 objects.

## Results: before (F-07) → after (F-10)

### Edits (renderer time, ms)

"Drag end to end, per sample" is (store time with a renderer loaded + renderer time) / 120 for the span
drag. That is the cost one drag sample adds to a frame before RealityKit draws it.

| profile | objects | single move | span drag, 120 samples (per-sample median) | focus-point drag | deck drag | drag end to end, per sample (store + renderer) | class colour edit | unrelated material add |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 500 | 0.806 → **0.010** | 97.1 (0.807) → **1.34 (0.011)** | 96.2 → **6.74** | 97.2 → **0.826** | 0.856 → **0.017** | 4.41 → **3.82** | 1.35 → **0.366** |
| fixtureHeavy | 500 | 1.23 → **0.009** | 150.1 (1.23) → **2.91 (0.024)** | 157.5 → **6.24** | 154.0 → **0.941** | 1.30 → **0.031** | 3.05 → **1.30** | 1.86 → **0.229** |
| mixed | 500 | 1.25 → **0.010** | 135.9 (1.06) → **1.61 (0.013)** | 315.5 → **5.54** | 366.8 → **0.780** | 1.19 → **0.019** | 3.73 → **1.71** | 1.91 → **0.214** |
| meshHeavy | 500 | 1.54 → **0.009** | 179.8 (1.22) → **1.94 (0.015)** | 184.8 → **5.25** | 164.8 → **0.807** | 1.57 → **0.022** | 3.35 → **1.29** | 1.81 → **0.220** |
| trussHeavy | 2,000 | 2.38 → **0.009** | 312.9 (2.57) → **1.29 (0.010)** | 346.7 → **6.08** | 328.2 → **0.695** | 2.79 → **0.018** | 19.2 → **12.8** | 5.81 → **0.713** |
| fixtureHeavy | 2,000 | 4.53 → **0.011** | 533.4 (4.44) → **3.09 (0.025)** | 532.3 → **6.45** | 533.0 → **0.924** | 4.64 → **0.034** | 11.7 → **4.77** | 6.71 → **1.09** |
| mixed | 2,000 | 3.19 → **0.011** | 403.4 (3.35) → **1.67 (0.013)** | 331.4 → **6.44** | 334.1 → **0.852** | 3.56 → **0.022** | 10.5 → **6.71** | 4.75 → **0.845** |
| meshHeavy | 2,000 | 2.74 → **0.013** | 333.4 (2.75) → **2.59 (0.021)** | 331.8 → **7.01** | 333.2 → **1.07** | 2.94 → **0.031** | 10.7 → **7.04** | 5.03 → **1.04** |
| trussHeavy | 10,000 | 12.4 → **0.009** | 1483.0 (12.3) → **1.23 (0.010)** | 1482.2 → **5.66** | 1488.4 → **0.759** | 13.2 → **0.028** | 92.0 → **65.8** | 23.7 → **3.87** |
| fixtureHeavy | 10,000 | 21.2 → **0.011** | 2572.2 (21.4) → **3.48 (0.028)** | 2822.3 → **6.26** | 2788.8 → **0.753** | 22.3 → **0.046** | 63.1 → **24.8** | 38.3 → **4.69** |
| mixed | 10,000 | 17.0 → **0.009** | 1711.7 (14.1) → **1.64 (0.013)** | 2409.1 → **5.71** | 2438.2 → **1.04** | 15.1 → **0.030** | 89.2 → **43.1** | 47.7 → **6.10** |
| meshHeavy | 10,000 | 18.4 → **0.012** | 2019.9 (16.7) → **2.08 (0.017)** | 2062.4 → **5.77** | 2270.6 → **0.714** | 17.8 → **0.034** | 62.9 → **27.4** | 27.3 → **4.39** |

### Store time during a span drag (ms, 120 samples)

The F-07 renderer kept a reference to the last `StageDocument`. Each store edit then had to copy the
document's node table before changing it, which costs about 0.8 ms per edit at 10,000 objects.
`6f08008` keeps only the tables the renderer diffs against, so the store mutates in place again.

| profile | objects | store-only drag, 120 samples | store drag with a renderer loaded: before → after |
|---|---:|---:|---:|
| trussHeavy | 500 | 0.638 | 5.59 → **0.734** |
| fixtureHeavy | 500 | 0.558 | 6.12 → **0.770** |
| mixed | 500 | 0.612 | 7.10 → **0.676** |
| meshHeavy | 500 | 0.605 | 8.73 → **0.751** |
| trussHeavy | 2,000 | 0.662 | 21.5 → **0.919** |
| fixtureHeavy | 2,000 | 0.886 | 23.2 → **1.01** |
| mixed | 2,000 | 0.764 | 23.7 → **0.998** |
| meshHeavy | 2,000 | 0.931 | 19.3 → **1.17** |
| trussHeavy | 10,000 | 1.29 | 99.1 → **2.09** |
| fixtureHeavy | 10,000 | 1.37 | 108.4 → **2.03** |
| mixed | 10,000 | 1.81 | 99.0 → **1.93** |
| meshHeavy | 10,000 | 1.27 | 116.5 → **1.96** |

### Build, scene and frame

| profile | objects | full build ms | build ms, instancing | model entities (instancing) | mesh parts drawn (instancing) | render MB | frame ms (p90), entities | frame ms (p90), instancing |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 500 | 33.2 → 35.5 | 36.9 | 509 (58) | 1,077 (133) | 10 → 10 | 5.19 (6.38) → 6.20 (8.27) | **2.14 (2.38)** |
| fixtureHeavy | 500 | 34.2 → 39.4 | 32.4 | 509 (72) | 1,319 (156) | 11 → 10 | 5.50 (6.70) → 5.28 (6.77) | **2.13 (2.41)** |
| mixed | 500 | 40.0 → 35.2 | 33.6 | 531 (112) | 1,176 (193) | 10 → 10 | 7.96 (9.49) → 4.28 (6.32) | **1.95 (2.18)** |
| meshHeavy | 500 | 96.9 → 49.3 | 45.4 | 530 (171) | 1,117 (252) | 33 → 34 | 8.20 (10.57) → 4.94 (6.80) | **2.95 (3.30)** |
| trussHeavy | 2,000 | 80.6 → 80.2 | 92.0 | 2,009 (74) | 4,295 (158) | 38 → 37 | 14.08 (16.77) → 11.21 (13.50) | **3.81 (4.66)** |
| fixtureHeavy | 2,000 | 115.5 → 84.1 | 94.7 | 2,009 (116) | 5,261 (200) | 40 → 38 | 13.79 (16.23) → 16.33 (18.46) | **5.24 (6.58)** |
| mixed | 2,000 | 96.5 → 100.2 | 131.2 | 2,139 (313) | 4,743 (399) | 40 → 38 | 11.56 (14.02) → 16.09 (17.99) | **4.92 (6.16)** |
| meshHeavy | 2,000 | 97.1 → 144.6 | 167.5 | 2,142 (553) | 4,506 (639) | 65 → 64 | 11.87 (13.80) → 15.31 (17.59) | **8.09 (9.70)** |
| trussHeavy | 10,000 | 341.1 → 330.9 | 423.7 | 10,009 (142) | 21,451 (226) | 192 → 187 | 51.19 (52.38) → 53.09 (56.82) | **10.14 (16.11)** |
| fixtureHeavy | 10,000 | 354.9 → 707.8 | 560.6 | 10,009 (350) | 26,291 (434) | 211 → 157 | 63.40 (66.62) → 71.01 (156.96) | **12.42 (16.57)** |
| mixed | 10,000 | 410.6 → 413.4 | 576.8 | 10,722 (1,374) | 23,780 (1,460) | 203 → 196 | 57.49 (62.85) → 72.60 (78.34) | **19.96 (21.62)** |
| meshHeavy | 10,000 | 384.5 → 456.3 | 600.4 | 10,739 (2,581) | 22,587 (2,667) | 226 → 224 | 53.18 (56.09) → 64.96 (75.79) | **18.25 (23.38)** |

- **Default options:** most rows are higher after than before, including all four at 10,000 objects.
  The alternating re-check confirms that only for fixtureHeavy at 2,000 (+22 %), so treat it as a
  possible regression (see the [summary](#summary) and [risks](#open-performance-risks)). Beams went from
  one merged mesh per colour to a few instanced buckets that no longer write depth.
- **Instancing:** the frame-time gain needs `instancing`. With it, 10,000 objects draw 226–2,667 mesh
  parts instead of 21,000–26,000.
- **Build time:** within noise, and so is instancing's effect on it (see
  [Statistics](#statistics)).

### Document meshes off the main actor (meshHeavy)

| objects | load ms, before | load ms, after (meshes built on main) | `prepare` ms (wall) | load ms after `prepare` |
|---:|---:|---:|---:|---:|
| 500 | 96.9 | 49.3 | 76.5 | 42.9 |
| 2,000 | 97.1 | 144.6 | 123.1 | 137.2 |
| 10,000 | 384.5 | 456.3 | 242.7 | 455.8 |

- **Small documents:** at 500 objects, `prepare` takes the venue shell's mesh build (about 6–7 ms) off
  the main thread. The first pass agrees: 45.2 → 38.6 ms.
- **Large documents:** at 2,000 and 10,000 objects the saving is lost in the build noise, and entity
  creation dominates.
- **Wall time:** `prepare` is wall time and includes main-actor hops. How much of it blocks the main
  thread was **not measured**; use the `DocumentPrepare` signpost on device.
- **Before column:** the 96.9 ms "before" load at 500 objects is an outlier from this run; the first
  pass measured 45.4 ms.

### What each fix moved

| Fix (commit) | Columns it moves |
|---|---|
| Beams recomputed only for dirty nodes, from entity transforms. No `worldTransforms()` or `visibleSceneNodeIDs()` pass per change (`e8f12d2`) | single move, all drags |
| Instanced beams: a moved fixture rewrites only its instance slots instead of regenerating one merged mesh of every beam (`e8f12d2`) | single move, all drags; the beam share of the frame |
| Focus-point reverse index: a focus drag re-aims only the fixtures aimed at it (`e8f12d2`) | focus-point drag |
| Table edits re-key only nodes that use a changed class, material, mesh, symbol or fixture type (`e8f12d2`) | class colour edit, unrelated material add |
| `prepare(_:)` builds document meshes off the main actor (`76b3a89`) | meshHeavy load after `prepare` |
| Opt-in product instancing (`5f6bb6b`) | model entities, mesh parts, frame time with instancing |
| The renderer no longer retains the document, so the store's copy-on-write stops copying the node table on every edit (`6f08008`) | store drag with a renderer loaded, drag end to end |

**What is left of an edit.**
- **Class edits:** the remaining cost is real work; about 2,000 hoists are rebuilt at 10,000
  truss-heavy objects.
- **Drags:** a span-drag sample costs 0.01–0.03 ms of renderer time. That is RealityKit transform
  writes plus the instance-slot writes for the span's handful of fixtures, and it does not depend on
  document size.
- **Focus-point drags:** about 0.05 ms per sample, because roughly 25 fixtures re-aim.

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

- **Frame time** at 90 Hz in the immersive space, from a standing viewpoint and from above:
  - 500, 2,000 and 10,000 objects;
  - with and without `instancing`.
- **`MeshInstancesComponent` on visionOS 26.**
  - **Beams always use it now**, with no fallback; products use it only with `instancing`.
  - **Maturity:** R-06 flagged forum reports about it.
  - **Verified on macOS only:** this environment has no visionOS runtime. There, offscreen renders match
    the entity renders pixel for pixel. This is the first thing to check on device.
- **Hover with `instancing`.** The `content` entity keeps its collision and `HoverEffectComponent` but
  has no model, so the gaze highlight probably shows nothing. Decide whether to:
  - keep instancing off;
  - accept that;
  - or draw a hover proxy.
- **Beams without depth writes over passthrough:** how they look and how they sort.
- **`prepare(_:)` main-thread time** on device (`DocumentPrepare` signpost against the main-thread
  hitches around it).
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

- **Possible beam frame-time regression with default options.** fixtureHeavy at 2,000 objects
  re-measured at +22 % (13.7 → 16.6 ms). Beams are the suspect, through instancing overhead or more
  blended overdraw now that they don't write depth.
  - **To settle it on a quiet machine:** run
    `VisionStageBench --profiles fixtureHeavy --sizes 2000 [--no-beams]` against the `-DBASELINE` build.
  - **Fallback if confirmed:** a merged mesh per bucket, rebuilt only when that bucket changes. It also
    covers the next risk.
- **Beams depend on `MeshInstancesComponent` with no fallback.** If it misbehaves on visionOS 26, no
  beams are drawn. A fallback is cheap to add: one merged mesh per bucket, rebuilt only when that
  bucket's slots change.
- **Device frame time is unknown.** On the Mac, 10,000 objects without instancing miss 90 Hz by about
  5×. On device, assume `instancing` is required above about 1,000 objects until it is measured.
  Instancing is off by default because of the hover question above.
- **Full build is about 35–45 µs per object on the main actor** (330–460 ms at 10,000 objects).
  - **The constraint:** entity creation can't leave the main actor.
  - **Options:**
    - build in slices across frames;
    - build what is near the camera first;
    - with instancing, skip content entities for nodes nobody can pick.
- **Imports through `apply` still build meshes on the main thread** unless the app awaits
  `prepare(newDocument)` before applying the import command.
- **Mesh-table edits** still rebuild every node that uses a changed mesh. A big venue replacement
  rebuilds its collision asynchronously, as before.
- **Symbol content is not instanced.** Instances clone a template's entities, so a document made mostly
  of symbol instances keeps one entity per part.
- **Beams of fixtures inside symbols are still not drawn** (an F-07 limitation).
- **A class colour edit rebuilds every member's content.** Each rebuild creates one product spec and
  mesh per new accent colour. This is fine for colours, but not for a per-node continuous parameter drag
  such as a width drag at 10,000 nodes.

## Behaviour and API changes from F-10

- **Beams no longer write depth.** Overlapping cones now blend the same way whatever order they are
  drawn in. Before, the result depended on draw order and was not stable under partial updates.
  Solid objects still hide beams behind them.
- **`DocumentRenderer.document` no longer stores the document.** Storing it is what caused the
  copy-on-write.
  - **What it returns now:** a computed property that reads the attached store's current document; the
    store is held weakly. Code that uses `attach(to:)`, as the app does, sees the same value as before.
  - **Direct `load`/`apply` use:** it returns `nil` when the renderer is driven with `load` and `apply`
    directly. In that case `isLoaded` says whether a document was built.
- **Test rewrite:** the F-07 test `beamsAreMergedPerColour` became `beamsAreInstancedPerColour`.
- **New API:** `RenderOptions.instancing` (off by default), `prepare(_:)`, `instancedNodeCount`, and
  the statistics `lastUpdateKeyChecks` and `lastUpdateBeamNodes`.

## CORE-01: bulk inserts into symbols and nodes, and `validate()`

**Problem.** Inserting under a symbol or a node edited a copy of the symbol or node and wrote it back.
The child list then had two owners, so every insert copied the whole list, and building one big block
was quadratic. Undo was worse: each removal scanned the list from the front (`firstIndex`, then
`removeAll`), so undoing the import of a 150,000-line block took 81–155 s. The import merge and
its undo used the same paths. `validate()` sorted the node structs, and every ID comparison built two
UUID strings.

**Measured with** `DXF_PERF=1 swift test -c release --no-parallel --filter DXFPerformance` in
`Packages/VisionStageInterchange`, on the Mac described in [Method](#method). The test has three cases:

- **flat:** 150,000 LINEs and 50,000 3DFACEs in model space. This is the old test; it is 18 MB, and
  the 3DFACEs are batched into 5 nodes.
- **one block:** the same 150,000 LINEs inside one named block, placed once (11.5 MB).
- **nested blocks:** 2,000 LINEs in block A, 2,000 INSERTs of A in block B, and B placed once (4,001
  nodes).

For each case it times:

- the import;
- `ImportFinisher.finish`, which includes one `validate()`;
- a second, separate `validate()`;
- the `ImportMergeCommand` into an empty document;
- the undo of that merge, then its redo.

**Runs.** "Before" is commit `9b7405c` (the test only), run in a separate checkout. "After" is
`f0329e5`. All figures are seconds, as the median of the runs at a load average of about 3–4:

- **Before:** one run at that load. The extended test (with undo) ran twice more under heavier load
  (5–16), and those runs were 1.2–1.8× slower.
- **After:** three runs.
- **Final commit (`removeChild` work probe, walk budget fix):** spot-checked with two runs at a load of
  6–13. Undo was 0.31–1.18 s and merge 0.39–1.77 s, in line with the after runs given the load; no
  step returned to the before figures.

| Case | Step | Before | After |
|---|---|---:|---:|
| flat | import | 0.65 | 0.66 |
| flat | finisher (incl. validate) | 1.33 | 0.53 |
| flat | validate | 1.07 | 0.27 |
| flat | merge | 0.64 | 0.53 |
| flat | undo merge | **81.2** | 0.23 |
| flat | redo merge | 0.56 | 0.49 |
| one block | import | **3.13** | 0.55 |
| one block | finisher (incl. validate) | 1.28 | 0.39 |
| one block | validate | 1.20 | 0.33 |
| one block | merge | **2.88** | 0.31 |
| one block | undo merge | **85.4** | 0.25 |
| one block | redo merge | **2.65** | 0.27 |
| nested blocks | import | 2.18 | 0.67 |
| nested blocks | finisher | 1.32 | 1.39 |
| nested blocks | merge | 0.01 | 0.01 (0.71 when A merges first) |

**The one-block file now imports and merges as fast as the flat one.** The undo of a 150,000-node
merge went from 81–155 s to a quarter of a second.

**Flat undo was quadratic too.** The scene list was edited in place, but each removal still scanned
it from the front.

**Raw runs**

| Commit | Load | Case | import | finisher | validate | merge | undo | redo |
|---|---|---|---:|---:|---:|---:|---:|---:|
| Before | 3.8 | flat | 0.646 | 1.334 | 1.065 | 0.639 | 81.166 | 0.564 |
| Before | 3.8 | one block | 3.126 | 1.281 | 1.195 | 2.883 | 85.409 | 2.649 |
| Before | 3.8 | nested | 2.177 | 1.322 | 0.030 | 0.009 | 0.036 | 0.008 |
| Before, heavier load | 5–16 | flat | 0.876–0.980 | 1.691–1.984 | 1.610–1.728 | 0.757–0.919 | 111.6–149.3 | 0.666–0.717 |
| Before, heavier load | 5–16 | one block | 3.823–4.315 | 1.505–2.669 | 1.438–4.111 | 3.494–6.097 | 112.8–155.2 | 3.332–4.279 |
| After | 2.7–4.0 | flat | 0.641–0.669 | 0.526–0.540 | 0.264–0.267 | 0.520–0.529 | 0.227–0.237 | 0.483–0.492 |
| After | 2.7–4.0 | one block | 0.548–0.560 | 0.377–0.403 | 0.312–0.338 | 0.308–0.329 | 0.245–0.247 | 0.272–0.280 |
| After | 2.7–4.0 | nested | 0.656–0.678 | 1.363–1.407 | 0.007 | 0.007–0.008 | 0.005–0.006 | 0.007 |

**The nested merge figure depends on ID order.** Symbols merge in ID order, and the IDs come from the
file name and the handles.

- **In the perf test,** B's instances go in while A is still empty, so the merge costs nothing.
- **With A merged first** (the same file under another name), the merge takes 0.71 s after the fix:
  the symbol-cycle check below.

### CORE-01: what each fix moved

- **Child-list copies.** `IDTable.modify(_:_:)` edits a node or symbol in place. `insert`,
  `insertSubtree` and `moveNode` read only the sibling count, so no second reference is left on the
  list.
  - **Effect:** one-block import 3.1 → 0.55 s, merge 2.9 → 0.3 s, redo 2.6 → 0.27 s.
  - **Debug builds:** even scene inserts copied the list there, because the local `siblings` array
    lived to the end of the function.
- **Removal from the end.** A child is removed by searching from the end. Undoing an append therefore
  costs O(1). Undo of a 150k-node merge: 81–85 s → 0.25 s.
- **`validate()`**
  - **Node container:** each node's container comes from the tree walk. Before, each node walked its
    parent chain.
  - **Symbol nesting:** checked on a symbol graph built in one pass. Before, there was one content walk
    per symbol.
  - **Sorting:** IDs are sorted instead of node structs.
  - **ID comparison:** `StageID.<` compares the UUID bytes; it does not build strings.
  - **Effect:** validate 1.07–1.20 → 0.27–0.33 s.
  - **Where the remaining time went:** with the byte comparison already in place, `nodes.sortedByID`
    alone still took 0.95 s for 150k nodes. That time is in moving the large `StageNode` values, since
    sorting only the IDs took 0.08 s. How much the old string comparison cost on its own was not
    measured.
  - **Other uses:** `IDTable.sortedByID`, which encoding also uses, now sorts positions. It went from
    0.95 s to 0.2 s for 150k nodes.
- **Symbol-cycle check.** Inserting an instance of A into B walks A's content. The walk now runs
  without a visited set and without per-node sets, unless the content turns out not to be a tree. This
  case was measured in Core: 2,000 inserts of a 2,000-node block went from 1.2 s to 0.58 s. Nested
  import: 2.2 → 0.67 s.
- **Merge planner:** layer lookups by dictionary.

### Still open

- **The symbol-cycle check is O(instances × block size).** It runs on every insert into a symbol: each
  instance of A inserted into B walks A's content. At 2,000 × 2,000 that is 0.58 s in Core, 0.67 s for
  the nested DXF import and 0.71 s for its merge.
  - **Why it is not fixed:** the document keeps no reference index, so the walk is redone each time.
  - **How it could be made linear:** a per-symbol cache of direct references, kept out of `==` and
    `Codable`. That would mean writing both by hand instead of synthesizing them.
- **The nested-block finisher (1.4 s for 4,001 nodes) is unchanged.** Profiled:
  `DocumentBounds.sceneBounds` takes 1.68 s, `MeshRecentring` 0.0001 s and `validate()` 0.009 s.
  `sceneBounds` expands every instance down to its 4,000,000 lines. Caching each symbol's bounds would make it
  linear, but it would change the bounds of rotated instances: they would become the box around a
  transformed box.
- **Deleting many children from the front of one list is still O(n) per removal.** So is undoing such
  a delete, which re-inserts them at the front. This is inherent to array child lists. A front-first
  delete of 150k siblings would need a batch removal API.

**Guard test:** `BulkEditTests` (VisionStageCore) has no wall-clock thresholds.

- **Insert, merge and move:** for 2,000 inserts, composite-command inserts and moves into a scene, node
  or symbol parent, it counts how often the child list's storage moves. In-place growth moves it about
  12 times; a copy per edit moves it 2,000 times. The limit is 64.
- **Undo:**
  - The undo of those inserts must not move the storage at all.
  - It must examine at most 2 child entries per removal. This is counted through a task-local
    `WorkProbe`, so tests running in parallel do not mix their counts.
  - A storage-move count alone cannot see the old undo cost: for the scene list, the old code removed
    in place but scanned from the front.
- **Red first:**
  - **Old code:** inserts and moves fail with 2,000 storage moves for every parent kind; undo fails for
    node and symbol parents.
  - **Front-first search:** about 2,000,000 entries are examined, so the work counter fails.
  - **Off-by-one in the symbol walk's budget:** the broken-list case fails.
- **Other checks:**
  - exact undo and redo;
  - removal indices;
  - `removeSymbol` with many roots;
  - that the byte order of IDs equals the upper-case UUID string order;
  - symbol cycles found from a decoded file;
  - the broken-child-list fallback, including a walk whose budget runs out with a root still left to
    visit.

### Behaviour and API changes from CORE-01

- **New API:** `IDTable.modify(_:_:) -> R?` edits an element in place and returns the closure's
  result. Internal helpers: `childCount(of:)`, `allSymbolsReachable()`,
  `forEachSymbolReference(of:_:)`, `forEachContentReference(of:seen:stack:_:)` and the test probe
  `WorkProbe`.
- **Unchanged:**
  - the Codable format and the order in saved files (`StageID.<` keeps the string order, as tested);
  - undo inverses and the order of validation issues.
- **Broken files only:** a child list that names the same child twice now loses only its last entry
  on removal; before, it lost every entry. Structurally built documents never have such lists, and
  `validate()` reports them as `duplicateChildEntry`.
- **`updateNode`** now checks only the symbol references an edit adds; the references it keeps were
  already accepted. A file that already contains a symbol cycle no longer makes unrelated kind edits
  inside that symbol throw.

## PERF-02: big 2D drawings in 3D and the plan, and parametric objects in MVR

Machine: the same Apple-silicon Mac as above, release builds, load average 3.5–5 during the runs
(other agents were building), so treat the timings as ±20 %. The work counters are exact.

### 3D: merged curve meshes (DXF import to first frame)

Harness: `CURVE_PERF=1 [CURVE_PERF_LINES=n] swift test -c release --filter CurveImportPerformance`
in `Packages/VisionStageMeshImport`. It writes a DXF of n LINEs (500 per row, 100 mm apart, 20 layers),
imports and finishes it, merges it into a store with a `DocumentRenderer` attached, then renders
offscreen with `RealityRenderer`: the first frame, a median of 20 more, and 20 single-line moves.
The baseline is commit 32b1698, the harness on the unchanged renderer.

| 150,000 lines | before (32b1698) | after |
|---|---|---|
| import + finish | 1.09 s | 1.08 s |
| merge + renderer build | 16.44 s | 1.28 s |
| first frame | 11.02 s | 0.024 s |
| **import to first frame** | **28.5 s** | **2.4 s** |
| frame (median) | 4,429 ms | 3.1 ms |
| entities | 450,003 | 44 (40 chunks) |
| move one line | 0.02 ms | 0.8 ms (one chunk rebuilt) |

At 50,000 lines it went from 7.25 s to 0.83 s (frame 472 ms → 2.2 ms); at 10,000 lines from 1.22 s
to 0.24 s (frame 92.9 ms → 2.0 ms).

**How.** A node that is free geometry with curves only and no children (DXF lines, polylines, arcs,
text-less drafting) gets no entity. `CurveBatchLayer` puts its segments in a bucket per
(layer, colour, line weight), split into chunks of at most 4,096 segments, one `LowLevelMesh` entity
per chunk (a three-sided tube per segment, unlit). An edit marks the chunks of the curves it touches
(moved ancestors, layer and class edits included) and the commit rebuilds only those.

- **Work counters** (`RenderStatistics`): `lastUpdateCurveNodes`, `lastUpdateCurveChunkBuilds`, and
  `lastUpdateCurveSegments`.
- **Guard tests** (`CurveBatchTests`):
  - one move rebuilds 1 node and 1 chunk of a 10,000-line drawing;
  - a table edit that does not concern curves rebuilds 0 chunks;
  - a class edit rebuilds only its 302 curves;
  - 60 random edits with undo match a fresh build.
- **Symbol templates** merge their curve content the same way, so a 5,000-line block is 2 entities,
  however many times it is placed.
- **Picking** runs on the CPU against the model-space segments (`pickCurve(rayOrigin:…)` and
  `pickCurve(near:)`); the Mac and iPad viewport use it. Chunks carry a box collision only so
  visionOS taps reach them; the tap is then resolved to a curve on the CPU.
- **Turning it off:** `RenderOptions.batchCurves = false` gives back one entity per curve node.

### Plan: incremental display list

Before, every edit rebuilt the whole display list off the main thread: 0.26 s for 150,000 lines
plus 1,000 texts. Each rebuild was then uploaded whole.

| 150,000 lines + 1,000 texts | rebuild | in-place update |
|---|---|---|
| move one line | 261 ms | 0.005 ms (median of 20) |
| move one line, through the app (`PlanSceneModel`) | 261 ms + 3.6 MB upload | 0.006 ms + 24-byte upload (0.001 ms) |
| move one line with a copy of the list alive elsewhere (copy-on-write) | | 2.9–3.1 ms |
| move 2,000 lines (the most done in place) | 261 ms | 7.9 ms |

Measured with `DRAFTING_PERF=1 swift test -c release` and these filters:
- `displayListFor150kLines` in `Packages/VisionStageCore`;
- `bigPlanEditInPlace` in `AppLogicTests`, the app path.

The copy-on-write row is why views now read the list through the model instead of keeping a copy.
Anything that keeps a `PlanDisplayList` alive across an edit pays about 3 ms on that edit.

**How.** `PlanDisplayList.update(_:change:objectCorners:)` redraws only what the change touched:
- added and changed scene nodes with their subtrees, and their ancestors (whether a node is
  purely 2D or a marker depends on its children);
- removed nodes;
- dimensions anchored on any of these, through a reverse map from anchor to dimension.

**Layout.**
- Items keep their indices.
- Content that still fits is overwritten in place; content that does not is appended. Either way
  the space it leaves becomes holes: degenerate strokes, zero-area triangles and empty texts, which
  draw nothing.
- Removed items become empty slots, reused first.
- The spatial index is updated cell by cell.
- The origin stays frozen.

**Work counters** (`lastUpdate`): nodes, items, segments, fills and texts written.

**When it rebuilds instead.** The update returns nil, and the model rebuilds in the background as
before, for:
- layer, class, symbol, unit, mesh and fixture-type edits;
- edits inside symbol content;
- a change of more than 2,000 nodes (about 5 µs each on the main thread);
- an empty list;
- content more than 2 km from the origin.

`Delta.wantsRebuild` asks for a background rebuild in two cases:
- holes pass half the list;
- the spatial index is outgrown: more than twice the items it was laid out for, or bounds well
  past its grid (for example, a drawing started from one line).

**App wiring.**
- `PlanSceneModel` follows the store's change events and folds them (`DocumentChange.formThen`).
  On the next request it updates the list on the main thread.
- `PlanRenderer.update(_:delta:)` copies only the changed ranges into buffers allocated with 25 %
  headroom. Moving a line copies 24 bytes, not the whole list (3.6 MB at 150,000 lines).
- `ViewportObjects.objectCorners(of:)` gives one node's box, so the full O(n) corner pass now runs
  only for full builds.
- Views read the list through the model instead of keeping copies.

**Guard tests.**
- `PlanDisplayListUpdateTests` (core):
  - 3 seeds × 150 random edits are checked against a fresh build after every step: moves, inserts,
    deletes, curve edits that grow and shrink, visibility, grouping, undo and redo, text edits and
    class edits. About 110 of the edits update in place and about 13 rebuild.
  - Every step also checks the slot, index and hole bookkeeping.
  - Exact counters for move, grow, delete with slot reuse, and an anchored dimension (2 nodes).
  - A child's edit redraws its parent's outline.
  - Far-away content and symbol-content edits rebuild: edit, insert, delete.
  - Holes and an outgrown index ask for a rebuild.
- `PlanRendererTests.editsUpdateTheListInPlaceAndUploadOnlyWhatChanged` (AppLogicTests):
  - the model does 1 build and then in-place updates;
  - the renderer copies 24 bytes and draws the same pixels as a full upload;
  - a class edit rebuilds.

**Known differences from a fresh build.**
- An item added by an update is drawn after the older ones, so a new 3D outline is not depth-sorted
  among them until the next rebuild.
- `bounds` only grows until the next rebuild.
- Object outlines come from the 3D renderer's selection bounds, which it builds synchronously from
  each node's own content. Only collision shapes load asynchronously, so an in-place update never
  reads a box that is still loading.

### MVR: parametric parameters survive a round trip

- **Export:** each parametric object is written as plain geometry. VisionStage also writes
  `<UserData><Data provider="VisionStage" ver="1">` with one entry per object UUID: type, parameters,
  catalog product and a digest of its geometry.
- **Import:** an object whose geometry still matches the digest gets its parameters back. It is not
  imported as a mesh with a warning, and `ReimportImpact` no longer counts it as a loss.
- **Other applications:** they see the geometry only, and keep the block.
- **Changed in another application:** an object whose geometry changed there keeps the file's
  geometry, with a note.
- **Other providers:** their blocks are kept as before.

### Still open (PERF-02)

- **visionOS taps** on merged curves are untested on a device. The chunk collision boxes may catch
  taps meant for objects behind them; picking then goes to the nearest curve within 2 cm.
- **Text annotations** are still one entity each in 3D.
- **Curve colour** in 3D now follows the layer colour when neither the curve nor its class has one,
  as in the plan.
- **Moving one curve** costs 0.8 ms in 3D (a 4,096-segment chunk rebuilt), up from 0.02 ms.
- **Merging** (`ImportMergeCommand`) is now about 0.5 s of the 1.28 s build at 150,000 lines.
- **Overwriting shared buffers:** `PlanRenderer.update` writes to buffers the GPU may still be
  reading for the previous frame. At worst one frame shows a mix of old and new segments.
