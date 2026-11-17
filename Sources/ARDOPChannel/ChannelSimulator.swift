//
//  ChannelSimulator.swift
//  ARDOPChannel
//
//  Test-only HF channel for weak-signal and fading measurements.  Not part
//  of the `ARDOP` product, so MacWinlink never links it.
//
//  `addPinkNoise` ports ARDOP_Win's Channel.vb (`AddPinkNoiseToFloat`,
//  `GenRMSNoise`, `LPF3000_12000SR`), the noise source behind the Test form
//  and Main's "Add Noise" menu, so a given S:N means what it means
//  upstream.  The rest are SwiftARDOP extensions; upstream has no fading,
//  frequency offset or clock-error simulation:
//    - frequency offset: single-sideband shift of the analytic signal,
//      as a receiver mistuned by that many hertz would hear it;
//    - sample-clock error: the far station's sound card running fast or
//      slow by some parts per million;
//    - Watterson two-path fading (ITU-R F.1487 / CCIR 520): two equal
//      Rayleigh paths with Gaussian Doppler spectra.
//
//  Copyright notice for the ported routine: ARDOP_Win, Rick Muething KN6KB.
//

import Foundation

/// A small, seedable generator so every channel run is reproducible.
/// (VB's `Rnd` sequence is not reproducible across languages anyway.)
public struct ARDOPChannelRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    /// SplitMix64.
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1), like VB `Rnd(1)`.
    public mutating func uniform() -> Double { Double(next() >> 11) * 0x1p-53 }

    /// Standard normal (Box–Muller).
    public mutating func gaussian() -> Double {
        let u = max(uniform(), .leastNonzeroMagnitude)
        return sqrt(-2 * log(u)) * cos(2 * .pi * uniform())
    }
}

/// Watterson fading profiles: differential delay and Doppler spread (two-sided, 2σ).
public struct ARDOPFadingProfile: Sendable, Equatable {
    public var delaySeconds: Double
    public var dopplerSpreadHz: Double

    public init(delaySeconds: Double, dopplerSpreadHz: Double) {
        self.delaySeconds = delaySeconds
        self.dopplerSpreadHz = dopplerSpreadHz
    }

    /// ITU-R F.1487 mid-latitude conditions.
    public static let good = ARDOPFadingProfile(delaySeconds: 0.000_5, dopplerSpreadHz: 0.1)
    public static let moderate = ARDOPFadingProfile(delaySeconds: 0.001, dopplerSpreadHz: 0.5)
    public static let poor = ARDOPFadingProfile(delaySeconds: 0.002, dopplerSpreadHz: 1)
    /// High-latitude flutter.
    public static let flutter = ARDOPFadingProfile(delaySeconds: 0.000_5, dopplerSpreadHz: 10)

    public init?(_ name: String) {
        switch name.lowercased() {
        case "good": self = .good
        case "moderate": self = .moderate
        case "poor": self = .poor
        case "flutter": self = .flutter
        default: return nil
        }
    }
}

public enum ARDOPChannelSimulator {

    public static let sampleRate = 12_000.0

    // MARK: - Channel.vb (ARDOP_Win 1.0.2.9)

    /// Half coefficients of upstream's 35-tap 3 kHz lowpass (12 kHz), mirrored about the last.
    static let lowpass3000: [Double] = [
        0.0025546434097917618, 0.0079080255867991934, 0.0058328730664431909, -0.0059583900581947112,
        -0.0052880264690653824, 0.010591677144543607, 0.0042672811976305122, -0.017882797330781967, 0.000255932825403501,
        0.027385809443113113, -0.011539003243671417, -0.037926607961169333, 0.034960636005051844, 0.047680692955390985,
        -0.086799518656023145, -0.054614907106485748, 0.31148884905113489, 0.55713392255360739,
    ]

    /// `LPF3000_12000SR`.  The register is 2·18 − 1 = 35 long and upstream's
    /// mirrored index uses the last coefficient twice and the first once;
    /// kept as-is so the noise spectrum matches.
    static func lowpass3000(_ samples: [Double]) -> [Double] {
        let half = lowpass3000.count
        let taps = (0 ..< 2 * half - 1).map { $0 < half ? lowpass3000[$0] : lowpass3000[2 * half - 1 - $0] }
        var filtered = [Double](repeating: 0, count: samples.count)
        for i in samples.indices {
            var sum = 0.0
            for j in taps.indices where i - j >= 0 { sum += taps[j] * samples[i - j] }
            filtered[i] = sum
        }
        return filtered
    }

