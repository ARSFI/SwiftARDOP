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
