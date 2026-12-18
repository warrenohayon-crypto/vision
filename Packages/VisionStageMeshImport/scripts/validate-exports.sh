#!/bin/bash
# I-07: writes every generic 3D export format for the demo documents (and probe and edge-case
# documents), then validates them:
#   - .glb / .gltf with the Khronos glTF validator (npm `gltf-validator`, pinned, installed into a
#     cache folder outside the repo; needs node + npm). Any error fails the script.
#   - .usdz with `usdchecker --arkit --strict` when it is installed (macOS ships /usr/bin/usdchecker).
#     Any failed check or warning fails the script.
# Usage: Packages/VisionStageMeshImport/scripts/validate-exports.sh [output-folder]
set -euo pipefail
PKG="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-${TMPDIR:-/tmp}/visionstage-export-samples}"
VALIDATOR_VERSION="2.0.0-dev.3.10"
VALIDATOR_DIR="${GLTF_VALIDATOR_DIR:-${TMPDIR:-/tmp}/visionstage-gltf-validator-$VALIDATOR_VERSION}"

rm -rf "$OUT"; mkdir -p "$OUT"
echo "Writing samples to $OUT"
(cd "$PKG" && VISIONSTAGE_EXPORT_SAMPLES="$OUT" swift test --filter writeValidatorSamples >"$OUT/swift-test.log" 2>&1) || {
  tail -40 "$OUT/swift-test.log"; echo "sample export failed"; exit 1; }

if [ ! -d "$VALIDATOR_DIR/node_modules/gltf-validator" ]; then
  mkdir -p "$VALIDATOR_DIR"
  (cd "$VALIDATOR_DIR" && npm init -y >/dev/null && npm install --silent "gltf-validator@$VALIDATOR_VERSION" >/dev/null)
fi
cat > "$VALIDATOR_DIR/run.js" <<'JS'
const fs = require('fs'), path = require('path');
const validator = require(path.join(__dirname, 'node_modules', 'gltf-validator'));
(async () => {
  let failed = 0;
  for (const file of process.argv.slice(2)) {
    const report = await validator.validateBytes(new Uint8Array(fs.readFileSync(file)), {
      uri: path.basename(file), maxIssues: 0,
      externalResourceFunction: (uri) => Promise.reject(new Error('external resource ' + uri)),
    });
    const i = report.issues;
    console.log(`${path.basename(file)}: ${i.numErrors} errors, ${i.numWarnings} warnings, ${i.numInfos} infos, ${i.numHints} hints (validator ${report.validatorVersion})`);
    for (const m of i.messages) if (m.severity <= 1) console.log(`  [${m.severity === 0 ? 'error' : 'warning'}] ${m.code} ${m.pointer || ''}: ${m.message}`);
    if (i.numErrors > 0) failed++;
  }
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
JS

status=0
echo "== Khronos glTF validator"
node "$VALIDATOR_DIR/run.js" "$OUT"/*.glb "$OUT"/*.gltf || status=1

echo "== usdchecker --arkit --strict"
if command -v usdchecker >/dev/null; then
  for f in "$OUT"/*.usdz; do
    # usdchecker may print "Coding Error … already registered" from a race in its own validator
    # registry (it also does so for hand-written files); only its result line counts.
    if result=$(usdchecker --arkit --strict "$f" 2>/dev/null); then
      echo "$(basename "$f"): $(echo "$result" | tail -1)"
    else
      echo "$(basename "$f"): FAILED"; echo "$result"; status=1
    fi
  done
else
  echo "usdchecker not found; skipped"
fi
exit $status
