#!/bin/bash
# Raise the build number (CURRENT_PROJECT_VERSION) before each upload to App Store Connect, which
# refuses a build number it has already seen for the same version. Optionally set the version shown
# to users (MARKETING_VERSION). Both live in VisionStage.xcodeproj (Debug and Release alike).
#
# Usage: scripts/bump-build.sh                 build number + 1
#        scripts/bump-build.sh 42              build number = 42
#        scripts/bump-build.sh --version 0.2.0 version = 0.2.0 and build number + 1
# Close the project in Xcode first, or Xcode may write its in-memory copy back over the change.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PBX="$ROOT/VisionStage.xcodeproj/project.pbxproj"

version=""; build=""
while [ $# -gt 0 ]; do
  case "$1" in
    --version) version="${2:?--version needs a value such as 0.2.0}"; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) build="$1"; shift ;;
  esac
done

current="$(grep -m1 -E '^[[:space:]]*CURRENT_PROJECT_VERSION = ' "$PBX" | sed -E 's/.*= ([0-9]+);/\1/')"
[[ "$current" =~ ^[0-9]+$ ]] || { echo "could not read CURRENT_PROJECT_VERSION from $PBX" >&2; exit 1; }
[ -n "$build" ] || build=$((current + 1))
[[ "$build" =~ ^[0-9]+$ ]] || { echo "build number must be a whole number, got '$build'" >&2; exit 2; }
if [ -n "$version" ]; then
  [[ "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "version must look like 1.2.3, got '$version'" >&2; exit 2; }
  sed -i '' -E "s/(MARKETING_VERSION = )[^;]+;/\1$version;/" "$PBX"
fi
sed -i '' -E "s/(CURRENT_PROJECT_VERSION = )[0-9]+;/\1$build;/" "$PBX"
echo "version $(grep -m1 'MARKETING_VERSION = ' "$PBX" | sed -E 's/.*= ([^;]+);/\1/'), build $build (was $current)"
