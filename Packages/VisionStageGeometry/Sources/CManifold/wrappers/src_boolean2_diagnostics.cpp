// Wrapper translation unit for the vendored Manifold v4.0.0 file manifold/src/boolean2_diagnostics.cpp (see ../README.md).
// Manifold's CMake build compiles with -ffp-contract=off (no fused multiply-add, so its geometric
// predicates round the same way everywhere) and its warnings are not ours to fix. SwiftPM only
// allows those flags as unsafeFlags, which a package dependency may not use, so the pragmas
// set them for the whole file instead.
#pragma clang fp contract(off)
#pragma clang diagnostic ignored "-Weverything"
#include "../manifold/src/boolean2_diagnostics.cpp"
