# SwiftARDOPTools

Developer tools for SwiftARDOP.  A separate SwiftPM package so MacWinlink
never builds or links them.

```bash
cd Tools/SwiftARDOPTools
swift build -c release
```

## `ardop-b2b`

Reads and writes ARDOP's native 12 kHz, 16-bit mono PCM WAV — the format of
ardopcf `-T` captures and of ARDOP_Win's `EncodeModulate.CreateWaveStream`.

```bash
ardop-b2b decode <in.wav> <sessionHex>
ardop-b2b encode <frameTypeHex> <payloadHex> <sessionHex> <leaderSymbols> <out.wav>
```

FEC frames use session ID `3F`.  ARDOP's default 240 ms leader is 12 symbols.

## Back-to-back test against ardopcf

`Scripts/ardopcf_backtoback.py` checks classic 4FSK interoperability in both
directions with no audio hardware, using the ardopcf binary bundled with
MacWinlink (override with `--ardopcf`):

- **ardopcf → SwiftARDOP:** ardopcf runs on its `NOSOUND` dummy device with
  `-T`; the `TXFRAME` host command sends each frame type with full-length
  random data.  `ardop-b2b decode` must reproduce the payload ardopcf logged.
- **SwiftARDOP → ardopcf:** `ardop-b2b encode` writes each frame;
  `ardopcf --decodewav` in `PROTOCOLMODE RXO` must decode the same payload.

It uses host ports 18515/18516, so a running MacWinlink is unaffected.
Exit status is non-zero on any mismatch.

### Results

2026-10-21, ardopcf 1.0.4.1.3 (`pflarue/ardop` `346b0c5` plus MacWinlink's
UID patch) against SwiftARDOP `4ede107`: all ten classic 4FSK frame types
(200.50S, 500.100S, 500.100, 2000.600S, 2000.600; even and odd) match
byte-for-byte in both directions.  ardopcf reports quality 100 for
SwiftARDOP's 200/500 Hz frames and 94–95 for 600 baud, which SwiftARDOP does
not filter yet.

Not covered yet, because it isn't ported: ARQ exchanges, PSK/16QAM,
Reed-Solomon correction, streaming acquisition (the receiver currently needs
the session ID and the whole buffer), and 48 kHz audio input.  ardopcf is the
interim reference; ARDOP_Win captures remain the spec.
