# ARDOP test vectors

Recorded reference waveforms and their decoded payloads.  These define
"correct" for `ARDOPCore`.

Planned sources:

1. **ARDOP_Win** (Phil Sherrod, ARSFI/ARDOP) — one capture per classic
   frame type, with its payload.  Record the ARSFI/ARDOP commit and
   ARDOP_Win version each capture came from.
2. **ardopcf** (classic protocol only) — interim reference until (1)
   arrives.

Suggested layout: `<frame-type>/<name>.wav` + `<name>.json` (frame type,
payload hex, sample rate, drive level, source + version).

## `ardopcf/` (interim reference, recorded 2026-11-11)

One capture per classic 4FSK frame type from ardopcf 1.0.4.1.3 (`pflarue/ardop`
`346b0c5` plus MacWinlink's UID patch), produced by
`Tools/SwiftARDOPTools/Scripts/ardopcf_backtoback.py` (NOSOUND device, `-T`,
`TXFRAME` with random full-length data, 240 ms leader, session ID `3F`).
Each `<frame>.wav` has a `<frame>.json` sidecar with the frame type, payload
and provenance.  The captures stop at the last data sample, so a streaming
receiver needs trailing silence appended.
