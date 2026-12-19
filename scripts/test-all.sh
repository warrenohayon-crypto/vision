#!/bin/bash
# Runs every automated check in the repo and exits non-zero if any fails:
# each Swift package's tests, the app type-check for all platforms, the app-logic checks,
# AppLogicTests and the localization check.
# Usage: scripts/test-all.sh [--quick]   (--quick skips the slow renderer tests)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
quick=0; [ "${1:-}" = "--quick" ] && quick=1
failed=()
run() { # name, command...
  local name="$1"; shift
  local log; log="$(mktemp)"
  if "$@" >"$log" 2>&1; then
    echo "ok    $name  $(grep -E 'Test run with|passed|checks passed' "$log" | tail -1)"
  else
    echo "FAIL  $name"; tail -20 "$log"; failed+=("$name")
  fi
  rm -f "$log"
}
# A package's .build can hold a stale copy of a sibling package after that sibling's types change
# (seen twice: garbage IDs, missing symbols). Retry once from a clean build before failing.
package_test() (
  cd "$1" || exit 1
  swift test && exit 0
  echo "retrying $(basename "$1") from a clean build"
  rm -rf .build
  swift test
)
for pkg in "$ROOT"/Packages/*/; do
  name="$(basename "$pkg")"
  [ -f "$pkg/Package.swift" ] || continue
  [ $quick -eq 1 ] && [ "$name" = "VisionStageRender" ] && { echo "skip  $name (--quick)"; continue; }
  run "$name" package_test "$pkg"
done
run "typecheck (all platforms)" "$ROOT/scripts/typecheck-app.sh" all
run "app-logic checks" "$ROOT/scripts/test-app-logic.sh"
run "AppLogicTests" bash -c "cd '$ROOT/AppLogicTests' && swift test"
run "localization" python3 "$ROOT/scripts/check-localization.py"
if [ ${#failed[@]} -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "all checks passed"