    /// `GenRMSNoise`: 9.642 was found empirically upstream to give filtered
    /// noise about `rms` RMS.  Erf is the system function; upstream's
    /// 21-term Taylor series agrees to double precision on |x| ≤ 0.36.
    static func rmsNoise(_ rms: Double, random: inout ARDOPChannelRandom) -> Double {
        let normal = 0.5 + 0.5 * erf((random.uniform() - 0.5) / sqrt(2))
        return 9.642 * abs(rms) * (normal - 0.5)
    }

    /// `AddPinkNoiseToFloat` with `intIgnoreLeader` 0: band-limited noise at
    /// `signalToNoise` dB (power, 0–3 kHz) relative to the RMS of `signal`,
    /// with 4096 samples of noise alone before the signal.  Above 30 dB the
    /// signal is returned unchanged, as upstream.  Output is clamped to ±32700.
    /// `referenceRMS` (an extension) sets the noise from another level, so
    /// a faded frame's S:N refers to its mean, not its faded, power.
    public static func addPinkNoise(_ signal: [Double], signalToNoise: Int, referenceRMS: Double? = nil, random: inout ARDOPChannelRandom) -> [Double] {
        if signalToNoise > 30 { return signal }
        let rmsSignal = referenceRMS ?? rms(signal)
        let length = signal.count + 4_096
        let white = (0 ..< length).map { _ in rmsNoise(rmsSignal, random: &random) }
        let pink = lowpass3000(white)
        let ratio = signalToNoise > 0 ? pow(10, Double(signalToNoise) / 20) : 1 / pow(10, Double(-signalToNoise) / 20)
        var output = [Double](repeating: 0, count: length)
        for i in 0 ..< length {
            let value: Double
            if i < 4_096 {
                value = pink[i]
            } else if ratio >= 1 {
                value = (signal[i - 4_096] * ratio + pink[i]) / (ratio + 1)
            } else {
                value = (signal[i - 4_096] + pink[i] / ratio) / (1 + 1 / ratio)
            }
            output[i] = min(max(value, -32_700), 32_700)
        }
        return output
    }

    // MARK: - SwiftARDOP extensions

    public static func rms(_ signal: [Double]) -> Double {
        signal.isEmpty ? 0 : sqrt(signal.reduce(0) { $0 + $1 * $1 / Double(signal.count) })
    }

    /// Analytic signal (in-phase delayed to match, quadrature from a
    /// 255-tap Blackman-windowed Hilbert transformer, flat from about
    /// 200 Hz to 5.8 kHz, which covers ARDOP's 300–2700 Hz passband).
    static func analytic(_ signal: [Double]) -> (i: [Double], q: [Double]) {
        let taps = 255, centre = taps / 2
        var hilbert = [Double](repeating: 0, count: taps)
        for n in 0 ..< taps where (n - centre) % 2 != 0 {
            let k = Double(n - centre)
            let window = 0.42 - 0.5 * cos(2 * .pi * Double(n) / Double(taps - 1)) + 0.08 * cos(4 * .pi * Double(n) / Double(taps - 1))
            hilbert[n] = 2 / (.pi * k) * window
        }
        var q = [Double](repeating: 0, count: signal.count)
        var i = [Double](repeating: 0, count: signal.count)
        for n in signal.indices {
            // Zero-phase alignment: output n uses input n − centre … n + centre.
            var sum = 0.0
            for t in 0 ..< taps {
                let index = n + centre - t
                if index >= 0, index < signal.count { sum += hilbert[t] * signal[index] }
            }
            q[n] = sum
            i[n] = signal[n]
        }
        return (i, q)
    }

    /// Shifts every component of `signal` up by `hertz` (down if negative).
    public static func frequencyShift(_ signal: [Double], hertz: Double) -> [Double] {
        guard hertz != 0 else { return signal }
        let (i, q) = analytic(signal)
        return signal.indices.map { n in
            let phase = 2 * .pi * hertz * Double(n) / sampleRate
            return i[n] * cos(phase) - q[n] * sin(phase)
        }
    }

