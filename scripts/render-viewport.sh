#!/bin/bash
# Render the Mac/iPad viewport offscreen on this Mac (card F-09): the app's sources (all but the
# `@main` app file) with the app's packages, plus AppTests/RenderViewport.swift.
# It builds the 3D view's scene and renders it with RealityRenderer, draws the plan view with
# ImageRenderer, writes viewport-3d.png and viewport-plan.png to <output dir>, and checks that
# the rig is visible and that clicking selects.
#
# Usage: scripts/render-viewport.sh <output dir> [document.vstage]   (default document: the demo rig)
# RV_MAIN=<file.swift> runs another check built the same way (e.g. AppTests/LiveInputE2E.swift).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 1 ] || { echo "usage: $0 <output dir> [document.vstage]" >&2; exit 2; }
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET=arm64-apple-macos26.0
OUT="${TMPDIR:-/tmp}/visionstage-render-$$"
mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT

lib() {  # lib <ModuleName> <SourcesDir> [extra files]
  local name="$1" dir="$2"; shift 2
  xcrun -sdk macosx swiftc -parse-as-library -emit-library -static -module-name "$name" -swift-version 6 \
    -target "$TARGET" -sdk "$SDK" -O -I "$OUT" -L "$OUT" \
    -emit-module -emit-module-path "$OUT/$name.swiftmodule" -o "$OUT/lib$name.a" \
    $(find "$dir" -name '*.swift') "$@"
}

CORE="$ROOT/Packages/VisionStageCore"
cat > "$OUT/BundleStub.swift" <<STUB
import Foundation
extension Foundation.Bundle {
    static let module: Bundle = Bundle(path: "$CORE/Sources/VisionStageCore/Resources")!
}
STUB
lib VisionStageCore "$CORE/Sources/VisionStageCore" "$OUT/BundleStub.swift"
# Every module the app imports (Model I/O only for the mesh importer: no vendored frameworks).
libs=(-lVisionStageCore)
for m in VisionStageInterchange VisionStageRender VisionStageDMX VisionStageMeshImport VisionStageRenderJob; do
  dir="$ROOT/Packages/$m/Sources/$m"
  [ -d "$dir" ] || continue
  extra=()
  if grep -rq "Bundle.module" "$dir"; then
    printf 'import Foundation\nextension Foundation.Bundle { static let module: Bundle = Bundle(path: "%s/Resources") ?? .main }\n' "$dir" \
      > "$OUT/${m}_BundleStub.swift"
    extra+=("$OUT/${m}_BundleStub.swift")
  fi
  lib "$m" "$dir" "${extra[@]+"${extra[@]}"}"
  libs+=(-l"$m")
done

xcrun -sdk macosx swiftc -parse-as-library -module-name RenderViewport -swift-version 5 \
  -target "$TARGET" -sdk "$SDK" -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
  -I "$OUT" -L "$OUT" "${libs[@]}" -o "$OUT/RenderViewport" \
  $(find "$ROOT/VisionStage" -name '*.swift' ! -name 'VisionStageApp.swift') "${RV_MAIN:-$ROOT/AppTests/RenderViewport.swift}"

"$OUT/RenderViewport" "$@"
