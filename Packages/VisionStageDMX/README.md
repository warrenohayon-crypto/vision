# VisionStageDMX

Live DMX input for previz (card L2-01): sACN (ANSI E1.31) and Art-Net 4 in, merged per universe,
turned into per-fixture states (`FixtureLiveState`, in the core) through the patch and the
fixtures' GDTF channel functions. Research: `docs/research/R-07.md`.

```
socket thread                              main actor, once per displayed frame
DMXReceiver ─ parse ─▶ UniverseStore ──── snapshot() ──▶ LiveFixtureMap.states() ──▶ DocumentRenderer.setLiveStates()
 (BSD UDP)   (pure)    (Mutex, merge)      (512 B copies)  (FixtureEvaluator)          (beam transforms + colour buckets)
```

`swift test` runs everything on this Mac, including loopback socket tests on free ports.
`swift run dmx-send --help` is a test sender (localhost only unless told otherwise).

## Protocol decisions

| Topic | Decision | Source |
|---|---|---|
| sACN packet layout | R-07 §2.1 offsets; parser checked against a hand-built packet | `sacn` crate / libe131 via R-07 — **ANSI text not read (HTTP 403)** |
| sACN universes | 1…63999, multicast `239.255.hi.lo`, port 5568 | same — UNVERIFIED against the standard |
| sACN sequence | drop when `(new − last)` as Int8 is in −19…0 | R-07 (crate constant) — UNVERIFIED |
| sACN timeout | 2.5 s without a packet removes the source | R-07 (crate constant) — UNVERIFIED |
| sACN `Stream_Terminated` | removes the source at once | UNVERIFIED |
| sACN `Preview_Data` | **accepted** by default (VisionStage is a visualiser, which preview data is for); `acceptPreview = false` drops it | our decision |
| Start codes | 0x00 levels; 0xDD per-address priority (sACN only; 0 = "not sourcing"); all others dropped | 0xDD semantics from common practice — UNVERIFIED |
| Extended sACN packets (sync, discovery) | skipped; sync not honoured (frames apply on arrival) | our decision |
| Merge | per slot: highest priority wins (per-address priority when the source sent one), ties merge HTP | E1.31 leaves ties to the receiver per R-07 — UNVERIFIED |
| Art-Net sources | one per sender IP + `Physical`; merged with sACN at priority 100 (`artNetPriority`) | Art-Net 4 "Data Merging" (read) |
| Art-Net merge | HTP like ties above; no two-source limit | Art-Net 4 allows HTP or LTP; our choice |
| Art-Net timeout | 10 s | Art-Net 4: "held in the merge buffer for 10 seconds" (read) |
| Art-Net sequence | same window as sACN; 0 disables | Art-Net 4: 0x00 disables (read) |
| ArtSync | recognised, ignored (frames apply on arrival) | Art-Net 4 allows non-synchronous mode (read) |
| Loss of all sources | merged levels **held** (look stays), universe shown as not live | Art-Net 4: "the output holds the last merge result" (read) |
| ArtPollReply | 239 bytes, Style `StVisual` (0x06), up to 4 ports per reply sharing Net+Sub-Net, `BindIndex` 1…n, unicast to the poller's IP:6454 after 0–1 s, `Status2` bit 3 (15-bit Port-Address) | Art-Net 4 ArtPollReply table (read); offsets tested in `ProtocolTests.pollReplyLayout` |
| Oem code | 0x00FF (unassigned); ESTA code 0 | **Open:** Artistic Licence asks implementers to request an OemCode |
| Universe numbering | patch universe *n* = sACN universe *n*; Art-Net Port-Address *n* = universe *n* (Art-Net 4 deprecates Port-Address 0). Option `portAddressZeroIsUniverseOne` for consoles that number from 0 | our decision (setting in the Live Input panel) |

Art-Net™ Designed by and Copyright Artistic Licence.

## Fixture mapping

- GDTF fixtures: the mode's channels with their functions are read at run time from the GDTF file the
  document holds (`GDTFDMXLayoutReader` in VisionStageInterchange). Nothing is added to the document.
- Catalog fixtures (no GDTF): driven only when the patch sheet has a channel count for their product,
  through `DefaultProfile` (moving heads: Pan, Tilt, Dimmer, R, G, B, Shutter, Zoom; 3 channels: R, G, B;
  otherwise Dimmer, R, G, B, Shutter, Zoom). Others are listed as skipped with the reason.
- Attributes read: see `FixtureEvaluator`. Gobos, prisms, focus, CTO and control channels are ignored.

## Platforms

- macOS: no entitlement; the sandboxed app needs incoming + outgoing network (`ENABLE_INCOMING/OUTGOING_NETWORK_CONNECTIONS`).
- iOS, iPadOS, visionOS: receiving multicast **or broadcast** (sACN groups, broadcast ArtPoll) needs
  `com.apple.developer.networking.multicast`, which Apple must grant (human task H10). Until then,
  unicast sACN and unicast Art-Net to the device's IP still work; sending ArtPollReply triggers the
  local-network prompt (`NSLocalNetworkUsageDescription`). The entitlement file is
  `Signing/VisionStage-Multicast.entitlements`; device builds use it through
  `CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*/xros*] = $(VS_MULTICAST_ENTITLEMENTS)`, empty until the App ID
  has the capability (set `VS_MULTICAST_ENTITLEMENTS = Signing/VisionStage-Multicast.entitlements` then;
  earlier, device signing fails).
- `SO_REUSEPORT` lets another app share 5568/6454; each unicast datagram then reaches one socket only.
  For the same reason the app runs one receiver: live input follows one document at a time.

## End to end on a Mac

`scripts/live-input-e2e.sh <output dir>` sends sACN with `dmx-send` to 127.0.0.1 and to the multicast
group on lo0, checks fixture states (default profile and a GDTF fixture), the drawn beams and offscreen
renders, and measures sender-to-beams latency. Not part of `scripts/test-all.sh` (it needs the GPU).

## Live input and cue playback (L3-01)

Live states no longer go straight to the renderer: the app's `FixtureOutputHub` (one per document)
is the only caller of `DocumentRenderer.setLiveStates`, and layers, per fixture, highest first:

1. **live DMX input** — the whole fixture, while Live Input runs and the fixture's universe has data;
2. the Looks & Cues **programmer** (only the attributes it sets);
3. **cue playback** (`CuePlayer` in the core);
4. the designed beam.

A console in the room is the ground truth, so it wins. `LiveFixtureMap.states` lists only fixtures
whose universe has received a packet, so turning Live Input on with no console sending leaves
playback visible; once a console sends, its fixtures follow the console (held levels included).
The merge is `FixtureOutputMerge` in VisionStageCore.
