# CLAUDE.md

Guidance for Claude Code (and humans) working in this package.

## What this is

SwiftARDOP is a Swift port of the ARDOP TNC, imported by MacWinlink
(`~/Developer/XCode/MacWinlink`) the way SwiftRigControl is.  It is ported
from ARSFI's **ARDOP_Win** (VB.NET, Phil Sherrod; `ARSFI/ARDOP`, local
clone `~/Developer/Winlink/ARDOP`).  Phil develops only in VB on Windows;
this port is kept in sync with his releases — see `PORTING.md`.

It replaces the bundled `ardopcf` (pflarue/ardop, development ended
2026-09-01) in MacWinlink once the classic core interoperates on the air.

## Principles

1. **Upstream is the spec.**  ARDOP_Win's behaviour defines correct —
   on-air bytes, timing, frame selection, host-visible semantics.  When
   porting, read the VB first; don't "improve" protocol behaviour.  Note
   deliberate deviations in `PORTING.md`.
2. **Check units and semantics, not just numbers.**  Example: ARDOP_Win's
   drive level is logarithmic (attenuation = 50 − 0.5·level dB,
   `WasapiAudio.vb:585`); ardopcf's is linear.
3. **Layering.**  `ARDOPCore` (DSP/framing) → `ARDOPProtocol` (ARQ) →
   `ARDOP` (public API); `ARDOPAudio` is the only target touching hardware.
   Lower targets never import higher ones.
4. **Concurrency.**  Swift 6 language mode, but **no** `@MainActor`
   default.  DSP is `nonisolated` value-type code.  The audio callback
   never allocates, locks, or touches an actor — hand samples across with
   lock-free ring buffers (`Synchronization`).  Actors only at the API.
5. **Platform.**  macOS 15+, Apple Silicon.  System frameworks only
   (Foundation, Accelerate, CoreAudio, AVFoundation).  No third-party
   runtime dependencies.  Must stay Mac App Store-compatible when linked
   into MacWinlink (static linking, no helper executables).
6. **Tests define correct.**  Every ported routine gets Swift Testing
   coverage against recorded vectors in `Tests/ARDOPCoreTests/Vectors/`
   (ARDOP_Win captures; ardopcf as interim reference for classic modes).
7. **Licensing.**  Keep upstream notices (Rick Muething KN6KB copyright,
   Reed-Solomon notice).  LGPL-derived LDPC code (Phase 2) lives in its own
   target and waits for an ARSFI licensing decision.

## Commands

```bash
swift build
swift test
```

In Xcode: open the package folder; ⌘B / ⌘U.
