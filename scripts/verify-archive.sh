#!/bin/bash
# Check that an archive is complete before uploading it (card C1-01). Catches the silent failures:
# glTF or FBX/3DS/COLLADA import missing (Vendor binaries absent when the archive was built),
# GLTFKit2 not embedded, no privacy manifest or acknowledgements, wrong version keys, missing icon.
#
# Usage: scripts/verify-archive.sh <VisionStage.xcarchive>
#   Xcode's archives are in ~/Library/Developer/Xcode/Archives/<date>/ (Organizer → right-click →
#   Show in Finder). Works for visionOS, iPad and Mac archives.
# Prints one line per check and exits non-zero if any fails.
set -uo pipefail
[ $# -eq 1 ] || { echo "usage: $0 <VisionStage.xcarchive>" >&2; exit 2; }
APP="$1/Products/Applications/VisionStage.app"
[ -d "$APP" ] || { echo "FAIL no VisionStage.app in $1/Products/Applications" >&2; exit 1; }

if [ -d "$APP/Contents" ]; then   # macOS bundle layout
  PLIST="$APP/Contents/Info.plist"; BIN="$APP/Contents/MacOS/VisionStage"
  FW="$APP/Contents/Frameworks"; RES="$APP/Contents/Resources"
else                               # visionOS and iOS: flat bundle
  PLIST="$APP/Info.plist"; BIN="$APP/VisionStage"; FW="$APP/Frameworks"; RES="$APP"
fi

failures=0
check() {  # check <description> <command...>
  local what="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "ok   $what"; else echo "FAIL $what"; failures=$((failures + 1)); fi
}
key() { [ -f "$PLIST" ] && /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }  # empty when absent

check "app binary present" test -f "$BIN"
check "Info.plist present" test -f "$PLIST"
check "GLTFKit2.framework embedded (glTF/GLB import)" test -d "$FW/GLTFKit2.framework"
check "app links GLTFKit2 through @rpath" sh -c "otool -L '$BIN' | grep -q '@rpath/GLTFKit2.framework'"
check "Assimp linked in (FBX/3DS/COLLADA import)" sh -c "strings '$BIN' | grep -q 'Autodesk FBX Importer'"
check "PrivacyInfo.xcprivacy bundled" test -f "$RES/PrivacyInfo.xcprivacy"
check "Acknowledgements.md bundled" test -f "$RES/Acknowledgements.md"
check "core catalog bundle present" test -d "$RES/VisionStageCore_VisionStageCore.bundle"
check "bundle id is WeProds.VisionStage" test "$(key CFBundleIdentifier)" = WeProds.VisionStage
check "display name is VisionStage" test "$(key CFBundleDisplayName)" = VisionStage
check "ITSAppUsesNonExemptEncryption is NO" test "$(key ITSAppUsesNonExemptEncryption)" = false
check "category is graphics-design" test "$(key LSApplicationCategoryType)" = public.app-category.graphics-design
# macOS: top-level CFBundleIconName; iOS and visionOS: under CFBundleIcons (iPad: CFBundleIcons~ipad).
check "app icon declared" test -n "$(key CFBundleIconName)$(key CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName)$(key CFBundleIcons~ipad:CFBundlePrimaryIcon:CFBundleIconName)"
check "compiled asset catalog present" test -f "$RES/Assets.car"
if [ -d "$APP/Contents" ]; then
  check "Mac binary is universal (arm64 + x86_64)" sh -c "lipo -archs '$BIN' | grep -q x86_64 && lipo -archs '$BIN' | grep -q arm64"
fi
echo "version $(key CFBundleShortVersionString) ($(key CFBundleVersion))"
[ "$failures" -eq 0 ] || { echo "$failures check(s) failed" >&2; exit 1; }
