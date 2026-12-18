#!/bin/sh
# Regenerates Sources/VisionStageCore/Resources/ProductCatalog.json from the Phase 0 catalog code
# (Tools/CatalogGenerator/CatalogSource/ProductLibrary.swift + LibraryModels.swift, moved out of the
# app by F-08 because the app now reads the JSON), then checks parity field by field.
#
#   Tools/generate-catalog.sh          write the JSON and check it
#   Tools/generate-catalog.sh --check  only check that the committed JSON is up to date (CI)
#
# Needs only the macOS Swift toolchain. The catalog source files are compiled as-is.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
package="$(dirname "$here")"
out="$package/Sources/VisionStageCore/Resources/ProductCatalog.json"
build="${TMPDIR:-/tmp}/visionstage-catalog-generator"
mkdir -p "$build"

swiftc -swift-version 5 -O -o "$build/CatalogGenerator" \
    "$here/CatalogGenerator/CatalogSource/ProductLibrary.swift" \
    "$here/CatalogGenerator/CatalogSource/LibraryModels.swift" \
    "$here/CatalogGenerator/AppStubs.swift" \
    "$here/CatalogGenerator/main.swift"

if [ "${1:-}" = "--check" ]; then
    "$build/CatalogGenerator" check "$out"
else
    "$build/CatalogGenerator" write "$out"
fi
