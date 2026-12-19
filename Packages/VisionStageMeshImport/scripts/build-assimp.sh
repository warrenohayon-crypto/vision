#!/bin/zsh
# Builds the trimmed Assimp XCFramework that VisionStageMeshImport links (I-06, recipe from R-03).
#
#   Packages/VisionStageMeshImport/scripts/build-assimp.sh
#
# - Downloads Assimp v6.0.6 (BSD-3) and checks its sha256, so every build starts from the same source.
# - Builds static libraries with only the FBX, 3DS and COLLADA importers, no exporters, system zlib.
# - Slices: macOS (arm64 + x86_64: a Release Mac archive is universal), visionOS device, visionOS simulator, iOS device, iOS simulator (arm64).
# - Writes Vendor/Assimp.xcframework (git-ignored) with a `CAssimp` module map in its headers.
#
# Needs Xcode 26 with the visionOS SDK (the simulator runtime is not needed) plus cmake and ninja on
# PATH (`python3 -m venv v && v/bin/pip install cmake ninja` is enough). Takes about 4 minutes.
# Env: ASSIMP_WORK (scratch dir, default $TMPDIR/visionstage-assimp), JOBS (default 8).
set -euo pipefail
TAG=v6.0.6
SHA256=5f7ed412b76575621df0525a762b31da5874afff352b3a890c6308db4ac7204c
PKG=${0:A:h:h}
WORK=${ASSIMP_WORK:-${TMPDIR:-/tmp}/visionstage-assimp}
JOBS=${JOBS:-8}
command -v cmake >/dev/null && command -v ninja >/dev/null || { echo "cmake and ninja must be on PATH" >&2; exit 1; }
mkdir -p $WORK && cd $WORK
TARBALL=assimp-${TAG#v}.tar.gz
[[ -f $TARBALL ]] || curl -fsSL -o $TARBALL https://github.com/assimp/assimp/archive/refs/tags/$TAG.tar.gz
[[ $(shasum -a 256 $TARBALL | cut -d' ' -f1) == $SHA256 ]] || { echo "Assimp source checksum mismatch" >&2; exit 1; }
SRC=$WORK/assimp-${TAG#v}
[[ -d $SRC ]] || tar xzf $TARBALL

TRIM=(-DASSIMP_BUILD_ALL_IMPORTERS_BY_DEFAULT=OFF -DASSIMP_BUILD_FBX_IMPORTER=ON -DASSIMP_BUILD_3DS_IMPORTER=ON
      -DASSIMP_BUILD_COLLADA_IMPORTER=ON -DASSIMP_NO_EXPORT=ON -DASSIMP_BUILD_ZLIB=OFF)
build() { # <slice> <system name> <sysroot> <deployment target> [architectures, default arm64]
  local dir=$WORK/build/$1 sys=() archs=${5:-arm64}
  [[ $2 != macOS ]] && sys=(-DCMAKE_SYSTEM_NAME=$2 -DCMAKE_OSX_SYSROOT=$3)
  echo "building $1"
  cmake -G Ninja -S $SRC -B $dir -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=$4 $sys \
    "-DCMAKE_OSX_ARCHITECTURES=$archs" -DBUILD_SHARED_LIBS=OFF -DASSIMP_BUILD_TESTS=OFF -DASSIMP_BUILD_ASSIMP_TOOLS=OFF \
    -DASSIMP_INSTALL=OFF -DASSIMP_WARNINGS_AS_ERRORS=OFF -DASSIMP_IGNORE_GIT_HASH=ON \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY $TRIM > $WORK/$1-configure.log
  cmake --build $dir -j$JOBS > $WORK/$1-build.log
}
build mac macOS macosx 14.0 'arm64;x86_64'
build xros visionOS xros 2.0
build xrsim visionOS xrsimulator 2.0
build ios iOS iphoneos 17.0
build iossim iOS iphonesimulator 17.0

# Public headers plus the generated config, and a module map so Swift can `import CAssimp`.
HDR=$WORK/headers; rm -rf $HDR; mkdir -p $HDR
cp -R $SRC/include/assimp $HDR/ && cp $WORK/build/mac/include/assimp/{config.h,revision.h} $HDR/assimp/
rm -f $HDR/assimp/module.modulemap
cat > $HDR/CAssimp.h <<'H'
#include <assimp/cimport.h>
#include <assimp/scene.h>
#include <assimp/postprocess.h>
#include <assimp/metadata.h>
#include <assimp/material.h>
#include <assimp/version.h>
H
cat > $HDR/module.modulemap <<'M'
module CAssimp {
    header "CAssimp.h"
    link "c++"
    link "z"
    export *
}
M
OUT=$PKG/Vendor/Assimp.xcframework
rm -rf $OUT; mkdir -p $PKG/Vendor
args=(); for s in mac xros xrsim ios iossim; do args+=(-library $WORK/build/$s/lib/libassimp.a -headers $HDR); done
xcodebuild -create-xcframework $args -output $OUT > /dev/null
echo "wrote $OUT"
du -sh $OUT
