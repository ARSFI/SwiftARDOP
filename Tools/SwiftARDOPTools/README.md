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
ardop-b2b decode <in.wav> <sessionHex>      # exhaustive frame-ID search (test aid)
ardop-b2b stream <in.wav> [sessionHex]      # streaming receiver, 100 ms blocks; session => connected
ardop-b2b encode <frameTypeHex> <payloadHex> <sessionHex> <leaderSymbols> <out.wav>
ardop-b2b control <kind> <args...> <leaderSymbols> <out.wav>
ardop-b2b devices                                   # CoreAudio devices and UIDs
ardop-b2b session <deviceUID> [bytes] [bandwidth]   # two SwiftARDOP modems on one device
ardop-b2b peer <deviceUID> <mycall> [target bytes] [bandwidth]   # one station, for ardopcf
ardop-b2b hostpeer <device> <mycall>                # answering station driven by host command lines
    conreq <my> <target> <bw e.g. 500M|2000F> | ping <my> <target> | id <call> <grid>
    conack <typeHex> <leaderMs> <sessionHex> | pingack <sn> <quality>
    ack <quality> <sessionHex> | nak <quality> <sessionHex> | short <typeHex> <sessionHex>
```

`stream` appends a second of silence to the capture, because ardopcf's `-T`
files end at the last data sample and the receiver, like ARDOP_Win, waits for
the frame length plus 0.5 % before decoding.

FEC frames use session ID `3F`.  ARDOP's default 240 ms leader is 12 symbols.

## `ardop-monitor`

A one-station SwiftUI harness: pick capture and playback devices, set the
callsign and ARQ bandwidth, Start, then ARQCALL / PING / Send ID / Two-tone.
The window is `ARDOPMonitorView` (ARDOP_Win's waterfall or spectrum,
constellation, receive level, state, frame and status labels; right-click
the waterfall for Waterfall / Spectrum / Disable), with the host-command
log below.  Every action is an `ARDOPHostInterface` command line.  There is
no rig control: use BlackHole against ardopcf, or a radio keyed by VOX.

```bash
swift run ardop-monitor
```

## Weak-signal comparison against ardopcf

`Scripts/ardopcf_channel.py` sends each classic frame from each modem
through `ardop-b2b channel` (ARDOP_Win's Channel.vb noise, plus optional
`--offset`, `--ppm`, `--fading good|moderate|poor|flutter`) and decodes the
same WAVs with both receivers; see PORTING.md, "Weak-signal measurements".

## Back-to-back test against ardopcf

`Scripts/ardopcf_backtoback.py` checks classic 4FSK interoperability in both
directions with no audio hardware, using the ardopcf binary bundled with
MacWinlink (override with `--ardopcf`):

- **ardopcf → SwiftARDOP:** ardopcf runs on its `NOSOUND` dummy device with
  `-T`; the `TXFRAME` host command sends each frame type with full-length
  random data.  `ardop-b2b stream` (leader search, symbol framing, frame
  sync, minimal-distance frame type, decode) must reproduce the payload
  ardopcf logged.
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

2026-11-11, same ardopcf, against SwiftARDOP with the streaming receiver
(`ARDOPFrameReceiver`): all ten frame types match both ways.  ardopcf's
captures are now kept as reference vectors in
`Tests/ARDOPCoreTests/Vectors/ardopcf/` and decoded by `ReferenceVectorTests`.
SwiftARDOP reports quality 97–98 for ardopcf's 50/100 baud frames and 76–78
for its 600 baud frames (which pass through ardopcf's 2000 Hz transmit
filter).  Still not covered: ARQ exchanges, PSK/16QAM, control frames.

2026-11-12, same ardopcf: 24 of 24 frame kinds match both ways, the ten
data frames plus ConReq (MAX and FORCED), Ping, IDFrame, ConAck, PingAck,
DataACK, DataNAK, BREAK, IDLE, DISC, END, ConRejBusy and ConRejBW.  600 baud
frames are now sent through the 2000 Hz transmit filter with the trailer;
ardopcf reports quality 92–93 for them.  Still not covered: ARQ exchanges,
PSK/16QAM.

2026-11-14, same ardopcf: all 76 classic frame kinds match both ways, adding
every 4PSK, 8PSK and 16QAM frame at 200, 500, 1000 and 2000 Hz.  ardopcf
truncates long debug lines, so for 8PSK.2000 and 16QAM.2000 only the logged
prefix (about 676 bytes) of its payload can be compared in that direction.
ardopcf reports quality 85 for SwiftARDOP's 4PSK and 68–71 for 8PSK/16QAM,
the same figures it gives its own frames.  Still not covered: ARQ exchanges.

## Real-time ARQ against ardopcf

`Scripts/ardopcf_arq.py` runs ardopcf and an `ardop-b2b peer` on the same
loopback device.  BlackHole 2ch mixes every output into its input, so the
two programs share one "radio channel"; each ignores its own audio while it
transmits.  It runs SwiftARDOP-calls-ardopcf and ardopcf-calls-SwiftARDOP,
driving ardopcf through its host TCP ports (18525/18526), and compares the
delivered bytes.  `ARDOP_B2B_RECORD=file.wav` makes the peer record
everything it captures, for offline decoding with `ardopcf --decodewav` or
`ardop-b2b stream`.

```bash
Scripts/ardopcf_arq.py --bytes 2000 --bw 2000MAX
```

2026-11-16: both directions MATCH at 300 bytes/500MAX and 2000 bytes/2000MAX.
The first live run exposed a real bug that the WAV harness could not: the
resampler held back the final ~50 ms of every transmission, clipping the
last header symbols of short frames.  Transmissions are now flushed with
end-of-stream.

`--hostpeer` runs the answering SwiftARDOP station through `ARDOPHostInterface`
command lines only (CAPTURE, PLAYBACK, CODEC TRUE, …), as MacWinlink will.
2026-11-16: ardopcf calling a host-driven SwiftARDOP station, 300 bytes at
500MAX: MATCH.
