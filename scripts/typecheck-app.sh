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

emit() {  # emit <ModuleName> <SourcesDir> [extra swiftc flags]
  local name="$1" dir="$2" extra=()
  shift 2
  # SwiftPM generates Bundle.module for packages with resources; stub it here.
  if grep -rq "Bundle.module" "$dir"; then
    printf 'import Foundation\nextension Foundation.Bundle { static var module: Bundle { Bundle.main } }\n' > "$OUT/${name}_BundleStub.swift"
    extra+=("$OUT/${name}_BundleStub.swift")
  fi
  xcrun -sdk xrsimulator swiftc -emit-module -module-name "$name" -swift-version 6 \
    -target "$TARGET" -sdk "$SDK" -I "$OUT" \
    -emit-module-path "$OUT/$name.swiftmodule" \
    $(find "$dir" -name '*.swift') "${extra[@]+"${extra[@]}"}" "$@"
}

emit VisionStageCore "$ROOT/Packages/VisionStageCore/Sources/VisionStageCore"
[ -d "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange" ] && \
  emit VisionStageInterchange "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange"
[ -d "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender" ] && \
  emit VisionStageRender "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender"
# VisionStageMeshImport links GLTFKit2 and Assimp from its git-ignored Vendor/ when they were
# fetched (Packages/VisionStageMeshImport/scripts/); without them it type-checks Model I/O only.
MESH="$ROOT/Packages/VisionStageMeshImport"
app_flags=()  # importing VisionStageMeshImport needs its binary modules' search paths too
if [ -d "$MESH/Sources/VisionStageMeshImport" ]; then
  mesh_flags=()
  if [ -d "$MESH/Vendor/GLTFKit2.xcframework/xros-arm64_x86_64-simulator" ]; then
    mesh_flags+=(-D VS_HAS_GLTFKIT2 -F "$MESH/Vendor/GLTFKit2.xcframework/xros-arm64_x86_64-simulator")
    app_flags+=(-F "$MESH/Vendor/GLTFKit2.xcframework/xros-arm64_x86_64-simulator")
  fi
  if [ -d "$MESH/Vendor/Assimp.xcframework/xros-arm64-simulator/Headers" ]; then
    hdr="$MESH/Vendor/Assimp.xcframework/xros-arm64-simulator/Headers"
    mesh_flags+=(-D VS_HAS_ASSIMP -I "$hdr" -Xcc "-fmodule-map-file=$hdr/module.modulemap")
    app_flags+=(-I "$hdr" -Xcc "-fmodule-map-file=$hdr/module.modulemap")
  fi
  emit VisionStageMeshImport "$MESH/Sources/VisionStageMeshImport" "${mesh_flags[@]+"${mesh_flags[@]}"}"
fi

xcrun -sdk xrsimulator swiftc -typecheck -target "$TARGET" -sdk "$SDK" \
  -default-isolation MainActor -I "$OUT" "${app_flags[@]+"${app_flags[@]}"}" \
  $(find "$ROOT/VisionStage" -name "*.swift")
