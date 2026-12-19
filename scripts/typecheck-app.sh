#!/bin/bash
# Type-check the VisionStage app, including the local Swift packages it links
# (VisionStageCore, VisionStageInterchange, VisionStageRender, VisionStageDMX, VisionStageMeshImport,
# VisionStageRenderJob, VisionStageGeometry).
# Works without any simulator runtime or platform download: it only needs the SDKs.
#
# Usage: scripts/typecheck-app.sh [visionos|macos|ios|all]   (default: visionos)
#   visionos  the visionOS simulator SDK (arm64-apple-xros26.2-simulator)
#   macos     the macOS SDK, native AppKit (arm64-apple-macos26.0)
#   ios       the iOS simulator SDK, for iPad (arm64-apple-ios26.0-simulator)
#   all       the three, one after the other
# Exits 0 with no output when everything type-checks.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ "${1:-visionos}" = all ]; then
  for p in visionos macos ios; do "$0" "$p"; done
  exit 0
fi

case "${1:-visionos}" in
  visionos) SDKNAME=xrsimulator;     TARGET=arm64-apple-xros26.2-simulator; SLICE='xros-*-simulator' ;;
  macos)    SDKNAME=macosx;          TARGET=arm64-apple-macos26.0;          SLICE='macos-*' ;;
  ios)      SDKNAME=iphonesimulator; TARGET=arm64-apple-ios26.0-simulator;  SLICE='ios-*-simulator' ;;
  *) echo "usage: $0 [visionos|macos|ios|all]" >&2; exit 2 ;;
esac

SDK="$(xcrun --sdk "$SDKNAME" --show-sdk-path)"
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
  xcrun -sdk "$SDKNAME" swiftc -emit-module -module-name "$name" -swift-version 6 \
    -target "$TARGET" -sdk "$SDK" -I "$OUT" \
    -emit-module-path "$OUT/$name.swiftmodule" \
    $(find "$dir" -name '*.swift') "${extra[@]+"${extra[@]}"}" "$@"
}

# The first directory of an XCFramework matching this platform's slice pattern, if any.
slice() {  # slice <xcframework>
  local d
  for d in "$1"/$SLICE; do [ -d "$d" ] && { echo "$d"; return; }; done
  return 0
}

emit VisionStageCore "$ROOT/Packages/VisionStageCore/Sources/VisionStageCore"
[ -d "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange" ] && \
  emit VisionStageInterchange "$ROOT/Packages/VisionStageInterchange/Sources/VisionStageInterchange"
[ -d "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender" ] && \
  emit VisionStageRender "$ROOT/Packages/VisionStageRender/Sources/VisionStageRender"
# L2-01: live DMX input (sACN / Art-Net), imports VisionStageCore.
[ -d "$ROOT/Packages/VisionStageDMX/Sources/VisionStageDMX" ] && \
  emit VisionStageDMX "$ROOT/Packages/VisionStageDMX/Sources/VisionStageDMX"
# VisionStageMeshImport links GLTFKit2 and Assimp from its git-ignored Vendor/ when they were
# fetched (Packages/VisionStageMeshImport/scripts/); without them it type-checks Model I/O only.
MESH="$ROOT/Packages/VisionStageMeshImport"
app_flags=()  # importing VisionStageMeshImport needs its binary modules' search paths too
if [ -d "$MESH/Sources/VisionStageMeshImport" ]; then
  mesh_flags=()
  gltf="$(slice "$MESH/Vendor/GLTFKit2.xcframework")"
  if [ -n "$gltf" ]; then
    mesh_flags+=(-D VS_HAS_GLTFKIT2 -F "$gltf")
    app_flags+=(-F "$gltf")
  fi
  assimp="$(slice "$MESH/Vendor/Assimp.xcframework")"
  if [ -n "$assimp" ] && [ -d "$assimp/Headers" ]; then
    hdr="$assimp/Headers"
    mesh_flags+=(-D VS_HAS_ASSIMP -I "$hdr" -Xcc "-fmodule-map-file=$hdr/module.modulemap")
    app_flags+=(-I "$hdr" -Xcc "-fmodule-map-file=$hdr/module.modulemap")
  fi
  emit VisionStageMeshImport "$MESH/Sources/VisionStageMeshImport" "${mesh_flags[@]+"${mesh_flags[@]}"}"
fi
# D4-01: free-form modelling. Its C++ target (Manifold) is only needed as a Clang module here:
# type-checking reads the C API header, nothing is compiled or linked.
GEOM="$ROOT/Packages/VisionStageGeometry"
if [ -d "$GEOM/Sources/VisionStageGeometry" ]; then
  cinc="$GEOM/Sources/CManifold/manifold/bindings/c/include"
  emit VisionStageGeometry "$GEOM/Sources/VisionStageGeometry" -I "$cinc" -Xcc "-fmodule-map-file=$cinc/module.modulemap"
  app_flags+=(-I "$cinc" -Xcc "-fmodule-map-file=$cinc/module.modulemap")
fi
# X1-01: the photoreal render job (imports VisionStageMeshImport, so it needs the same search paths).
[ -d "$ROOT/Packages/VisionStageRenderJob/Sources/VisionStageRenderJob" ] && \
  emit VisionStageRenderJob "$ROOT/Packages/VisionStageRenderJob/Sources/VisionStageRenderJob" "${app_flags[@]+"${app_flags[@]}"}"

xcrun -sdk "$SDKNAME" swiftc -typecheck -target "$TARGET" -sdk "$SDK" \
  -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility -I "$OUT" \
  "${app_flags[@]+"${app_flags[@]}"}" $(find "$ROOT/VisionStage" -name "*.swift")
