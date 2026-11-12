# Porting log: ARDOP_Win → SwiftARDOP

**Upstream:** [ARSFI/ARDOP](https://github.com/ARSFI/ARDOP) (private), working
source in `ARDOP_Win/` (VB.NET, Phil Sherrod).  Local clone:
`~/Developer/Winlink/ARDOP`.

**Classic shipping baseline:** `bc11cb3` (ARDOP 1.0.2.9, 2026-07-20), the
last classic-only release.  Its only DSP change over 1.0.2.8 (`5d8cfeb`) is
overflow and non-finite guarding in `Compute4FSKSN`.  Keep
`ARDOP.upstreamCommit` in `Sources/ARDOP/ARDOP.swift` in step with this line.

**Experimental tree:** upstream `main` is at `48f2ae5` (file version 1.0.3.3,
2026-11-05; last checked 2026-11-11).  Everything after `bc11cb3` is the
negotiated OFDM/LDPC, guarded-startup, high-latitude and crest-reduction work.
It is tracked for Phase 2 but is not a porting source until it ships in
Winlink Express; see "Upstream watch items" below for the parts that touch
classic behaviour.  Port classic routines from `bc11cb3`
(`git -C ~/Developer/Winlink/ARDOP archive bc11cb3 ARDOP_Win | tar -x -C /tmp/ardop-1029`),
not from `main`, because `main` has laboratory changes inside classic
functions.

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
| `FrameInfo.vb` | 847 | ARDOPCore | 1 | In progress | `bc11cb3` | Classic frame catalogue, ARQ ladders, timing, and type parity ported in `FrameCatalog.swift`; experimental negotiated modes excluded. |
| `EncodeModulate.vb` | 1834 | ARDOPCore | 1 | In progress | `bc11cb3` | Classic header, per-carrier block construction, CRC, RS encoding, and unfiltered 4FSK frame-ID waveform ported in `FrameEncoder.swift` and `FSKFrameIdentifierModulator.swift`; payload modulation and transmit filtering remain. |
| `DemodulateDecode12K.vb` | 4365 (bc11cb3: 3,7xx) | ARDOPCore | 1 | In progress | `bc11cb3` | Ported: Goertzel family (`Goertzel.swift`); `MixNCOFilter`, `FSMixFilter2000Hz`, `InitializeMixedSamples`, `Filter75Hz` (`ReceiveFrontEnd.swift`); `Demod1Car4FSK`, `Demod1Car4FSK600bd`, `Track1Car4FSK*`, `DemodFrameType4FSK`, `Decode1Car4FSKFromTones`, `ComputeDecodeDistance` (`FSKDemodulator.swift`); `SearchFor2ToneLeader3`, `SpectralPeakLocator`, `EnvelopeCorrelator`, `Acquire2ToneLeaderSymbolFraming`, `AcquireFrameSyncRSB`, `Acquire4FSKFrameType`/`MinimalDistanceFrameType`, `DecodeACKNAK` and `Main.Update4FSKConstellation`'s quality figure (`LeaderAcquisition.swift`); whole-frame 4FSK decode (`FSKFrameDemodulator.swift`).  VB `CInt` ties-to-even rounding is mirrored wherever upstream stores a Double into an Int32 (`Int32.vb`).  Deliberately not ported, unused upstream at 1.0.2.9: `Filter150Hz`, `LPF2800_12000SR`, `MixNCOFilterPrefilter`, `QuinnSpectralPeakLocator`.  Remaining: `Compute4FSKSN`, control-frame decoders (ConReq, ConAck, ID, Ping, PingAck), memory-ARQ tone averaging in `DemodDecode4FSKData`/`Decode4FSK600bdData`, PSK/16QAM. |
| `ReedSoloman8.vb` | 903 | ARDOPCore | 1 | In progress | `bc11cb3` | Systematic shortened RS(255, k) encoder and clean-codeword receive validation ported in `ReedSolomon.swift`; correction remains to be validated against captured vectors. Simon Rockliff notice retained. |
| `FFT.vb` | 406 | ARDOPCore | 1 | Not started | — | Replace with Accelerate vDSP; keep tests bit-close |
| `AudioResampler.vb` | 102 | ARDOPCore | 1 | Not started | — | 48 kHz ↔ 12 kHz filtered conversion |
| `WaveTools.vb` | — | Tools / tests | 1 | Not started | — | WAV read/write for vectors |
| `ARDOPprotocol.vb` | 2819 | ARDOPProtocol | 1 (+2) | In progress | `5d8cfeb` | Actor-owned host-visible classic ARQ state transitions ported in `ARDOPARQSession.swift`; the receive half of `ProcessNewSamples` (sample buffering, the five-state acquisition chain, `DiscardOldSamples`, frame-completion wait) ported as `ARDOPFrameReceiver` in ARDOPCore, with the protocol decisions it embeds (BREAK replies, skipped decodes) left for the ARQ layer via `abandonFrame()`; frame exchange, timers, retries, and negotiation remain.  1.0.2.9 (`bc11cb3`) adds prompt cancellation of a pending negotiation on host DISCONNECT; port it with the ARQ engine. |
| `BusyDetector.vb` | 495 | ARDOPProtocol | 1 | Not started | — | |
| `Globals.vb` | 789 | split | 1 | In progress | `bc11cb3` | Frame-type-aware CRC-16 and callsign session-ID CRC-8 ported in `CRC16.swift` and `CRC8.swift`; settings and shared state remain to be split into owning types. |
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

## Deliberate deviations

Receiver-internal choices that differ from ARDOP_Win.  None changes on-air
bytes, frame selection, timing or host-visible behaviour.

| Where | Deviation | Why |
|---|---|---|
| `ARDOPLeaderSearch` | "20 s since the last good frame-type decode" is measured on the 12 kHz sample clock, not the wall clock. | Identical in real time; deterministic in tests. |
| `ARDOPFrameTypeDecoder` | Non-matching-copy branches compare the two *minimum* distances. | 1.0.2.9 compared against the distance of the last candidate examined (`dblDistance1/2`), a bug upstream fixed on 2026-10-18 ("could prefer a weaker wrong type or reject a strong second copy"). |
| `ARDOPFSKDemodulator.refine600BaudTiming` | Before a 600 baud frame is demodulated, the data pointer is refined over one symbol period using the first 48 data symbols' tone separation. | ARDOP_Win's envelope correlator peak is broad (0.3 % across ±8 samples) and the 1500 Hz phase check is ambiguous every 4 samples, so leader framing lands up to ±8 samples off.  Harmless at 50/100 baud; at 600 baud (20-sample symbols) it put ardopcf's own captures at the RS limit and one in two long frames failed.  ardopcf addresses the same weakness with a sliding-DFT tracker and has disabled `Track1Car4FSK600bd`.  Upstream's tracker is kept after the refined start. |
| `ARDOPGoertzel` | Window tables are precomputed for N = 240, 480, 1200. | Upstream rebuilds one cached window on each change of N; no numeric difference. |
| `ARDOPReceiveFrontEnd.mixedAndFiltered` | One-shot captures are padded with the filter delay plus 0.5 % of their length. | Stand-in for upstream's `SamplesToComplete` allowance in the non-streaming test paths. |

## Upstream watch items

Changes in the experimental tree (after `bc11cb3`) that alter *classic*
behaviour.  None is in a shipped release; none is ported.  Re-check each when
a release ships.

| First seen | Where | What | Decision |
|---|---|---|---|
| `8190b31` (2026-10-29) | `EncodeModulate.vb` ModPSK/ModQAM/Mod4FSKData/Mod4FSK600BdData | Every classic data frame (0x40–0x7D) is passed through `CrestReduction.Process` after its transmit filter, changing the on-air waveform.  Commented as a "symmetric isolated CFR comparison". | Not ported.  Receiver-agnostic, but it is a transmit waveform change; port only if it ships. |
| after `c603e1a` | `DemodulateDecode12K.vb` `CorrectRawDataWithRS` | "LAB EXPERIMENT": requires RS parity to verify in addition to the CRC. | Not ported; 1.0.2.9 semantics (RS decode then CRC) are the spec. |
| after `c603e1a` | `DemodulateDecode12K.vb` Goertzel routines | Loop restructured to drop the per-sample final-step branch. | Mathematically identical; Swift port already has that shape. |
| `0ae23b8`–`034acdd` | `EncodeModulate.vb` `Encode4FSKIDFrame` | `strGridSquare = "NO-GS"` fallback when the host has not set GRIDSQUARE. | Harmless robustness fix; adopt when the ID frame encoder is ported. |
| `8190b31` | `BusyDetector.vb` | Rewritten, then restored to the 1.0.2.9 decision thresholds with impulse/ringing qualification added. | Port the 1.0.2.9 file. |
| `8190b31` | `ARDOP_Win/Documentation/ARDOP TNC Interface Specification.pdf` | Source-reviewed host interface spec (68 commands). | Reference for the `ARDOP` API layer. |

## Sync log

| Date | Upstream `main` | Result |
|---|---|---|
| 2026-11-11 | `48f2ae5` (1.0.3.3) | Six new commits since `c603e1a`, all experimental.  Phase 2 freeze criteria unmet: `Negotiation.vb` still headed "Experimental capability handshake", `Permit2400` still env-gated, capability version re-frozen 2026-10-11, commits state field testing continues.  Classic baseline moved to `bc11cb3` (1.0.2.9). |
