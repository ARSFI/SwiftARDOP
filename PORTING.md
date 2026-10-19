# Porting log: ARDOP_Win → SwiftARDOP

**Upstream:** [ARSFI/ARDOP](https://github.com/ARSFI/ARDOP) (private), working
source in `ARDOP_Win/` (VB.NET, Phil Sherrod).  Local clone:
`~/Developer/Winlink/ARDOP`.

**Last synced upstream commit:** `c603e1ae859e7f115c8fe55813c17e7e0ba484a0`
(2026-10-15, ARDOP 1.0.3.0, "Improve ARDOP multipath performance and
high-latitude recovery").  Keep `ARDOP.upstreamCommit` in
`Sources/ARDOP/ARDOP.swift` in step with this line.

## Sync procedure

1. `git -C ~/Developer/Winlink/ARDOP pull`
2. `git -C ~/Developer/Winlink/ARDOP diff <last-synced>..HEAD -- ARDOP_Win/`
3. For each changed VB file, find its row below, port the change, and
   update that row's **Synced at** column.
4. Update the "Last synced upstream commit" line and `ARDOP.upstreamCommit`.
5. Note anything deliberately not ported, and why, in the row.

## Phases

- **Phase 1 — classic core.**  Frame types, 4FSK/PSK/16QAM, Reed-Solomon,
  ARQ, busy detection.  Interoperates with every ARDOP station,
  including ardopcf.  Ships once it can replace ardopcf in MacWinlink.
- **Phase 2 — negotiated modes** (OFDM, LDPC, adaptive rate, high
  latitude).  **Waits until upstream freezes it:** the
  "Experimental capability handshake" header is gone from
  `Negotiation.vb`, `Permit2400` no longer depends on the
  `ARDOP_WIDE_EXPERIMENT` environment variable (`LaboratoryOptions.vb`),
  the capability version stops changing, and it ships in Winlink Express
  or RMS Trimode.
- **Licensing gate for Phase 2:** the LDPC code adapts Codec2 tables and
  encoder under LGPL 2.1 (`ARDOP_Win/Acknowledgments.txt`).  It must live
  in its own target (or package) and ARSFI must decide how that fits Mac
  App Store distribution before it ships.

## File map

| ARDOP_Win file | Lines (c603e1a) | Swift target | Phase | Status | Synced at | Notes |
|---|---:|---|---|---|---|---|
| `FrameInfo.vb` | 847 | ARDOPCore | 1 | Not started | — | Frame type table, names, sizes |
| `EncodeModulate.vb` | 1834 | ARDOPCore | 1 | Not started | — | `intAmp = 26000` full-scale templates |
| `DemodulateDecode12K.vb` | 4031 | ARDOPCore | 1 | Not started | — | Largest file; OFDM branches are Phase 2 |
| `ReedSoloman8.vb` | 903 | ARDOPCore | 1 | Not started | — | Keep the Simon Rockliff notice |
| `FFT.vb` | 406 | ARDOPCore | 1 | Not started | — | Replace with Accelerate vDSP; keep tests bit-close |
| `AudioResampler.vb` | 102 | ARDOPCore | 1 | Not started | — | 48 kHz ↔ 12 kHz filtered conversion |
| `WaveTools.vb` | — | Tools / tests | 1 | Not started | — | WAV read/write for vectors |
| `ARDOPprotocol.vb` | 2819 | ARDOPProtocol | 1 (+2) | Not started | — | Classic ARQ first; negotiation hooks Phase 2 |
| `BusyDetector.vb` | 495 | ARDOPProtocol | 1 | Not started | — | |
| `Globals.vb` | 789 | split | 1 | Not started | — | Settings → typed config; state → owning types |
| `HostInterfaceNoIPWorks.vb` | 1582 | ARDOP | 1 | Not started | — | Behaviour only (command semantics, events); no TCP |
| `WasapiAudio.vb`, `WasapiNative.vb`, `DirectSoundAudio.vb`, `PortAudioVB.vb` | 600 / 507 / 333 / — | ARDOPAudio | 1 | Replace | — | CoreAudio, device by UID |
| `Negotiation.vb` | 640 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `ReliableSession.vb` | 632 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `RateFeedback.vb` | 366 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `CoherentOfdm.vb`, `OfdmFrame.vb`, `WideModulation.vb`, `OfdmAckTable.vb` | 584 / 317 / — / — | ARDOPCore | 2 | Waiting for freeze | — | |
| `Ldpc.vb`, `LdpcFrame.vb`, `LdpcTables.vb`, `OfdmLdpcTable.vb` | 317 / — / — / — | ARDOPLDPC (future) | 2 | Licensing gate | — | LGPL 2.1-derived |
| `HighLatitudePreference.vb`, `Guarded*.vb`, `LaboratoryOptions.vb`, `FrameDigest.vb` | — | — | 2 | Waiting for freeze | — | Research / experimental in c603e1a |
| `Main.vb`, `TNCSetup.vb`, `Test.vb`, `About.vb`, `AddNoise.vb`, `Display*.vb`, `SessionActivity.vb`, `SignalQuality.vb`, `Logs.vb`, `Settings.vb`, `INIFile.vb`, `ApplicationEvents.vb`, `RuntimeRequirements.vb`, `BusyRecording.vb`, `Channel.vb`, `CMedia.vb` | — | — | — | Not ported | — | Windows UI / app plumbing; MacWinlink owns UI.  `Test.vb`, `AddNoise.vb`, `Channel.vb` may inform test tools |
| `Radio.vb` | 2608 | — | — | Not ported | — | Rig control is SwiftRigControl's job |

Fill in the "—" line counts as each file is opened.
