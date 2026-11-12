//
//  ReceiveFrontEnd.swift
//  ARDOPCore
//
//  The receive-side mixing and filtering stage ported from
//  ARDOP_Win/DemodulateDecode12K.vb at ARDOP 1.0.2.9 (bc11cb3):
//  MixNCOFilter, FSMixFilter2000Hz, InitializeMixedSamples and Filter75Hz.
//
//  Every ARDOP demodulator runs on this stage's output, not on raw audio.
//  Incoming 12 kHz samples are multiplied by a 3000 Hz (+ tuning offset)
//  cosine, which re-centres the signal on 1500 Hz with the sideband
//  reversed, and the image is removed by a 2000 Hz comb-resonator filter.
//  Because of the reversal, the lowest transmitted tone appears as the
//  highest received tone; the demodulators account for that.
//
//  Not ported, unused by upstream at 1.0.2.9: Filter150Hz, LPF2800_12000SR
//  and MixNCOFilterPrefilter.
//

import Foundation

/// Numerically controlled oscillator mixer (upstream `MixNCOFilter`, mixing half).
///
/// The oscillator phase persists across calls so consecutive blocks mix
/// coherently.  Upstream never resets it.
public struct ARDOPNCOMixer: Sendable {
    public static let nominalFrequency = 3_000.0

    public private(set) var phase: Double = 0

    public init() {}

    /// Mixes `samples` with a cosine at 3000 Hz plus `offsetHz`.
    ///
    /// `offsetHz` is the measured tuning offset of the remote station; adding
    /// it to the oscillator pulls the received signal back onto 1500 Hz.
    public mutating func mix(_ samples: ArraySlice<Int32>, offsetHz: Double) -> [Int32] {
        let increment = (Self.nominalFrequency + offsetHz) * 2 * Double.pi / Double(ARDOPCore.modemSampleRate)
        var mixed = [Int32]()
        mixed.reserveCapacity(samples.count)
        for sample in samples {
            mixed.append(.vb(Double(sample) * cos(phase)))
            phase += increment
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
        }
        return mixed
    }
}

/// 2000 Hz frequency-sampling filter applied to mixed samples (upstream `FSMixFilter2000Hz`).
///
/// 23 resonators 100 Hz apart (bins 4…26 of a 120-sample comb) give a passband of
/// roughly 500 to 2500 Hz centred on 1500 Hz, which rejects the mixer image at
/// 4500 Hz.  The comb and resonator states persist across calls; the 120
/// prior samples are the only state upstream clears at the start of a new
/// acquisition (`InitializeMixedSamples`).
public struct ARDOPMixFilter2000Hz: Sendable {
    public static let length = 120
    /// Output lags input by half the comb length.
    public static let delay = 60

    private static let radius = 0.9995
    private static let radiusN = pow(radius, Double(length))
    private static let radiusSquared = radius * radius
    private static let coefficients: [Double] = (0 ... 26).map { bin in
        bin < 4 ? 0 : 2 * radius * cos(2 * Double.pi * Double(bin) / Double(length))
    }

    private var zin1 = 0.0
    private var zin2 = 0.0
    private var z1 = Array(repeating: 0.0, count: 27)
    private var z2 = Array(repeating: 0.0, count: 27)
    private var priorSamples = Array(repeating: Int32.zero, count: ARDOPMixFilter2000Hz.length)

    public init() {}

    /// Clears the prior-sample history for a fresh acquisition.
    /// Resonator state is deliberately left alone, as upstream leaves it.
    public mutating func resetPriorSamples() {
        priorSamples = Array(repeating: 0, count: Self.length)
    }

