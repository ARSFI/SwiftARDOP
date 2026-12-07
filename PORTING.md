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
| `FrameInfo.vb` | 847 | ARDOPCore | 1 | Ported (classic) | `bc11cb3` | Classic frame catalogue, ARQ ladders, timing, and type parity ported in `FrameCatalog.swift`; experimental negotiated modes excluded. |
| `EncodeModulate.vb` | 1834 | ARDOPCore | 1 | Ported (classic) | `bc11cb3` | Ported: classic header and per-carrier block construction (`FrameEncoder.swift`); leader, frame-ID and single-carrier 4FSK waveforms incl. 600 baud (`FSKFrameIdentifierModulator.swift`); `AddTrailer` and all four `FSXmtFilter*_1500Hz` transmit filters (`FSKTransmitFilter.swift`); `EncodeARQConRequest`, `EncodePing`, `Encode4FSKIDFrame`, `Encode4FSKControl`, `EncodeConACKwTiming`, `EncodePingAck`, `EncodeDATAACK`, `EncodeDATANAK` (`ControlFrames.swift`).  `GeneratePSKTemplates`, `ModPSK`, `ModQAM`, `GetSym8PSK` (`PSKModulator.swift`).  `CWID` (`CWIdentifier.swift`); `ModTwoToneTest` (`ARDOPFSKFrameIdentifierModulator.twoToneTest`).  The transmitted waveform is bit-identical to ARDOP_Win's for every classic data frame (ARDOP_CPP M1 golden vectors).  Not ported: multi-carrier 4FSK templates (no classic frame uses them); `CreateWaveStream` (WAV output is in the tools, `ardop-b2b`). |
| `DemodulateDecode12K.vb` | 4365 (bc11cb3: 3,7xx) | ARDOPCore | 1 | Ported (classic) | `bc11cb3` | Ported: Goertzel family (`Goertzel.swift`); `MixNCOFilter`, `FSMixFilter2000Hz`, `InitializeMixedSamples`, `Filter75Hz` (`ReceiveFrontEnd.swift`); `Demod1Car4FSK`, `Demod1Car4FSK600bd`, `Track1Car4FSK*`, `DemodFrameType4FSK`, `Decode1Car4FSKFromTones`, `ComputeDecodeDistance` (`FSKDemodulator.swift`); `SearchFor2ToneLeader3`, `SpectralPeakLocator`, `EnvelopeCorrelator`, `Acquire2ToneLeaderSymbolFraming`, `AcquireFrameSyncRSB`, `Acquire4FSKFrameType`/`MinimalDistanceFrameType`, `DecodeACKNAK` and `Main.Update4FSKConstellation`'s quality figure (`LeaderAcquisition.swift`); whole-frame 4FSK decode (`FSKFrameDemodulator.swift`); `DemodDecode4FSKConReq`/`Ping`/`ID`/`ConACK`/`PingACK` and `Compute4FSKSN` (`ControlFrames.swift`); `CorrectRawDataWithRS` incl. its CRC-first acceptance (`FrameDecoder.swift`, `FrameReceiver.swift`); `Decode4FSK600bdData`'s block accumulation across repeats (`SixHundredBaudBlockAccumulator`).  VB `CInt` ties-to-even rounding is mirrored wherever upstream stores a Double into an Int32 (`Int32.vb`).  Deliberately not ported, unused upstream at 1.0.2.9: `Filter150Hz`, `LPF2800_12000SR`, `MixNCOFilterPrefilter`, `QuinnSpectralPeakLocator`.  Not ported on purpose: the tone-magnitude averaging (memory ARQ) in `DemodDecode4FSKData`, because in a production install upstream resets it on every call (`strExecutionDirectory` lacks "debug") and `bytPass` is not `Static`, so it never engages; see watch items.  `DemodPSK`, `Demod16QAM`, `Demod1CarPSK`, `Demod1Car16QAM`, `Track1CarPSK`, `ComputeAng1_Ang2`, `CorrectPhaseForTuningOffset`, `Decode1CarPSK`, `Decode1Car16QAM`, `WeightedAngleAvg`, `WeightedMagnitudeAvg`, the per-carrier memory ARQ of `DecodePSKData`/`Decode16QAMData`, and `Main.UpdatePhaseConstellation`'s quality (`PSKDemodulator.swift`).  Not ported: `DemodSounder` (experimental frame 0xD0, not classic).  Payloads and quality figures match ARDOP_Win's on the 137 ARDOP_CPP M1 golden vectors. |
| `ReedSoloman8.vb` | 903 | ARDOPCore | 1 | Ported | `bc11cb3` | `ReedSolomon.swift`: systematic shortened RS(255, k) encoder, correction, and rejection of damage beyond the correction budget.  Correction validated against ARDOP_Win: the ARDOP_CPP M1 golden vectors include RS-damaged copies made by the unmodified 1.0.2.9 sources, and they decode as ARDOP_Win decodes them.  Simon Rockliff notice retained. |
| `FFT.vb` | 406 | ARDOPCore / ARDOPProtocol | 1 | Replaced | `bc11cb3` | Not ported.  The busy detector's power spectrum uses Accelerate's DFT (see deviations) and `FSKDemodulator.swift` uses vDSP; only magnitude ratios are used. |
| `AudioResampler.vb` | — | — | — | Not needed | — | Added in 1.0.3.x for WASAPI; 1.0.2.9 has no resampler.  Conversion is AVAudioConverter in ARDOPAudio. |
| `WaveTools.vb` | — | Tools / tests | 1 | Replaced | — | Not ported.  WAV read/write for vectors is `readWAV`/`writeWAV` in `Tools/SwiftARDOPTools` (`ardop-b2b`) and `VectorSupport.readWAV` in the tests. |
| `ARDOPprotocol.vb` | 2368 at bc11cb3 | ARDOPProtocol | 1 (+2) | Ported (classic) | `bc11cb3` | `ARQEngine.swift`: every routine except `ResetReceiveBuffersAfterCodecRestart` (audio layer) and statistics logging.  Includes the repeat and capture-gating parts of `Main.vb` (MainPoll, `SendFrame`, `SoundIsPlaying` gate) and the PING/ConReq parts of `DecodeFrame`.  The receive half of `ProcessNewSamples` is `ARDOPFrameReceiver` (ARDOPCore); the pre-decode decisions it embeds (skip decode on DISCONNECT, BREAK on host request, IRStoISS handling) run in the engine when a frame completes.  1.0.2.9's prompt cancellation of a pending call on DISCONNECT (`CancelPendingARQConnection`) is included. |
| `BusyDetector.vb` | 180 at bc11cb3 | ARDOPProtocol | 1 | Ported | `bc11cb3` | `BusyDetector.swift`: `BusyDetect3`, `SortSignals2`, `ClearBusy`, plus `Main.UpdateBusyDetector` (1024-sample windows, bins 25…231, DISC only, `BusyDet 0` reporting).  `SortSignals` (unused) not ported.  The 1.0.3.x rewrite is not ported (see watch items). |
| `Globals.vb` | 789 | split | 1 | In progress | `bc11cb3` | Frame-type-aware CRC-16 and callsign session-ID CRC-8 ported in `CRC16.swift` and `CRC8.swift`; `CheckValidCallsignSyntax`, `CompressCallsign`, `CompressGridSquare`, `DeCompressCallsign`, `DeCompressGridSquare`, `ASCIIto6Bit`, `Bit6ToASCII` in `Callsign.swift`; settings and shared state remain to be split into owning types. |
| `HostInterfaceNoIPWorks.vb` | 1692 at HEAD | ARDOP | 1 | Ported (behaviour) | `bc11cb3` | `ARDOPHostInterface.swift`: `ProcessCommandFromHost` for every protocol, audio and setting command (ABORT, ARQBW, ARQCALL, ARQTIMEOUT, AUTOBREAK, BREAK, BUFFER, BUSYBLOCK, BUSYDET, CAPTURE, CAPTUREDEVICES, CLOSE, CODEC, CWID, DATATOSEND, DISCONNECT, DRIVELEVEL, ENABLEPINGACK, FECID, FECMODE, FECREPEATS, FECSEND, GRIDSQUARE + `CheckGSSyntax`, INITIALIZE, LEADER, LISTEN, MONITOR, MYAUX, MYCALL, PING, PLAYBACK, PLAYBACKDEVICES, PROTOCOLMODE, PURGEBUFFER, RESTOREBUFFER, SENDID, SLOWCPU, SQUELCH, STATE, TRAILER, TUNERANGE, TWOTONETEST, VERSION) with upstream's exact reply text; async events as `SendCommandToHost` lines (NEWSTATE, PTT, BUSY, …); tagged data in both directions.  No TCP.  `Main.SendID` and `Main.Send5Sec50BaudTwoTone` are in the engine; `EncodeModulate.CWID` is `CWIdentifier.swift`. |
| `Main.vb` DirectSound code (1.0.2.9); `WasapiAudio.vb`, `WasapiNative.vb`, `DirectSoundAudio.vb`, `PortAudioVB.vb` (1.0.3.x) | — | ARDOPAudio | 1 | Replaced | `bc11cb3` | 1.0.2.9 opens DirectSound at 12 kHz (Windows converts) with 1024-sample capture notifications and sets playback `Volume = Min(-5000 + 50 * DriveLevel, 0)`.  SwiftARDOP: CoreAudio devices by UID (`AudioDevices.swift`), separate AUHAL capture and playback units at the device rate (`HALUnits.swift`), lock-free SPSC rings (`AudioRingBuffer.swift`), AVAudioConverter Normal/max-quality conversion (`StreamResampler.swift`; each transmission flushed with end-of-stream), and the same drive-level law (`ARDOPAudio.driveGain`).  Capture takes channel 1; playback writes every channel. |
| `Negotiation.vb` | 640 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `ReliableSession.vb` | 632 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `RateFeedback.vb` | 366 | ARDOPProtocol | 2 | Waiting for freeze | — | |
| `CoherentOfdm.vb`, `OfdmFrame.vb`, `WideModulation.vb`, `OfdmAckTable.vb` | 584 / 317 / — / — | ARDOPCore | 2 | Waiting for freeze | — | |
| `Ldpc.vb`, `LdpcFrame.vb`, `LdpcTables.vb`, `OfdmLdpcTable.vb` | 317 / — / — / — | ARDOPLDPC (future) | 2 | Licensing gate | — | LGPL 2.1-derived |
| `HighLatitudePreference.vb`, `Guarded*.vb`, `LaboratoryOptions.vb`, `FrameDigest.vb` | — | — | 2 | Waiting for freeze | — | Research / experimental in c603e1a |
| `Main.vb` main-window status (`queTNCStatus` updates, `UpdateWaterfall`/`UpdateSpectrum`, `prgReceiveLevel`, `Update4FSKConstellation`/`UpdatePhaseConstellation` data) | — | ARDOPProtocol / ARDOP | 1 | Ported (data) | `bc11cb3` | `Monitor.swift`: `ARDOPMonitorEvent` mirrors each window control (state, offset, Rx/Tx frame labels with upstream's tags, quality + constellation, status item, busy, spectrum line, receive level), emitted by the engine at upstream's points and by `ARDOPMonitorAnalyzer` (1024-sample blocks, level every 5th block with 0.9 decay, nothing while playing).  `ARDOPModem.monitorEvents()`; computed only while a stream is open.  Drawing is ported in `ARDOPMonitorUI` (`MonitorRendering.swift`: waterfall bands and AGC, spectrum smoothing and 40 dB autoscale, 4FSK and PSK/QAM constellation plots, state/frame/level colours, all unit-tested; `MonitorViews.swift`: SwiftUI panels and `ARDOPMonitorView`).  Upstream's PSK plot skips the first data symbol (its loop starts at 1 for a reference the array does not hold); mirrored. |
| `TNCSetup.vb`, `Test.vb`, `About.vb`, `AddNoise.vb`, `Display*.vb`, `SessionActivity.vb`, `SignalQuality.vb`, `Logs.vb`, `Settings.vb`, `INIFile.vb`, `ApplicationEvents.vb`, `RuntimeRequirements.vb`, `BusyRecording.vb`, `CMedia.vb`, rest of `Main.vb` | — | — | — | Not ported | — | Windows UI / app plumbing; settings belong to the host.  `Channel.vb` is ported separately (above). |
| `Radio.vb` | 2608 | — | — | Not ported | — | Rig control is SwiftRigControl's job |
| `Channel.vb` | 162 at bc11cb3 | ARDOPChannel (test-only product) | 1 | Ported | `bc11cb3` | `ChannelSimulator.swift`: `AddPinkNoiseToFloat`, `GenRMSNoise`, `LPF3000_12000SR` (system `erf` for the Taylor series; seeded SplitMix64 for `Rnd`).  Extensions: frequency offset, sound-card clock error, Watterson fading, and a reference RMS so faded frames keep their mean S:N.  Not in the `ARDOP` product; MacWinlink does not link it. |

Fill in the "—" line counts as each file is opened.

**Frozen 2026-12-07** at classic parity as the reference for the C++ port (ARSFI/ARDOP_CPP), whose `docs/PORTING.md` now tracks upstream changes.  No further porting is planned here; the `Globals.vb` split above is internal tidying, not missing behaviour.

## Deliberate deviations

Receiver-internal choices that differ from ARDOP_Win.  None changes on-air
bytes, frame selection, timing or host-visible behaviour.

| Where | Deviation | Why |
|---|---|---|
| `ARDOPLeaderSearch` | "20 s since the last good frame-type decode" is measured on the 12 kHz sample clock, not the wall clock. | Identical in real time; deterministic in tests. |
| `ARDOPFrameTypeDecoder` | Non-matching-copy branches compare the two *minimum* distances. | 1.0.2.9 compared against the distance of the last candidate examined (`dblDistance1/2`), a bug upstream fixed on 2026-10-18 ("could prefer a weaker wrong type or reject a strong second copy"). |
| `ARDOPFSKDemodulator.refine600BaudTiming` | Before a 600 baud frame is demodulated, the data pointer is refined over one symbol period using the tone separation of the first 48 data symbols that carry energy; ties keep the unrefined pointer. | ARDOP_Win's envelope correlator peak is broad (0.3 % across ±8 samples) and the 1500 Hz phase check is ambiguous every 4 samples, so leader framing lands up to ±8 samples off.  Harmless at 50/100 baud; at 600 baud (20-sample symbols) it put ardopcf's own captures at the RS limit and one in two long frames failed.  ardopcf addresses the same weakness with a sliding-DFT tracker and has disabled `Track1Car4FSK600bd`.  Upstream's tracker is kept after the refined start.  Measured in pink noise (2026-11-17): 4FSK.2000.600 decodes from +8 dB with the refinement, +14 dB (600) and +30 dB (600S) without it; ardopcf needs +20 to +26 dB. |
| `ARDOPARQEngine` | Upstream's timers, `Thread.Sleep`s and `Now()` are deadlines on the caller's clock; `tick` stands in for the 100 ms MainPoll. | Determinism and testability; behaviour at 100 ms resolution is the same. |
| `ARDOPARQEngine` | `intRmtLeaderMeasure` (leader detect to frame type) is measured at capture-block granularity. | Upstream measures it on the capture thread at the same granularity. |
| `ARDOPARQEngine.sendFrame` | A frame sent while another is playing is held and applied when playback ends, instead of blocking the caller as upstream's `SendFrame` does. | No threads to block; same order on the air. |
| `ARDOPBusyDetector` | Power spectrum from Accelerate's DFT rather than `FFT.vb`. | Only magnitude ratios are used. |
| Classic fixes from 1.0.3.x | Eight bug fixes from Phil's experimental tree are applied to the 1.0.2.9 baseline; see the triage section. | Bug fixes, not protocol changes. |
| `ARDOPARQEngine` IRS `IRSConAck` | **Upstream fix adopted from 1.0.3.0** (`8f6ebc5`, 2026-10-10): the data modes are initialised *before* the ACK to the caller's ConAck is queued.  In 1.0.2.9 initialisation came after the ACK and cleared `blnFramePending`, cancelling it, so every incoming call cost one ConAck repeat (about 2.5–3 s). | A bug fix, not a protocol change: the caller's lost-ACK path is unchanged, and an immediate ACK is what an ardopcf IRS already sends to ARDOP_Win callers.  Phil applied the same reorder. |
| `ARDOPHostInterface` | CAPTURE/PLAYBACK keep the parameter's case; CAPTUREDEVICES/PLAYBACKDEVICES list CoreAudio device names; RADIO*, DISPLAY, SETUPMENU, DEBUGLOG and CMDTRACE are not recognised; VERSION reports `SwiftARDOP_<ARDOP.version>`. | CoreAudio UIDs are case-sensitive and there are no DirectSound GUIDs; rig control is SwiftRigControl's job and MacWinlink owns the UI. |
| `ARDOPHostInterface` | Command replies are emitted synchronously; engine events (NEWSTATE, BUFFER, PTT) arrive on the same line stream from the modem's event task, so their order relative to a reply is not fixed. | Upstream sends them from different threads with the same lack of ordering; hosts match replies by keyword. |
| `ARDOPGoertzel` | Window tables are precomputed for N = 240, 480, 1200. | Upstream rebuilds one cached window on each change of N; no numeric difference. |
| `ARDOPReceiveFrontEnd.mixedAndFiltered` | One-shot captures are padded with the filter delay plus 0.5 % of their length. | Stand-in for upstream's `SamplesToComplete` allowance in the non-streaming test paths. |
| `ARDOPAudioPort` | The modem runs on any audio port; `ARDOPModemAudio` (CoreAudio) is the production one and `ARDOPLoopbackChannel` joins modems in memory in real time (tests, host-app simulation).  `CODEC TRUE` restarts an injected port rather than opening devices. | Upstream is bound to DirectSound/WASAPI; no on-air or host-protocol change. |
| Monitor feed | One `transmittedFrame` label covers an ID frame and its CW (upstream relabels to "FSK CWID:  DE …" while the CW plays); the PingAck transmit label shows quality decoded back from the packed byte (steps of 10); the waterfall's busy colour uses the busy detector's state rather than running `BusyDetect3` a second time as `UpdateWaterfall` does. | Display only; nothing on the air or to the host changes. |

## Upstream quirks kept as-is

| Where | Quirk | Decision |
|---|---|---|
| `DemodDecode4FSKData` | Memory-ARQ tone averaging resets on every call unless the executable runs from a path containing "debug", and its pass flags are a local, so production ARDOP_Win keeps no 4FSK memory between repeats.  `Decode4FSK600bdData` has the opposite test and does keep passed blocks. | Mirrored: no memory for 50/100 baud, block accumulation for 600 baud.  Re-check if a release changes it; ardopcf does average. |
| `DemodDecode4FSKConReq` | `Select Case bytFrameType ... Case 31` compares against decimal 31–34, so `intBW` is never set.  Callers derive bandwidth from the frame type instead. | Bandwidth taken from the frame type (`ARDOPConnectBandwidth(frameType:)`). |
| `CheckValidCallsignSyntax` | Single-letter SSIDs omit `G`. | Mirrored. |
| `DecodePSKData` / `Decode16QAMData` | Unlike `DemodDecode4FSKData`, these reset only when the frame type changes or when running from a "debug" path, so production ARDOP_Win does keep per-carrier memory ARQ (passed carriers plus phase/magnitude averaging) for PSK and 16QAM.  All decoders share one `bytLastDataFrameType`. | Mirrored in `ARDOPDataFrameMemory`. |
| `ModPSK` / `ModQAM` | The sample buffer is dimensioned one sample longer than it is filled, so every PSK/QAM frame ends with one zero sample before the trailer. | Mirrored; it is on the air. |
| `DemodDecode4FSKPing` / `PingACK` | Decoded only in DISC (and LISTEN on for Ping); `PENDING` sent to the host on ConReq/Ping frame type. | Gating belongs to the ARQ layer; the receiver reports every decode. |

### ARQ quirks kept as-is (1.0.2.9)

| Where | Quirk | Effect |
|---|---|---|
| `SendData` | `If bytFrameToSend And &H1 = bytLastDataFrameSent And &H1` parses as `bytFrameToSend And (&H1 = x) And &H1` and is never true. | No toggle; odd/even comes from `GetNextFrameData`. |
| `Gearshift_9` | The 1000/2000 Hz "cancel the shift if the rest fits in one or two frames" cases hang off the outer `If`, so they never cancel a shift up. | Shift-ups at 1000/2000 Hz are not suppressed near the end of a transfer. |
| `SendPING` / `GetNextARQFrame` | `dttLastPINGSent` is only set when a ping is *repeated*, and PINGACK reaches the host only within 5 s of it. | `PING target 1` never reports PINGACK to the host. |
| `IRS` repeated ConReq | `IRSNegotiateBW` sets the session bandwidth, then `InitializeConnection` clears it until the ConAck arrives. | None visible. |
| `GetNextARQFrame` | `ISS And ARQState = IRSConAck` branch is unreachable. | Not ported. |
| `BusyDetect3` | After a bandwidth change the Narrow branch updates `intLastStart/Stop` first, so the Wide average is always smoothed, never re-initialised; `SortSignals2` divides the baseline by one less than its bin count. | Mirrored. |

ARQ against ardopcf: `Tools/SwiftARDOPTools/Scripts/ardopcf_arq.py` runs real-time sessions over a shared BlackHole device in both directions (2026-11-16: 300 bytes at 500MAX and 2000 bytes at 2000MAX, both directions, all bytes intact; SwiftARDOP reached 8PSK.2000 sending and decoded ardopcf's 16QAM.500).

## Weak-signal measurements

`Tools/SwiftARDOPTools/Scripts/ardopcf_channel.py` passes every classic
frame, transmitted by each modem, through upstream's `Channel.vb` noise
(`ardop-b2b channel`) and decodes the same noisy WAV with both receivers.
Threshold = lowest S:N (0–3 kHz, 2 dB steps) at which at least 4 of 5 tries
decode at that point and every higher one — upstream's own criterion in
`GetShiftUpThresholds`.  2026-11-17, no offset or fading:

| Frames | SwiftARDOP RX | ardopcf RX |
|---|---|---|
| Control frames (ConReq, Ping, ID, ConAck, PingAck, ACK, NAK, BREAK, IDLE, DISC, END, ConRej*) | −8 dB (ConReq500M −6) | −6 to −8 dB |
| 4FSK.200.50S | −6 / −8 dB | −6 dB |
| 4FSK.500.100S, 4FSK.500.100 | −4 dB | −4 dB |
| 4FSK.2000.600S, 4FSK.2000.600 | +8 dB | +20 to +26 dB |
| 4PSK.200 / 8PSK.200 / 16QAM.200 | −4 / +2 / +2 dB | −4 / +2–4 / +2–4 dB |
| 4PSK.500 / 8PSK.500 / 16QAM.500 | 0 / +6 / +8 dB | 0 / +8–10 / +8–10 dB |
| 4PSK.1000 / 8PSK.1000 / 16QAM.1000 | +4 / +10 / +12–14 dB | +4 / +12–14 / +12–18 dB |
| 4PSK.2000 / 8PSK.2000 / 16QAM.2000 | +6–8 / +14–16 / +16–18 dB | +8 / +16–20 / +16–20 dB |

SwiftARDOP was never worse on ardopcf's transmissions, and worse by one
step on its own only for 4PSK.200.100S.O (within 5-try resolution).  Its
transmissions also decode 2–6 dB lower in ardopcf than ardopcf's own for
8PSK/16QAM (ardopcf's 16QAM.2000 decodes at quality 56 where SwiftARDOP's
reaches 67 at the same S:N).  A −90 Hz offset and +150 ppm clock error
cost neither receiver anything.  An apparent 2 dB ACK/NAK deficit at +60 Hz
was the 4-of-5 criterion sampling a point where both receivers sit near
80 %: over 100 seeds DataNAK decodes 81/100 in both at −8 dB (+60 Hz),
and at −10 dB SwiftARDOP leads 37–30 (+60 Hz) and 43–26 (−60 Hz).  Upstream's comment that 16QAM.2000 "decodes OK at 12 dB" was
measured on white noise; neither receiver reaches it on this channel.
`ChannelTests` holds decode floors about 2 dB above these thresholds.

With Watterson fading (SwiftARDOP transmissions, 5 tries, 2026-11-17) the
receivers agree within one 2 dB step either way: moderate (1 ms, 0.5 Hz)
4FSK.200.50S 0 vs +4 dB, DataACK −2 vs +2 dB, 4PSK.2000 +14 dB both,
16QAM.200 +18 vs +16 dB; poor (2 ms, 1 Hz) 8PSK.1000 +20 vs +24 dB,
4PSK.200 +10 vs +8 dB, ACK/NAK +8 dB both.  600 baud fails under any
multipath (1 ms is 60 % of a symbol; upstream offers it for FM only), and
under flutter (10 Hz spread) neither receiver decodes anything even
without noise — a classic-ARDOP limit that upstream's experimental
high-latitude work addresses.

## Classic-path fixes in the experimental tree (triage)

Phil's experimental commits (`8f6ebc5`…`48f2ae5`) also fix bugs in the
*classic* routines.  Rule: adopt a fix when it corrects 1.0.2.9 classic
behaviour without changing what a correct peer sees on the air; leave
experimental-mode features, Windows threading/TCP changes and new host
features alone until they ship.

Triage completed 2026-11-17 against `48f2ae5`.  300 dated changes touch the
classic files.  240 are inside code gated on experimental features
(guarded calling, OFDM, LDPC, negotiation, reliable sessions, high
latitude, compact controls, final CW, scan hold); 16 are in functions that
do not exist in 1.0.2.9; the other 44, plus 14 whose experimental gate was
only a weak keyword match, were reviewed by hand:

| Upstream change | Decision |
|---|---|
| 2026-10-10 IRS: initialise data modes before queuing the ACK to the caller's ConAck | **Adopted** |
| 2026-10-18 `MinimalDistanceFrameType` non-matching branches use the winning distances | **Adopted**, and extended to the pending branch, which still has the bug at `48f2ae5` |
| 2026-10-10 `CorrectPhaseForTuningOffset` ramp tests the count of usable symbols, not the signed sum (negative drift was never ramp-corrected) | **Adopted** |
| 2026-10-26 Pending: a single disagreeing header copy cannot yield ConRejBusy/ConRejBW (a ConAck misread as BUSY ended a call) | **Adopted** |
| 2026-10-27 Awaiting the ConAck: data frame types are not frame-type candidates | **Adopted** |
| 2026-10-30/31 Ending an active session (DISC or OFFLINE) always purges a non-empty outbound queue (LISTEN and other paths left old data to send on the next call) | **Adopted** |
| 2026-11-02 ABORT in ISS retires a frame that has not started playing; the abort path clears the pending frame | **Adopted** |
| 2026-10-13 ARQ timeout rechecks expiry before acting (a reply may arrive while waiting for PTT) | **Adopted** |
| 2026-10-10 First FEC data frame after the automatic ID uses the 600 baud modulator | Already correct by construction |
| 2026-10-10 16QAM magnitude averaging widened to avoid Int16 overflow | Already correct by construction |
| 2026-10-22 Goertzel loops without the per-sample final-step branch | Mathematically identical; already this shape |
| 2026-10-27 `Encode4FSKIDFrame` "NO-GS" when no grid is set | Not adopted: changes on-air bytes (1.0.2.9 sends zeros) |
| 2026-10-29 Pending ConAck sync near-miss recovery (`RecoverPendingConAckSync`, `AcquireFrameSyncRSB`, sync-hypothesis resets) | Deferred: an acquisition enhancement, not a fix |
| 2026-11-01 ARQCALL accepts up to 30 attempts | Deferred: new host feature |
| 2026-11-01 SLOWCPU reports a fixed state | Deferred: policy change |
| 2026-10-20 Crest-factor reduction on data frames | Deferred: on-air change (see watch items) |
| Final-CW obligation, reply windows, scan hold, SN reporting, readiness, NEWCHANNEL, periodic-ID continuation, timer/lock ordering, TCP read sizes, Core Audio endpoint lists, statistics | Not applicable (new features, Windows threading or TCP) |

Re-run the triage (`Tools/SwiftARDOPTools/Scripts/upstream_triage.py`: dated comments after
2026-07-21, enclosing function present at `bc11cb3`, experimental-keyword
filter, then review) whenever upstream `main` moves.

## Upstream watch items

Changes in the experimental tree (after `bc11cb3`) that alter *classic*
behaviour.  None is in a shipped release; none is ported.  Re-check each when
a release ships.

| First seen | Where | What | Decision |
|---|---|---|---|
| `8190b31` (2026-10-29) | `EncodeModulate.vb` ModPSK/ModQAM/Mod4FSKData/Mod4FSK600BdData | Every classic data frame (0x40–0x7D) is passed through `CrestReduction.Process` after its transmit filter, changing the on-air waveform.  Commented as a "symmetric isolated CFR comparison". | Not ported.  Receiver-agnostic, but it is a transmit waveform change; port only if it ships. |
| after `c603e1a` | `DemodulateDecode12K.vb` `CorrectRawDataWithRS` | "LAB EXPERIMENT": requires RS parity to verify in addition to the CRC. | Not ported; 1.0.2.9 semantics (RS decode then CRC) are the spec. |
| after `c603e1a` | `DemodulateDecode12K.vb` Goertzel routines | Loop restructured to drop the per-sample final-step branch. | Mathematically identical; Swift port already has that shape. |
| `0ae23b8`–`034acdd` | `EncodeModulate.vb` `Encode4FSKIDFrame` | `strGridSquare = "NO-GS"` fallback when the host has not set GRIDSQUARE; 1.0.2.9 sends six zero bytes (decodes as an empty grid). | Not adopted: it changes on-air bytes.  `ARDOPControlFrameEncoder.identification` sends zeros for a nil grid as 1.0.2.9 does. |
| `8190b31` | `BusyDetector.vb` | Rewritten, then restored to the 1.0.2.9 decision thresholds with impulse/ringing qualification added. | Port the 1.0.2.9 file. |
| `8190b31` | `ARDOP_Win/Documentation/ARDOP TNC Interface Specification.pdf` | Source-reviewed host interface spec (68 commands). | Reference for the `ARDOP` API layer. |

## Sync log

| Date | Upstream `main` | Result |
|---|---|---|
| 2026-11-11 | `48f2ae5` (1.0.3.3) | Six new commits since `c603e1a`, all experimental.  Phase 2 freeze criteria unmet: `Negotiation.vb` still headed "Experimental capability handshake", `Permit2400` still env-gated, capability version re-frozen 2026-10-11, commits state field testing continues.  Classic baseline moved to `bc11cb3` (1.0.2.9). |
