# VisionStage

VisionStage is an app for designing stages and live events on Apple Vision Pro, iPad and Mac. It
covers what a team would otherwise do in Vectorworks, AutoCAD and WYSIWYG: drafting, 3D modelling,
trusses and rigging, LED walls, lighting with patch and DMX, sheets, presentations and renders. It
also imports and exports the files those apps use.

- **Platforms:** visionOS 26.2+, iPadOS 26+, macOS 26+ (one Xcode target, native on each)
- **Languages:** English and French
- **Active branch:** `phase0`

## Getting started

You need a Mac with **Xcode 26** (tested with 26.6).

1. **Get the code**
   ```
   git clone -b phase0 https://github.com/warrenohayon-crypto/vision.git
   cd vision
   ```
2. **Run it on your Mac:** open `VisionStage.xcodeproj`, pick **My Mac** as the destination and
   press **Run** (⌘R). You don't need a developer account for this.
3. **Run it in the Vision Pro or iPad simulator:** install the simulators once (about 15 GB).
   ```
   xcodebuild -downloadPlatform visionOS
   xcodebuild -downloadPlatform iOS
   ```
   Then pick **Apple Vision Pro** or an **iPad** simulator in Xcode and press Run.
4. **Run it on a real Vision Pro or iPad:** in Xcode, select the VisionStage target, open
   **Signing & Capabilities** and choose your team. A free Apple ID works for testing, but the install
   expires after 7 days. Turn on **Developer Mode** on the device the first time.
5. **Try it out:** choose **New from Demo Rig** on the launch screen (Mac: **File › New from Demo
   Rig**) to open a complete showcase stage.

### Optional: full 3D import

Two import libraries are large downloads and aren't stored in git. Without them the app still builds
and runs, but **glTF/GLB** and **FBX, DAE and 3DS** imports show "not available". MVR, DXF, USDZ,
OBJ, STL and all exports work either way. To enable them, run these once:
```
Packages/VisionStageMeshImport/scripts/fetch-gltfkit2.sh
Packages/VisionStageMeshImport/scripts/build-assimp.sh
```
`build-assimp.sh` needs CMake and Ninja (`brew install cmake ninja`) and takes about 4 minutes. After running them, close Xcode, delete
`~/Library/Caches/org.swift.swiftpm/manifests`, and reopen the project so it finds the libraries.

## TestFlight

[RELEASE.md](RELEASE.md) walks through the Apple Developer Program, App Store Connect, archiving and
uploading step by step. Live DMX output over the network also needs Apple's multicast entitlement,
which RELEASE.md covers.

## Checks

```
scripts/test-all.sh           # every package's tests, type-checks for all platforms, app logic, localization
scripts/test-all.sh --quick   # same, without the slow renderer tests
```

## Project layout

| Folder | What's in it |
|---|---|
| `VisionStage/` | The app: SwiftUI windows, editors, the Vision Pro 3D space, import/export wiring |
| `Packages/VisionStageCore` | Document model, undo, drafting, rigging, lighting, sheets, file format (`.vstage`) |
| `Packages/VisionStageRender` | RealityKit scene building for the 3D views |
| `Packages/VisionStageInterchange` | MVR, DXF, GDTF, glTF/GLB, USDZ, OBJ, STL import and export |
| `Packages/VisionStageMeshImport` | Extra 3D model import (glTF via GLTFKit2; FBX/DAE/3DS via Assimp) |
| `Packages/VisionStageGeometry` | Solid modelling (booleans via Manifold) |
| `Packages/VisionStageDMX` | DMX output (Art-Net / sACN) |
| `Packages/VisionStageRenderJob` | Offline photoreal renders on the Mac |
| `AppLogicTests/`, `AppTests/` | Tests for app-level logic |
| `docs/` | The plan (`PLAN.md`), task list (`TASKS.md`), device test checklist (`DEVICE_TEST.md`), research and notes |
| `scripts/` | Test, type-check, localization and release scripts |

## Known limits

- **DWG import** isn't available yet; it needs a licence from the Open Design Alliance.
- **Real-world files:** the importers are tested on generated files. Real Vectorworks, WYSIWYG and
  AutoCAD exports still need to be tried.
