#!/bin/bash
# Build and run the app-logic checks on this Mac (card F-09): the app's UI-free files
# (VisionStage/Document/*.swift, the viewport math) compiled with VisionStageCore and
# AppTests/AppLogicChecks.swift into one macOS executable. Covers what the visionOS type-check
# can't run: saving and reopening a `.vstage` through `StageFileDocument`'s own read and write
# path (the code every platform uses), the orbit camera, the plan geometry and the way
# simultaneous gestures combine (the only check of the iPad multi-touch logic without an iPad).
#
# Usage: scripts/test-app-logic.sh [--keep <dir>]
#   --keep <dir>  also leave the saved demo document at <dir>/Demo.vstage (to open it in the app).
# Prints one line per check and exits non-zero if any fails.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET=arm64-apple-macos26.0
OUT="${TMPDIR:-/tmp}/visionstage-applogic-$$"
mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT

CORE="$ROOT/Packages/VisionStageCore"
# SwiftPM's Bundle.module, pointed at the core's resources folder (the product catalog).
cat > "$OUT/BundleStub.swift" <<EOF
import Foundation
extension Foundation.Bundle {
    static let module: Bundle = Bundle(path: "$CORE/Sources/VisionStageCore/Resources")!
}
EOF

xcrun -sdk macosx swiftc -parse-as-library -emit-library -static -module-name VisionStageCore -swift-version 6 \
  -target "$TARGET" -sdk "$SDK" -O \
  -emit-module -emit-module-path "$OUT/VisionStageCore.swiftmodule" -o "$OUT/libVisionStageCore.a" \
  $(find "$CORE/Sources/VisionStageCore" -name '*.swift') "$OUT/BundleStub.swift"

# The same isolation settings as the app target (Swift 5 mode, MainActor by default).
xcrun -sdk macosx swiftc -parse-as-library -module-name AppLogicChecks -swift-version 5 \
  -target "$TARGET" -sdk "$SDK" -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
  -I "$OUT" -L "$OUT" -lVisionStageCore -o "$OUT/AppLogicChecks" \
  $(find "$ROOT/VisionStage/Document" -name '*.swift') \
  "$ROOT/VisionStage/CatalogDisplay.swift" \
  "$ROOT/VisionStage/Viewport/OrbitCamera.swift" "$ROOT/VisionStage/Viewport/PlanGeometry.swift" \
  "$ROOT/VisionStage/Viewport/GestureComposer.swift" \
  "$ROOT/AppTests/AppLogicChecks.swift"

"$OUT/AppLogicChecks" --fixture "$CORE/Tests/Fixtures/v1/demo-rig.vstage" "$@"
