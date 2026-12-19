#!/bin/bash
# Live DMX input end to end on this Mac (card L2-01): builds the `dmx-send` test sender
# (Packages/VisionStageDMX) and AppTests/LiveInputE2E.swift with the app's sources (the same
# build as scripts/render-viewport.sh), then sends sACN to 127.0.0.1 and to the multicast group on
# lo0, checks fixture states and beams, renders the 3D view offscreen before and after
# (live-0-design.png, live-1-moved-red.png, live-2-dimmed.png in <output dir>) and measures
# the latency from the sender to the beams. Nothing leaves this Mac (loopback, multicast TTL 0).
#
# Usage: scripts/live-input-e2e.sh <output dir>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 1 ] || { echo "usage: $0 <output dir>" >&2; exit 2; }
PKG="$ROOT/Packages/VisionStageDMX"
(cd "$PKG" && swift build -c release --product dmx-send >/dev/null)
DMX_SEND="$(cd "$PKG" && swift build -c release --show-bin-path)/dmx-send" \
RV_MAIN="$ROOT/AppTests/LiveInputE2E.swift" "$ROOT/scripts/render-viewport.sh" "$1"
