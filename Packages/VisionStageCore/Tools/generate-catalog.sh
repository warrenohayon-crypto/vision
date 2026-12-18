#!/bin/sh
# Regenerates Sources/VisionStageCore/Resources/ProductCatalog.json from the app's catalog code
# (VisionStage/ProductLibrary.swift + LibraryModels.swift), then checks parity field by field.
#
#   Tools/generate-catalog.sh          write the JSON and check it
#   Tools/generate-catalog.sh --check  only check that the committed JSON is up to date (CI)
#
# Needs only the macOS Swift toolchain. The app files are compiled as-is; nothing in the app changes.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
package="$(dirname "$here")"
repo="$(cd "$package/../.." && pwd)"
out="$package/Sources/VisionStageCore/Resources/ProductCatalog.json"
build="${TMPDIR:-/tmp}/visionstage-catalog-generator"
mkdir -p "$build"

swiftc -swift-version 5 -O -o "$build/CatalogGenerator" \
    "$repo/VisionStage/ProductLibrary.swift" \
    "$repo/VisionStage/LibraryModels.swift" \
    "$here/CatalogGenerator/AppStubs.swift" \
    "$here/CatalogGenerator/main.swift"

if [ "${1:-}" = "--check" ]; then
    "$build/CatalogGenerator" check "$out"
else
    "$build/CatalogGenerator" write "$out"
fi
