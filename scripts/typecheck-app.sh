#!/bin/bash
# Type-check the VisionStage app for the visionOS simulator, including the local
# Swift packages it links (VisionStageCore, and VisionStageRender /
# VisionStageInterchange when present). Works without the visionOS simulator runtime.
# Exits 0 with no output when everything type-checks.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk xrsimulator --show-sdk-path)"
TARGET=arm64-apple-xros26.2-simulator
OUT="${TMPDIR:-/tmp}/visionstage-typecheck-$$"
mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT

emit() {  # emit <ModuleName> <SourcesDir>
  local name="$1" dir="$2" extra=()
  # SwiftPM generates Bundle.module for packages with resources; stub it here.
  if grep -rq "Bundle.module" "$dir"; then
    printf 'import Foundation\nextension Foundation.Bundle { static var module: Bundle { Bundle.main } }\n' > "$OUT/${name}_BundleStub.swift"
    extra+=("$OUT/${name}_BundleStub.swift")
  fi
  xcrun -sdk xrsimulator swiftc -emit-module -module-name "$name" -swift-version 6 \
    -target "$TARGET" -sdk "$SDK" -I "$OUT" \
    -emit-module-path "$OUT/$name.swiftmodule" \
    $(find "$dir" -name '*.swift') "${extra[@]+"${extra[@]}"}"
}

emit VisionStageCore "$ROOT/Packages/VisionStageCore/Sources/VisionStageCore"
[ -d "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange" ] && \
  emit VisionStageInterchange "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange"
[ -d "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender" ] && \
  emit VisionStageRender "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender"

xcrun -sdk xrsimulator swiftc -typecheck -target "$TARGET" -sdk "$SDK" \
  -default-isolation MainActor -I "$OUT" $(find "$ROOT/VisionStage" -name "*.swift")
