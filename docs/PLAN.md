# VisionStage: product plan

Version 2, 18 Dec 2026. This replaces the "pitch studio that sits next to Vectorworks" plan. The owner's direction:

> VisionStage must do the work of Vectorworks, not sit next to it. Everything runs in VisionStage: design, coding, encoding, rendering, adding anything to the stage, designing elements, free-form modeling. It combines what WYSIWYG, Vectorworks and AutoCAD do, and it should be the most powerful app for designing stages. It reads 3D files from all those apps, turns them into native VisionStage content, and exports the result.

The task breakdown is in [TASKS.md](TASKS.md). The three original reviews (Fable 5.2, Gemini 4 Neon, GPT-6.3 Astra) still hold for the code fixes in Phase 0.

## 1. What VisionStage becomes

**A complete stage-design suite, spatial first.** One app covers the whole job:

| Capability | Replaces work done today in |
|---|---|
| 2D drafting: plots, sections, dimensions, layers and classes, title blocks, PDF plots | AutoCAD, Vectorworks |
| 3D modeling: parametric stage objects (deck, truss, roof, screens, rigging) plus free-form modeling (extrude, sweep, loft, booleans, sculpting a mesh) | Vectorworks, AutoCAD, SketchUp |
| Lighting design: fixtures with real data (GDTF), focus, DMX patch and addressing ("encoding"), channel and address paperwork | Vectorworks Spotlight, WYSIWYG |
| Previsualization: live beams, gobos and colours, driven by a real lighting console over Art-Net or sACN; cues and looks; video on LED walls | WYSIWYG, Capture, Depence |
| Rendering: real-time in the headset, plus photoreal stills and video renders | Vectorworks Renderworks, WYSIWYG render, Depence |
| Production data: equipment lists, rigging loads, power, reports | Vectorworks Spotlight paperwork |
| Interchange: read files from Vectorworks, AutoCAD, WYSIWYG and the main 3D formats, make them native, and export back | — |

**"Everything runs on VisionStage" means one app on three devices,** built from the same Swift code and the same file format:
- **Apple Vision Pro:** design at real scale, walk the show, present it to clients.
- **Mac:** precise drafting and modeling with a keyboard and mouse, long working sessions, heavy rendering.
- **iPad:** on-site work, sketching with Apple Pencil, quick edits.

This isn't sitting next to Vectorworks; it is VisionStage everywhere. All three reviews warned that hours of millimetre-precise drafting by eye and pinch in a headset is tiring and slow, and that is the reason to also ship on Mac and iPad. Without a Mac version, power users won't switch from Vectorworks.

**The goal is to beat the incumbents on what only VisionStage can do:**
- Design at real scale and walk inside the design.
- One app instead of three: no export from CAD, import into the previsualizer, and fixing broken data in between.
- Client review in the headset.

## 2. Reading other apps' files: what's possible

Researched 18 Dec 2026; sources are at the end. **Closed native formats can't be read directly**, so the route is the open exchange formats that each app exports.