    /// Filters one block of mixed samples and returns the same number of outputs.
    public mutating func filter(_ mixed: [Int32]) -> [Int32] {
        let length = Self.length
        let radiusN = Self.radiusN
        let radiusSquared = Self.radiusSquared
        let coefficients = Self.coefficients
        var output = Array(repeating: Int32.zero, count: mixed.count)

        for index in 0 ..< mixed.count {
            let delayed = index < length ? priorSamples[index] : mixed[index - length]
            let zin = Double(mixed[index]) - radiusN * Double(delayed)
            let comb = zin - zin2 * radiusSquared
            zin2 = zin1
            zin1 = zin

            // Upstream accumulates into an Int32 element, so VB rounds after
            // every resonator contribution.  Mirrored here for sample parity.
            var accumulator: Int32 = 0
            for bin in 4 ... 26 {
                let current = comb + coefficients[bin] * z1[bin] - radiusSquared * z2[bin]
                z2[bin] = z1[bin]
                z1[bin] = current
                if bin == 4 || bin == 26 {
                    accumulator = .vb(Double(accumulator) + 0.389 * current)
                } else if bin.isMultiple(of: 2) {
                    accumulator = .vb(Double(accumulator) + current)
                } else {
                    accumulator = .vb(Double(accumulator) - current)
                }
            }
            output[index] = .vb(Double(accumulator) * 0.00833333333)
        }

        if mixed.count >= length {
            priorSamples = Array(mixed.suffix(length))
        } else {
            priorSamples = Array(priorSamples.suffix(length - mixed.count)) + mixed
        }
        return output
    }
}

/// 75 Hz filter used by the leader envelope correlator (upstream `Filter75Hz`).
///
/// Three resonators 50 Hz apart (bins 29…31 of a 240-sample comb) centred on
/// 1500 Hz.  Upstream always calls it with `blnInitialise = True`, so there is
/// no carried state; output lags input by 120 samples.
public enum ARDOPFilter75Hz {
    public static let length = 240
    public static let delay = 120

    private static let radius = 0.99995
    private static let radiusN = pow(radius, Double(length))
    private static let radiusSquared = radius * radius
    private static let coefficients: [Double] = (29 ... 31).map { 2 * radius * cos(2 * Double.pi * Double($0) / Double(length)) }

    /// Filters `count` samples of `samples` starting at `pointer`.
    public static func filter(_ samples: [Int32], pointer: Int, count: Int) -> [Int32] {
        precondition(pointer >= 0 && count >= 0 && samples.count - pointer >= count)
        var zin1 = 0.0, zin2 = 0.0
        var z1 = [0.0, 0.0, 0.0], z2 = [0.0, 0.0, 0.0]
        var output = Array(repeating: Int32.zero, count: count)

        for index in 0 ..< count {
            let delayed = index < length ? 0.0 : Double(samples[pointer + index - length])
            let zin = Double(samples[pointer + index]) - radiusN * delayed
            let comb = zin - zin2 * radiusSquared
            zin2 = zin1
            zin1 = zin

            var accumulator: Int32 = 0
            for resonator in 0 ..< 3 {
                let current = comb + coefficients[resonator] * z1[resonator] - radiusSquared * z2[resonator]
                z2[resonator] = z1[resonator]
                z1[resonator] = current
                if resonator == 1 {
                    accumulator = .vb(Double(accumulator) + current)
                } else {
                    accumulator = .vb(Double(accumulator) - 0.39811 * current)
                }
            }
            output[index] = .vb(Double(accumulator) * 0.0041)
        }
        return output
    }
}

/// Mixer plus 2000 Hz filter: the stage that turns raw 12 kHz audio into the
/// buffer every ARDOP demodulator reads (upstream `intFilteredMixedSamples`).
public struct ARDOPReceiveFrontEnd: Sendable {
    public private(set) var mixer = ARDOPNCOMixer()
    public private(set) var filter = ARDOPMixFilter2000Hz()

    public init() {}

    /// Mixes and filters one block of raw samples.
    public mutating func process(_ samples: ArraySlice<Int32>, offsetHz: Double = 0) -> [Int32] {
        filter.filter(mixer.mix(samples, offsetHz: offsetHz))
    }

    /// Upstream `InitializeMixedSamples`: forget the prior block before a new acquisition.
    public mutating func beginAcquisition() {
        filter.resetPriorSamples()
    }

    /// One-shot conversion of a complete capture.  Sample `n` of the input
    /// appears at index `n + ARDOPMixFilter2000Hz.delay` of the output.
    ///
    /// Trailing silence is appended to cover the filter delay plus the symbol
    /// tracker's drift allowance.  Upstream gets the same slack by waiting for
    /// `samplesToComplete`, which is the frame length plus 5000 ppm.
    public static func mixedAndFiltered(_ samples: [Int32], offsetHz: Double = 0) -> [Int32] {
        var frontEnd = ARDOPReceiveFrontEnd()
        let slack = ARDOPMixFilter2000Hz.delay + max(240, samples.count / 200)
        let padded = samples + Array(repeating: Int32.zero, count: slack)
        return frontEnd.process(padded[...], offsetHz: offsetHz)
    }
}
