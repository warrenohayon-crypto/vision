#!/bin/bash
# Get the repo ready for `Product → Archive` (card C1-01). Run it once on a new Mac and again after
# pulling changes, then archive in Xcode. Without it an archive builds fine but silently leaves out
# glTF/GLB import (GLTFKit2) and FBX/3DS/COLLADA import (Assimp), which live in the git-ignored
# Packages/VisionStageMeshImport/Vendor/ folder.
#
# Usage: scripts/prepare-release.sh [--rebuild] [--skip-tests] [--archive-mac]
#   --rebuild      download GLTFKit2 and rebuild Assimp even if Vendor/ already has them
#   --skip-tests   skip the type-checks and tests (step 4)
#   --archive-mac  also archive the Mac app (unsigned) into build/ and check it with verify-archive.sh
#
# Steps:
#   1. GLTFKit2: download (checksum-verified) if missing.
#   2. Assimp: build from source (checksum-verified, about 5 minutes) if missing or not universal on Mac.
#      Needs cmake and ninja; when they are not installed, they go into a private Python venv in
#      ~/Library/Caches/VisionStage/build-tools (nothing is installed system-wide).
#   3. Check that every slice the app needs is there (visionOS, iOS and Mac), then make SwiftPM and
#      Xcode re-read the MeshImport manifest (it decides at load time whether the binaries exist).
#   4. Run the checks: scripts/typecheck-app.sh all, scripts/test-app-logic.sh, AppLogicTests.
# Quit Xcode before running, or afterwards use File → Packages → Reset Package Caches.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MESH="$ROOT/Packages/VisionStageMeshImport"
VENDOR="$MESH/Vendor"

rebuild=0; tests=1; archive=0
for arg in "$@"; do
  case "$arg" in
    --rebuild) rebuild=1 ;;
    --skip-tests) tests=0 ;;
    --archive-mac) archive=1 ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    *) echo "unknown option $arg (try --help)" >&2; exit 2 ;;
  esac
done
step() { printf '\n==> %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

step "Checking Xcode"
xcode-select -p >/dev/null 2>&1 || die "Xcode is not installed or not selected (xcode-select -p)."
xcodebuild -version | head -1
for sdk in xros iphoneos macosx; do
  xcrun --sdk $sdk --show-sdk-path >/dev/null 2>&1 || die "the $sdk SDK is missing; install Xcode 26 or newer."
done

step "1. GLTFKit2 (glTF/GLB import)"
if [ $rebuild -eq 1 ] || [ ! -d "$VENDOR/GLTFKit2.xcframework" ]; then
  "$MESH/scripts/fetch-gltfkit2.sh"
else
  echo "already in Vendor/ (use --rebuild to download again)"
fi

step "2. Assimp (FBX, 3DS and COLLADA import)"
mac_assimp="$VENDOR/Assimp.xcframework/macos-arm64_x86_64/libassimp.a"
if [ $rebuild -eq 1 ] || [ ! -f "$mac_assimp" ]; then
  if ! command -v cmake >/dev/null || ! command -v ninja >/dev/null; then
    TOOLS="$HOME/Library/Caches/VisionStage/build-tools"
    if [ ! -x "$TOOLS/bin/cmake" ] || [ ! -x "$TOOLS/bin/ninja" ]; then
      echo "installing cmake and ninja into $TOOLS (a private Python venv)"
      python3 -m venv "$TOOLS" && "$TOOLS/bin/pip" install --quiet --disable-pip-version-check cmake ninja
    fi
    export PATH="$TOOLS/bin:$PATH"
  fi
  "$MESH/scripts/build-assimp.sh"
else
  echo "already in Vendor/ (use --rebuild to build again)"
fi

step "3. Checking the vendor binaries"
missing=0
need() {  # need <description> <path>
  if [ -e "$2" ]; then echo "ok   $1"; else echo "MISSING $1 ($2)"; missing=1; fi
}
for s in xros-arm64 ios-arm64 macos-arm64_x86_64; do
  need "GLTFKit2 $s" "$VENDOR/GLTFKit2.xcframework/$s/GLTFKit2.framework"
done
for s in xros-arm64 ios-arm64 macos-arm64_x86_64; do
  need "Assimp $s" "$VENDOR/Assimp.xcframework/$s/libassimp.a"
done
if [ -f "$mac_assimp" ]; then
  archs="$(lipo -archs "$mac_assimp")"
  case "$archs" in *x86_64*arm64*|*arm64*x86_64*) echo "ok   Assimp Mac slice is universal ($archs)" ;;
    *) echo "MISSING Assimp Mac slice is $archs, the Mac archive needs arm64 and x86_64 (run with --rebuild)"; missing=1 ;;
  esac
fi
[ $missing -eq 0 ] || die "vendor binaries incomplete; see the lines above."

# SwiftPM caches evaluated manifests by content, so the MeshImport manifest keeps its earlier answer
# ("no Vendor binaries") until the cache is cleared. Touching the file is not enough. The cache only
# holds evaluated Package.swift files and is rebuilt automatically.
touch "$MESH/Package.swift"
rm -rf "$HOME/Library/Caches/org.swift.swiftpm/manifests"
rm -rf "$ROOT/AppLogicTests/.build"
echo "cleared the SwiftPM manifest cache; in an open Xcode use File → Packages → Reset Package Caches"

if [ $tests -eq 1 ]; then
  step "4. Type-checking the app (visionOS, macOS, iOS)"
  "$ROOT/scripts/typecheck-app.sh" all
  echo "ok"
  step "4. App logic checks"
  "$ROOT/scripts/test-app-logic.sh" | tail -3
  step "4. AppLogicTests (swift test)"
  (cd "$ROOT/AppLogicTests" && swift test --manifest-cache none 2>&1 | tail -3)
fi

if [ $archive -eq 1 ]; then
  step "Archiving the Mac app (unsigned) into build/"
  out="$ROOT/build/VisionStage-mac.xcarchive"
  rm -rf "$out"
  xcodebuild archive -project "$ROOT/VisionStage.xcodeproj" -scheme VisionStage \
    -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO -archivePath "$out" -quiet
  "$ROOT/scripts/verify-archive.sh" "$out"
fi

step "Ready"
cat <<EOF
Next, in Xcode (see RELEASE.md):
  - raise the build number if this version was uploaded before:  scripts/bump-build.sh
  - pick the destination "Any visionOS Device" (or iPad / My Mac), then Product → Archive
  - check the archive: scripts/verify-archive.sh <the .xcarchive> (Organizer → Show in Finder)
  - Distribute App → App Store Connect → Upload
EOF