    /// Resamples as if the transmitting sound card ran `ppm` fast (positive:
    /// fewer samples reach the receiver for the same waveform).
    public static func clockError(_ signal: [Double], ppm: Double) -> [Double] {
        guard ppm != 0, signal.count > 1 else { return signal }
        let step = 1 + ppm * 1e-6
        let count = Int(Double(signal.count - 1) / step) + 1
        return (0 ..< count).map { n in
            let position = Double(n) * step
            let index = Int(position), fraction = position - Double(index)
            return index + 1 < signal.count ? signal[index] * (1 - fraction) + signal[index + 1] * fraction : signal[index]
        }
    }

    /// One Rayleigh tap gain process with a Gaussian Doppler spectrum of
    /// standard deviation `sigma` Hz, as a sum of 32 random-frequency,
    /// random-phase complex exponentials (mean power 1).
    struct RayleighTap {
        var frequencies: [Double] = []
        var phases: [Double] = []

        init(sigma: Double, random: inout ARDOPChannelRandom) {
            for _ in 0 ..< 32 {
                frequencies.append(sigma * random.gaussian())
                phases.append(2 * .pi * random.uniform())
            }
        }

        func gain(at time: Double) -> (re: Double, im: Double) {
            var re = 0.0, im = 0.0
            for k in frequencies.indices {
                let angle = 2 * .pi * frequencies[k] * time + phases[k]
                re += cos(angle)
                im += sin(angle)
            }
            let scale = 1 / sqrt(Double(frequencies.count))
            return (re * scale, im * scale)
        }
    }

    /// Watterson model: two independently fading paths of equal mean power,
    /// the second delayed.  Total mean power equals the input's.
    public static func fade(_ signal: [Double], profile: ARDOPFadingProfile, random: inout ARDOPChannelRandom) -> [Double] {
        let (i, q) = analytic(signal)
        let sigma = profile.dopplerSpreadHz / 2
        let taps = [RayleighTap(sigma: sigma, random: &random), RayleighTap(sigma: sigma, random: &random)]
        let delay = Int((profile.delaySeconds * sampleRate).rounded())
        // The tap gains vary at a few hertz at most; evaluate every 12 samples (1 ms) and interpolate.
        let stride = 12
        let points = signal.count / stride + 2
        let gains = taps.map { tap in (0 ..< points).map { tap.gain(at: Double($0 * stride) / sampleRate) } }
        let pathScale = 1 / sqrt(2.0)
        return signal.indices.map { n in
            let position = Double(n) / Double(stride)
            let k = Int(position), fraction = position - Double(k)
            var sum = 0.0
            for path in 0 ..< 2 {
                let source = n - path * delay
                guard source >= 0 else { continue }
                let a = gains[path][k], b = gains[path][k + 1]
                let re = a.re + (b.re - a.re) * fraction, im = a.im + (b.im - a.im) * fraction
                // Re{(re + j·im)(I + j·Q)}
                sum += (re * i[source] - im * q[source]) * pathScale
            }
            return sum
        }
    }

    /// The whole chain on a transmitted frame: clock error, fading and
    /// frequency offset on the signal, then upstream's noise.  Leading and
    /// trailing digital silence is trimmed first, so the S:N refers to the
    /// frame itself, as when upstream adds noise inside SendFrame.
    public static func apply(
        _ samples: [Int32],
        signalToNoise: Int,
        offsetHz: Double = 0,
        clockPPM: Double = 0,
        fading: ARDOPFadingProfile? = nil,
        seed: UInt64
    ) -> [Int32] {
        guard let first = samples.firstIndex(where: { $0 != 0 }), let last = samples.lastIndex(where: { $0 != 0 }) else { return samples }
        var random = ARDOPChannelRandom(seed: seed)
        var signal = samples[first ... last].map(Double.init)
        signal = clockError(signal, ppm: clockPPM)
        let reference = rms(signal)
        if let fading { signal = fade(signal, profile: fading, random: &random) }
        signal = frequencyShift(signal, hertz: offsetHz)
        let noisy = addPinkNoise(signal, signalToNoise: signalToNoise, referenceRMS: reference, random: &random)
        // VB assigns Double to Int32 with banker's rounding.
        return noisy.map { Int32($0.rounded(.toNearestOrEven)) }
    }
}