| App | Native file | Can we read it directly? | Route into VisionStage | Route back out |
|---|---|---|---|---|
| **Vectorworks** | `.vwx` | **No.** The format is proprietary and undocumented; the official SDK only builds plug-ins that run inside Vectorworks. | **MVR** (the full rig, geometry and fixture data, built on glTF, and Spotlight's recommended exchange format), plus **DWG/DXF**, **IFC**, **FBX**, **3DS** and **OBJ** exports | MVR, DWG/DXF |
| **AutoCAD** | `.dwg` | **Yes, with a paid licence:** the Open Design Alliance Drawings SDK reads and writes DWG and lists iOS as a build target; it requires a commercial ODA membership. LibreDWG is GPL, which conflicts with App Store distribution. | **DXF** (open, documented, free to implement) first; **DWG** through ODA once the business decision is made | DXF, DWG (ODA) |
| **WYSIWYG** | `.wyg` | **No.** Proprietary. | **MVR** (confirmed: CAST lists MVR import, merge and export in Design, Perform Lite and Perform; MVR 1.5 since the 2025 release, per R-09), **DWG/DXF**, **3DS** | MVR, DXF |
| Depence, Capture, grandMA3, Unreal, d&b ArrayCalc | various | No | **MVR** (all of these support it) | MVR |
| Generic 3D (SketchUp, Blender, Cinema 4D, manufacturer models) | various | — | **USD/USDZ, OBJ, STL, PLY** (built into Apple's Model I/O), **glTF/GLB** (open-source library), **FBX, 3DS, DAE** and many more through **Assimp** (BSD licence) | USDZ, glTF, OBJ, STL, FBX (Assimp) |
| Architecture and venues | IFC | — | Phase 2: venue as a mesh plus an IFC info scanner. Native **IFC** through web-ifc (MPL-2.0), not IfcOpenShell (LGPL, no iOS or visionOS build), at the end of Phase 3 at the earliest (R-05) | IFC (later) |
| Fixtures | GDTF | Open standard (DIN SPEC 15800) | **GDTF** (a ZIP holding a description XML and 3D models) | GDTF |

**"Make it native"** means imported content doesn't stay a dead mesh:
- Layers and classes are kept.
- Fixtures become real VisionStage fixtures with their GDTF data, patch and focus.
- Truss, decks and screens are recognized as parametric objects where possible.
- Everything else becomes editable geometry.

**Export:** the native `.vstage` file, MVR, DXF, DWG (with ODA), USDZ, glTF, OBJ, STL, PDF plots, CSV paperwork, and rendered images or video.

## 3. Architecture: foundations to build first

The current app is a prototype: a flat list of about 60 elements, each a box of a known product, using single-precision coordinates. A professional design suite needs these foundations **before** feature work. Building features on the prototype model would mean rewriting them later.

1. **Document model.**
   - Coordinates are double-precision, with explicit units (mm or m, feet and inches).
   - The scene graph holds layers, classes, groups and symbol definitions with instances.
   - Objects are parametric (deck, truss, fixture, screen, and so on) or free geometry (meshes, curves and solids).
   - Every object carries metadata (record fields).
   - Design layers sit apart from sheets and viewports, which are used for 2D plots.
2. **Native file format `.vstage`.**
   - A versioned package: a manifest, the document in a compact form, embedded meshes, textures and GDTF files.
   - Migrations between versions.
   - It works with iCloud Drive and Files.
3. **Command system.** Every change is a command, which gives undo/redo, autosave and, later, collaboration and scripting.
4. **Geometry kernel.**
   - Meshes with booleans (Manifold, Apache 2.0), extrude, sweep, loft, revolve and fillet.
   - 2D curves (lines, arcs, polylines, splines), offsets and hatches.
   - Exact solids (B-rep) through OpenCASCADE come later, if needed for precise CAD; that needs an LGPL licence review.
5. **Rendering.**
   - RealityKit for real-time on all three devices.
   - Custom Metal or RealityKit shaders for volumetric beams.
   - A separate offline path tracer for photoreal stills and video.
6. **Interaction layer.**
   - Snapping (endpoints, midpoints, grid, faces, truss chords), precise numeric input and selection sets.
   - Adapters for each input type: headset gaze and pinch, Mac mouse and keyboard, iPad touch and Pencil.
7. **Importer and exporter framework.** One protocol, one plug-in per format, a shared mapping into the document model, and an import report listing what was converted, what was approximated and what was lost.
8. **Fixture and product library.**
   - Today's 623-product catalog moves from Swift code to data.
   - GDTF fixtures are imported or fetched from the public GDTF Share library.
   - Teams can add their own inventory.

## 4. Roadmap

Each phase ships something usable on its own, so the product earns trust and feedback while it grows. Durations are rough and assume a small team working with agents.

| Phase | Goal | Contents |
|---|---|---|
| **0. First headset test** (1–2 weeks) | The current prototype runs properly on a device, and we have real performance numbers. | The device fixes from TASKS.md: immersion setting, hit boxes, dragging, labels, scale modes. |
| **1. Foundation** (2–3 months) | The engine every feature builds on. | Document model, `.vstage` format, command and undo system, a multi-platform app (visionOS, macOS, iPadOS), units and precision, layers, classes, symbols. The prototype's catalog and demo rig move onto the new model. |
| **2. Interchange v1** (2–3 months, overlaps Phase 1) | Open real Vectorworks projects. | MVR + GDTF import and export, DXF import and export, a generic 3D importer (Model I/O + glTF + Assimp), USDZ export, import reports. Our own Swift MVR and DXF readers and writers (R-01, R-02). DWG waits: decide after the real files arrive, and only once ODA confirms a visionOS build (R-02). |
| **3. Design tools v1** (3–4 months) | Build a full stage without leaving VisionStage. | Parametric deck, truss, roof, screen and rigging objects; 2D drafting with dimensions and annotations; sheets and viewports; PDF plots; free-form tools (extrude, sweep, loft, booleans, push/pull, mesh editing); snapping; precise input on all three devices. |
| **4. Lighting and previsualization** (3–4 months) | Replace WYSIWYG for previsualization. | Fixtures from GDTF, focus, DMX patch and addressing, Art-Net/sACN input from real consoles, volumetric beams, gobos, colour mixing, video on LED walls, cues and looks, paperwork (channel and address lists). |
| **5. Rendering** (2–3 months) | Images and video for client decks. | Photoreal path tracer, materials library, camera paths, render queue on Mac. |
| **6. Production and collaboration** (ongoing) | Run the job from VisionStage. | Equipment lists, rigging loads (as estimates), power, SharePlay review, shared projects, DWG through ODA, IFC venues, scripting. |

**Release markers:**
- **Alpha** after Phase 2: open a Vectorworks MVR, walk it in the headset, export it back.
- **Beta** after Phase 3: design a show from scratch.
- **1.0** after Phase 4: design, previsualize and document a show in one app.

## 4b. Research results so far

The reports are in `docs/research/`.

| Report | Conclusion |
|---|---|
| R-01 MVR/GDTF | Write our own Swift MVR/GDTF reader and writer: a working ~590-line prototype exists. About 3–4 weeks for import and 2 for export. Imported nodes keep their MVR IDs, so re-importing an updated file merges instead of duplicating. Needs a real Vectorworks 2025 MVR with a rotated truss. |
| R-02 DWG/DXF | Our own Swift DXF reader and writer (a ~320-line prototype read 200,000 entities in 1.5 s). DWG through ODA costs $7,500 the first year, then $4,500 a year; visionOS isn't on ODA's platform list. LibreDWG is rejected (GPL). |
| R-03 Generic 3D import | Model I/O (USD, OBJ, STL, PLY) plus GLTFKit2 (glTF) plus a trimmed Assimp (FBX, 3DS, DAE), all permissive, feeding our own scene format. Our importer must normalize units and up-axis itself, because the libraries ignore them. Model I/O can't write USDZ, so USDZ export needs another route. About 5–6 weeks. |
| R-04 Geometry kernel | Manifold (Apache-2.0) for booleans, extrude and revolve. Sweep and loft are our own code (3–4 weeks to production quality). OpenCASCADE is deferred; CGAL and libigl are ruled out (copyleft). |
| R-08 Photoreal rendering | Embed Cycles (Apache-2.0) as a Mac-only helper tool. iPad and Vision Pro send render jobs to a Mac. About 60 s for a 1080p still and about 1 h for a 10 s clip on an M4, so video is an overnight queue. |
| R-05 IFC | Not in Phase 2. web-ifc beats IfcOpenShell on speed, licence and platform support. |
| R-06 Beams | Merge all beams into one additive mesh grouped by colour; haze is a global density. Per-beam colour is untested; it needs a device spike. About 4 weeks. |
| R-07 Art-Net/sACN | Standard network sockets in a shared `DMXInput` package. Art-Net requires replying to the console's poll. Multicast on visionOS and iPadOS needs Apple's entitlement, so request it early; sending unicast to the headset's IP works without it. About 3–4 weeks. |
| R-09 Competitors | About 130 backlog rows. WYSIWYG's MVR support is confirmed. No competitor runs in a headset, and WYSIWYG and Depence are Windows-only. Full GDTF support may be a differentiator. |

## 5. Risks

1. **Scale of the job.** Vectorworks, AutoCAD and WYSIWYG each represent decades of work by large teams. Matching all three feature for feature is a multi-year effort. Mitigation: phase it so each release is useful; lead with what only VisionStage can do (spatial design and walking the show, one app instead of three); and cover breadth through interchange rather than rebuilding every niche tool.
2. **File compatibility is never perfect.** MVR, DXF and the rest carry most of the data, but every converter loses something. Mitigation: an import report on every file, and tests against a set of real customer files (we need real exports from the team).
3. **Licences.** ODA membership is a recurring cost, ODA has no published visionOS target. IfcOpenShell, OpenCASCADE and LibreDWG are copyleft, and web-ifc is MPL-2.0. Art-Net needs a credit line, and multicast DMX on visionOS and iPadOS needs Apple's multicast entitlement (R-07). Mitigation: a licence review before each dependency is adopted. Assimp (BSD), Manifold (Apache) and glTF libraries are permissive.
4. **Headset ergonomics.** The Mac and iPad versions carry long precise work; the headset carries scale, review and spatial design.
5. **Performance.** Real shows have thousands of objects. The engine needs mesh merging, instancing and level of detail from the foundation phase on, not bolted on later.
6. **Trust in numbers.** Rigging and power figures are estimates. Never present them as engineering certification.
7. **Brand names and fixture data.** Manufacturer names and models need legal review; GDTF data comes with its own terms.

**Decided by the owner (18 Dec 2026):** photoreal rendering runs on a Mac. iPad and Vision Pro send render jobs to it.

## 6. Questions for the owner

1. **"Coding" and "encoding":** do you mean DMX patching and addressing, lighting-console programming (cues), scripting or macros inside the app, or something else?
2. **Platforms:** is shipping VisionStage on Mac and iPad as well as Vision Pro acceptable? It is strongly recommended.
3. **AutoCAD DWG:** budget for an Open Design Alliance membership, or start with DXF only?
4. **Real files:** can the team share real Vectorworks projects (as `.vwx` plus MVR, DWG and IFC exports) and WYSIWYG files to build and test the importers?
5. **Team:** who builds this alongside the agents, and is there an Apple developer account?

## Sources
- Vectorworks: [MVR export](https://app-help.vectorworks.net/2025/eng/VW2025_Guide/Export/Exporting_MVR%20files.htm), [visualizer data exchange](https://app-help.vectorworks.net/2024/eng/VW2024_Guide/Export/..\LightingDesign1\Workflow_Visualizer_data_exchange.htm), [why Vectorworks supports GDTF and MVR](https://blog.vectorworks.net/why-vectorworks-gdtf-mvr), [Vectorworks SDK (plug-ins only)](https://www.vectorworks.net/en-US/support/custom/sdk), [request for a VWX reader on the FME forum](https://community.safe.com/ideas/new-reader-nemetscheck-vectorworks-32132)
- AutoCAD DWG: [ODA Drawings SDK](https://opendesign.com/products/drawings), [ODA membership](https://www.opendesign.com/oda-membership.md), [ODA business FAQ](https://www.opendesign.com/faq/business-questions)
- MVR support elsewhere: [MVR spec user story](https://github.com/mvrdevelopment/spec/blob/main/user_story_MVR-xchange.md), [grandMA3 MVR patch](https://help.malighting.com/grandMA3/2.3/HTML/patch_mvr.html), [Unreal MVR](https://dev.epicgames.com/documentation/unreal-engine/dmx-mvr-import-and-export-in-unreal-engine), [d&b ArrayCalc MVR](https://www.dbaudio.com/global/en/mvr-exchange/), [WYSIWYG and MVR community thread](https://capture.se/Support/Forum/aft/10159)
