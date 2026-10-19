# Porting log: ARDOP_Win → SwiftARDOP

**Upstream:** [ARSFI/ARDOP](https://github.com/ARSFI/ARDOP) (private), working
source in `ARDOP_Win/` (VB.NET, Phil Sherrod).  Local clone:
`~/Developer/Winlink/ARDOP`.

**Classic shipping baseline:** `5d8cfeb` (ARDOP 1.0.2.8).  The current
`main` commit `c603e1ae859e7f115c8fe55813c17e7e0ba484a0` includes experimental
negotiated OFDM/LDPC and high-latitude work; it is tracked for Phase 2 but is
not a porting source until it ships in Winlink Express. Keep
`ARDOP.upstreamCommit` in `Sources/ARDOP/ARDOP.swift` in step with this line.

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
| `FrameInfo.vb` | 847 | ARDOPCore | 1 | In progress | `5d8cfeb` | Classic frame catalogue, ARQ ladders, timing, and type parity ported in `FrameCatalog.swift`; experimental negotiated modes excluded. |
| `EncodeModulate.vb` | 1834 | ARDOPCore | 1 | In progress | `5d8cfeb` | Classic header, per-carrier block construction, CRC, RS encoding, and unfiltered 4FSK frame-ID waveform ported in `FrameEncoder.swift` and `FSKFrameIdentifierModulator.swift`; payload modulation and transmit filtering remain. |
| `DemodulateDecode12K.vb` | 4031 | ARDOPCore | 1 | In progress | `5d8cfeb` | Synchronized one-carrier 50/100-baud 4FSK header/payload correlation, encoded-frame block validation, CRC checking, and payload reassembly ported; multi-carrier demodulation, signal acquisition, and RS correction remain. |
| `ReedSoloman8.vb` | 903 | ARDOPCore | 1 | In progress | `5d8cfeb` | Systematic shortened RS(255, k) encoder and clean-codeword receive validation ported in `ReedSolomon.swift`; correction remains to be validated against captured vectors. Simon Rockliff notice retained. |
| `FFT.vb` | 406 | ARDOPCore | 1 | Not started | — | Replace with Accelerate vDSP; keep tests bit-close |
| `AudioResampler.vb` | 102 | ARDOPCore | 1 | Not started | — | 48 kHz ↔ 12 kHz filtered conversion |
| `WaveTools.vb` | — | Tools / tests | 1 | Not started | — | WAV read/write for vectors |
| `ARDOPprotocol.vb` | 2819 | ARDOPProtocol | 1 (+2) | In progress | `5d8cfeb` | Actor-owned host-visible classic ARQ state transitions ported in `ARDOPARQSession.swift`; frame exchange, timers, retries, and negotiation remain. |
| `BusyDetector.vb` | 495 | ARDOPProtocol | 1 | Not started | — | |
| `Globals.vb` | 789 | split | 1 | In progress | `5d8cfeb` | Frame-type-aware CRC-16 and callsign session-ID CRC-8 ported in `CRC16.swift` and `CRC8.swift`; settings and shared state remain to be split into owning types. |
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
