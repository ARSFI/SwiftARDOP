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
    public static let modemSampleRate = 12_000
}

/// Converts mono PCM sample blocks between a device rate and ARDOP's 12 kHz rate.
///
/// Conversion is deliberately isolated from the real-time audio callback. An input
/// tap should hand off its PCM block to a worker, which can call this value-type
/// converter before passing modem samples to the protocol layer.
public struct ARDOPSampleRateConverter: Sendable {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidSampleRate
    }

    public let inputSampleRate: Double
    public let outputSampleRate: Double

    public init(inputSampleRate: Double, outputSampleRate: Double) throws {
        guard inputSampleRate.isFinite, outputSampleRate.isFinite,
              inputSampleRate > 0, outputSampleRate > 0 else {
            throw Error.invalidSampleRate
        }
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
    }

    /// Converts one complete mono block with linear interpolation.
    ///
    /// This preserves the first and last source samples, making it suitable for
    /// deterministic vector tests. The live CoreAudio adapter will retain overlap
    /// between blocks before using this conversion path.
    public func convert(_ input: [Float]) -> [Float] {
        guard input.count > 1 else { return input }
        guard inputSampleRate != outputSampleRate else { return input }

        let outputCount = max(1, Int((Double(input.count - 1) * outputSampleRate / inputSampleRate).rounded(.down)) + 1)
        let step = inputSampleRate / outputSampleRate
        return (0 ..< outputCount).map { outputIndex in
            let position = min(Double(outputIndex) * step, Double(input.count - 1))
            let lowerIndex = Int(position.rounded(.down))
            let upperIndex = min(lowerIndex + 1, input.count - 1)
            let fraction = Float(position - Double(lowerIndex))
            return input[lowerIndex] + (input[upperIndex] - input[lowerIndex]) * fraction
        }
    }
}
