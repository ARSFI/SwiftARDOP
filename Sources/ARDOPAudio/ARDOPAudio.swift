//
//  ARDOPAudio.swift
//  ARDOPAudio
//
//  CoreAudio capture and playback for the modem: device selection by
//  CoreAudio UID, 48 kHz device rate ↔ 12 kHz modem rate, and lock-free
//  hand-off between the real-time audio thread and the modem.
//
//  Real-time rule: nothing called from the audio callback may allocate,
//  lock, or touch an actor.
//
//  Replaces ARDOP_Win/WasapiAudio.vb, WasapiNative.vb, DirectSoundAudio.vb.
//

import Foundation

/// Audio settings shared by capture and playback.
public enum ARDOPAudio {
    /// Device-side sample rate; converted to `ARDOPCore.modemSampleRate`.
    public static let deviceSampleRate = 48_000
}
