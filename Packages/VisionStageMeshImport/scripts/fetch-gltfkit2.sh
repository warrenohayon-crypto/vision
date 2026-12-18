#!/bin/zsh
# Downloads GLTFKit2 0.5.15 (MIT; prebuilt XCFramework with macOS, iOS and visionOS slices),
# checks its sha256 (the one in GLTFKit2's own Package.swift) and unpacks it into the
# git-ignored Vendor/GLTFKit2.xcframework that VisionStageMeshImport links.
#
#   Packages/VisionStageMeshImport/scripts/fetch-gltfkit2.sh
set -euo pipefail
VERSION=0.5.15
SHA256=9d0c338282acce4986494aa02a5f1495278f56c60d43f31453fefea6875b4928
PKG=${0:A:h:h}
TMP=$(mktemp -d); trap 'rm -rf $TMP' EXIT
curl -fsSL -o $TMP/GLTFKit2.xcframework.zip https://github.com/warrenm/GLTFKit2/releases/download/$VERSION/GLTFKit2.xcframework.zip
[[ $(shasum -a 256 $TMP/GLTFKit2.xcframework.zip | cut -d' ' -f1) == $SHA256 ]] || { echo "GLTFKit2 checksum mismatch" >&2; exit 1; }
mkdir -p $PKG/Vendor && rm -rf $PKG/Vendor/GLTFKit2.xcframework
unzip -q $TMP/GLTFKit2.xcframework.zip -d $TMP/x
mv $TMP/x/GLTFKit2.xcframework $PKG/Vendor/
echo "wrote $PKG/Vendor/GLTFKit2.xcframework"
