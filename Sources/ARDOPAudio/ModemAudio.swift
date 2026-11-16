//
//  ModemAudio.swift
//  ARDOPAudio
//
//  The modem's view of the sound card: 12 kHz Int32 in, 12 kHz Int32 out,
//  with drive level, conversion to and from the device rate, and playback
//  completion.  Call from one task (the modem actor); the audio callbacks
//  run independently on CoreAudio's threads.
//

import Foundation

public final class ARDOPModemAudio: @unchecked Sendable {
    public let capture: ARDOPCaptureUnit
    public let playback: ARDOPPlaybackUnit
    /// ARDOP_Win drive level, 0…100 (see `ARDOPAudio.driveGain`).
    public var driveLevel = ARDOPAudio.defaultDriveLevel

    private let captureResampler: ARDOPStreamResampler
    private let playbackResampler: ARDOPStreamResampler
    private var playbackTarget = 0
    public private(set) var isPlaying = false

    public init(captureDeviceUID: String, playbackDeviceUID: String) throws {
        guard let input = ARDOPAudioDevices.device(uid: captureDeviceUID) else { throw ARDOPAudioDevices.Error.notFound(captureDeviceUID) }
        guard let output = ARDOPAudioDevices.device(uid: playbackDeviceUID) else { throw ARDOPAudioDevices.Error.notFound(playbackDeviceUID) }
        capture = try ARDOPCaptureUnit(device: input)
        playback = try ARDOPPlaybackUnit(device: output)
        captureResampler = try ARDOPStreamResampler(inputSampleRate: input.nominalSampleRate, outputSampleRate: ARDOPAudio.modemSampleRate)
        playbackResampler = try ARDOPStreamResampler(inputSampleRate: ARDOPAudio.modemSampleRate, outputSampleRate: output.nominalSampleRate)
    }

    public func start() throws {
        try playback.start()
        try capture.start()
    }

    public func stop() {
        capture.stop()
        playback.stop()
    }

    /// Everything captured since the last call, as 12 kHz samples scaled to
    /// ARDOP's 16-bit range.
    public func readCaptured() -> [Int32] {
        let deviceRate = capture.ring.readAll()
        guard !deviceRate.isEmpty else { return [] }
        return captureResampler.process(deviceRate).map { Int32(max(-32_768, min(32_767, ($0 * 32_768).rounded()))) }
    }

    /// Queues a 12 kHz transmission (ARDOP's 16-bit range) at the current drive level.
    public func play(_ samples: [Int32]) {
        let gain = ARDOPAudio.driveGain(level: driveLevel) / 32_768
        // A transmission is a complete block: flush the converter so the
        // final symbols and trailer are not held back.
        let deviceRate = playbackResampler.processComplete(samples.map { Float($0) * gain })
        let queued = playback.ring.write(deviceRate)
        playbackTarget = playback.framesPlayed + queued
        isPlaying = queued > 0
    }

    /// True once the device has taken every queued sample of the last
    /// transmission (upstream `CompletePlaybackIfStopped`).
    public func playbackCompleted() -> Bool {
        guard isPlaying else { return false }
        if playback.framesPlayed >= playbackTarget {
            isPlaying = false
            return true
        }
        return false
    }

    /// Peak capture level since the last call, 0…1 of full scale.
    public func takeInputPeak() -> Float { capture.takePeak() }
}
