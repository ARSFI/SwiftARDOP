//
//  ARDOPAudio.swift
//  ARDOPAudio
//
//  CoreAudio capture and playback for the modem: device selection by
//  CoreAudio UID, device rate ↔ 12 kHz conversion, drive level, and
//  lock-free hand-off between the real-time audio threads and the modem.
//
//  Real-time rule: nothing called from an audio callback allocates, locks,
//  or touches an actor.  Callbacks only copy between the device and
//  `ARDOPAudioRingBuffer`s; conversion and gain run on the caller's side.
//
//  Replaces ARDOP_Win's DirectSound code in Main.vb (1.0.2.9).  Upstream
//  opens the sound card at 12 kHz and lets Windows convert; CoreAudio
//  devices run at their own rate, so conversion happens here.
//

import Foundation

public enum ARDOPAudio {
    public static let modemSampleRate = 12_000.0

    /// Upstream `MCB.DriveLevel` default.
    public static let defaultDriveLevel = 90

    /// Linear gain for an ARDOP_Win drive level (0…100).
    ///
    /// Upstream sets DirectSound `Volume = Min(-5000 + 50 * DriveLevel, 0)`
    /// in hundredths of a dB, i.e. an attenuation of 50 − 0.5 × level dB:
    /// level 100 is full scale, 90 is −5 dB, 0 is −50 dB.  This is
    /// logarithmic, unlike ardopcf's linear drive level.
    public static func driveGain(level: Int) -> Float {
        let hundredthsOfDecibel = min(-5_000 + 50 * level, 0)
        return Float(pow(10, Double(hundredthsOfDecibel) / 2_000))
    }
}
