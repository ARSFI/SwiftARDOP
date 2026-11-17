//
//  PSKDemodulator.swift
//  ARDOPCore
//
//  PSK and 16QAM demodulation ported from ARDOP_Win/DemodulateDecode12K.vb at
//  ARDOP 1.0.2.9 (bc11cb3): Demod1CarPSK, Demod1Car16QAM, Track1CarPSK,
//  ComputeAng1_Ang2, CorrectPhaseForTuningOffset, Decode1CarPSK,
//  Decode1Car16QAM, WeightedAngleAvg, WeightedMagnitudeAvg, the per-carrier
//  memory-ARQ logic of DecodePSKData / Decode16QAMData, and the quality
//  figure of Main.UpdatePhaseConstellation.
//
//  Phases are differential, in milliradians, as Int16; magnitudes are the
//  Hanning-windowed Goertzel magnitude as Int16.  All routines read the
//  mixed receive buffer; carriers are visited from the highest received
//  frequency down, which is the lowest transmitted carrier first.
//

import Foundation

// MARK: - Symbol-timing tracker

/// Upstream `Track1CarPSK`: nudges the symbol pointer by one sample when the
/// filtered phase offset from the nearest constellation point drifts by more
/// than one sample's worth of carrier phase.
struct ARDOPPSKPhaseTracker: Sendable {
    private var modulusFactor = Double.pi / 2
    private var radiansPerSample = 0.0
    private var phaseAtLastTrack = 0.0
    private var filteredPhaseOffset = 0.0
    private let alpha = 0.3

    mutating func start(carrierFrequency: Int, modulation: ARDOPModulation, phase: Double) {
        modulusFactor = modulation == .psk4 ? .pi / 2 : .pi / 4
        radiansPerSample = Double(carrierFrequency) * 2 * .pi / 12_000
        let offset = phase - modulusFactor * (phase / modulusFactor).rounded(.toNearestOrEven)
        phaseAtLastTrack = offset
        filteredPhaseOffset = offset
    }

    /// Returns -1, 0 or +1 and applies the same step to `pointer`.
    mutating func track(pointer: inout Int, phase: Double) -> Int {
        let offset = phase - modulusFactor * (phase / modulusFactor).rounded(.toNearestOrEven)
        filteredPhaseOffset = (1 - alpha) * filteredPhaseOffset + alpha * offset
        if filteredPhaseOffset - phaseAtLastTrack > radiansPerSample {
            filteredPhaseOffset = offset - radiansPerSample
            phaseAtLastTrack = filteredPhaseOffset
            pointer -= 1
            return -1
        }
        if phaseAtLastTrack - filteredPhaseOffset > radiansPerSample {
            filteredPhaseOffset = offset + radiansPerSample
            phaseAtLastTrack = filteredPhaseOffset
            pointer += 1
            return 1
        }
        return 0
    }
}

// MARK: - Carrier demodulation

public enum ARDOPPSKDemodulator {
    public struct CarrierOutput: Sendable, Equatable {
        /// Differential phases in milliradians, one per data symbol.
        public let phases: [Int16]
        /// Symbol magnitudes.
        public let magnitudes: [Int16]
        /// Magnitude of the reference symbol (used by 16QAM's ring threshold).
        public let referenceMagnitude: Int16
    }

    /// Upstream `ComputeAng1_Ang2`: wrapped difference in milliradians.
    static func phaseDifference(_ angle1: Int, _ angle2: Int) -> Int {
        var difference = angle1 - angle2
        if difference < -3_142 { difference += 6_284 } else if difference > 3_142 { difference -= 6_284 }
        return difference
    }

    /// Upstream `Demod1CarPSK` / `Demod1Car16QAM` for one 100 baud carrier.
    /// `pointer` is at the reference symbol.  Returns `nil` when the buffer
    /// does not hold the reference plus `symbolCount` symbols.
    public static func demodulateCarrier(
        _ samples: [Int32],
        pointer: Int,
        carrierFrequency: Int,
        symbolCount: Int,
        modulation: ARDOPModulation
    ) -> CarrierOutput? {
        let samplesPerSymbol = 120
        guard modulation != .fsk4, samples.count - pointer >= samplesPerSymbol * (1 + symbolCount) else { return nil }
        let bin = Double(carrierFrequency) / 100
        var pointer = pointer
        var tracker = ARDOPPSKPhaseTracker()

        func measure(at pointer: Int) -> (phase: Double, magnitude: Double) {
            let result = ARDOPGoertzel.evaluate(samples, pointer: pointer, count: samplesPerSymbol, bin: bin, window: .hanning)
            return (result.phase, sqrt(result.magnitudeSquared))
        }

        let reference = measure(at: pointer)
        tracker.start(carrierFrequency: carrierFrequency, modulation: modulation, phase: reference.phase)
        let referenceMagnitude = Int16(clamping: Int32.vb(reference.magnitude))
        var previousPhase = Int(Int16(clamping: Int32.vb(1_000 * reference.phase)))
        pointer += samplesPerSymbol

        var phases = [Int16](repeating: 0, count: symbolCount)
        var magnitudes = [Int16](repeating: 0, count: symbolCount)
        for index in 0 ..< symbolCount {
            var current = measure(at: pointer)
            magnitudes[index] = Int16(clamping: Int32.vb(current.magnitude))
            var currentPhase = Int(Int32.vb(1_000 * current.phase))
            phases[index] = Int16(clamping: -phaseDifference(currentPhase, previousPhase))
            if tracker.track(pointer: &pointer, phase: current.phase) != 0 {
                current = measure(at: pointer)
                currentPhase = Int(Int32.vb(1_000 * current.phase))
            }
            previousPhase = currentPhase
            pointer += samplesPerSymbol
        }
        correctPhaseForTuningOffset(&phases, modulation: modulation)
        return CarrierOutput(phases: phases, magnitudes: magnitudes, referenceMagnitude: referenceMagnitude)
    }

    /// Upstream `CorrectPhaseForTuningOffset`: removes a residual frequency
    /// offset by subtracting the average distance of each phase from its
    /// nearest constellation point, with a linear ramp when both the first
    /// and last quarters have enough usable symbols.  1.0.2.9 tested the
    /// signed *sum* of the first quarter's offsets, which disabled drift
    /// correction whenever the offset was negative; the count test is the
    /// upstream fix adopted from 1.0.3.0 (`8f6ebc5`, 2026-10-10).
    static func correctPhaseForTuningOffset(_ phases: inout [Int16], modulation: ARDOPModulation) {
        let pskMode = modulation == .psk4 ? 4 : 8
        let margin = 2_793 / pskMode
        let increment = 6_284 / pskMode
        let count = phases.count
        var accumulated = 0, accumulatedCount = 0
        var beginning = 0, beginningCount = 0
        var end = 0, endCount = 0
        for (index, phase) in phases.enumerated() {
            let test = Int((Double(phase) / Double(increment)).rounded(.toNearestOrEven))
            let offset = Int(phase) - test * increment
            guard offset >= -margin, offset <= margin else { continue }
            accumulatedCount += 1
            accumulated += offset
            if index <= count / 4 {
                beginningCount += 1
                beginning += offset
            } else if index >= 3 * count / 4 {
                endCount += 1
                end += offset
            }
        }
        func rounded(_ numerator: Int, _ denominator: Int) -> Int {
            denominator > 0 ? Int((Double(numerator) / Double(denominator)).rounded(.toNearestOrEven)) : 0
        }
        let average = rounded(accumulated, accumulatedCount)
        let averageBeginning = rounded(beginning, beginningCount)
        let averageEnd = rounded(end, endCount)
        func wrapped(_ value: Double) -> Int16 {
            var phase = Int(Int32.vb(value))
            if phase > 3_142 { phase -= 6_284 } else if phase < -3_142 { phase += 6_284 }
            return Int16(clamping: phase)
        }
        if beginningCount > count / 8, endCount > count / 8 {
            for index in 0 ..< count {
                let ramp = Double(averageBeginning) * Double(count - index) / Double(count) + Double(averageEnd) * Double(index) / Double(count)
                phases[index] = wrapped(Double(phases[index]) - ramp)
            }
        } else if accumulatedCount > count / 2 {
            for index in 0 ..< count {
                phases[index] = wrapped(Double(phases[index] - Int16(clamping: average)))
            }
        }
    }

    /// Received carrier frequencies for a frame, highest first (upstream `DemodPSK` / `Demod16QAM`).
    public static func carrierFrequencies(carrierCount: Int) -> [Int] {
        if carrierCount == 1 { return [1_500] }
        let start = 1_400 + (carrierCount / 2) * 200
        return (0 ..< carrierCount).map { start - 200 * $0 }
    }

    /// Data symbols per carrier for a PSK/QAM descriptor (excluding the reference).
    public static func symbolsPerCarrier(_ descriptor: ARDOPFrameDescriptor) -> Int {
        let bytes = 1 + descriptor.dataLength + 2 + descriptor.reedSolomonLength
        switch descriptor.modulation {
        case .psk4: return bytes * 4
        case .psk8: return bytes * 8 / 3
        case .qam16: return bytes * 2
        case .fsk4: return 0
        }
    }
}

// MARK: - Symbol decisions and block decoding

enum ARDOPPSKDecoder {
    /// Upstream `Decode1CarPSK`'s sector decisions.
    static func symbol4PSK(_ phase: Int16) -> UInt8 {
        if phase < 786, phase > -786 { return 0 }
        if phase >= 786, phase < 2_356 { return 1 }
        if phase >= 2_356 || phase <= -2_356 { return 2 }
        return 3
    }

    static func symbol8PSK(_ phase: Int16) -> UInt8 {
        if phase < 393, phase > -393 { return 0 }
        if phase >= 393, phase < 1_179 { return 1 }
        if phase >= 1_179, phase < 1_965 { return 2 }
        if phase >= 1_965, phase < 2_751 { return 3 }
        if phase >= 2_751 || phase < -2_751 { return 4 }
        if phase >= -2_751, phase < -1_965 { return 5 }
        if phase >= -1_965, phase <= -1_179 { return 6 }
        return 7
    }

    /// Upstream `Decode1CarPSK`: phases to raw bytes, then CRC-first / RS.
    static func decodeCarrierPSK(phases: [Int16], modulation: ARDOPModulation, dataLength: Int, parityLength: Int, frameType: UInt8) -> [UInt8]? {
        var raw: [UInt8]
        switch modulation {
        case .psk4:
            raw = [UInt8](repeating: 0, count: phases.count / 4)
            for byte in raw.indices {
                for k in 0 ..< 4 { raw[byte] = (raw[byte] << 2) | symbol4PSK(phases[4 * byte + k]) }
            }
        case .psk8:
            raw = [UInt8](repeating: 0, count: phases.count * 3 / 8)
            for group in 0 ..< raw.count / 3 {
                var bits: UInt32 = 0
                for k in 0 ..< 8 { bits |= UInt32(symbol8PSK(phases[group * 8 + k])) << UInt32(21 - 3 * k) }
                raw[3 * group] = UInt8((bits >> 16) & 0xFF)
                raw[3 * group + 1] = UInt8((bits >> 8) & 0xFF)
                raw[3 * group + 2] = UInt8(bits & 0xFF)
            }
        default:
            return nil
        }
        return correct(raw, dataLength: dataLength, parityLength: parityLength, frameType: frameType)
    }

    /// Upstream `Decode1Car16QAM`: 8PSK sectors plus a tracked magnitude
    /// threshold separating the inner ring (symbols 8…15).
    static func decodeCarrier16QAM(phases: [Int16], magnitudes: [Int16], referenceMagnitude: Int16, dataLength: Int, parityLength: Int, frameType: UInt8) -> [UInt8]? {
        var raw = [UInt8](repeating: 0, count: phases.count / 2)
        var trackingThreshold = 0.75 * Double(referenceMagnitude)
        var threshold = Int16(clamping: Int32.vb(trackingThreshold))
        let alpha = 0.1
        for byte in raw.indices {
            for k in 0 ..< 2 {
                let index = 2 * byte + k
                var symbol = symbol8PSK(phases[index])
                if magnitudes[index] < threshold {
                    symbol += 8
                    trackingThreshold = (1 - alpha) * trackingThreshold + alpha * 1.5 * Double(magnitudes[index])
                } else {
                    trackingThreshold = (1 - alpha) * trackingThreshold + alpha * 0.75 * Double(magnitudes[index])
                }
                threshold = Int16(clamping: Int32.vb(trackingThreshold))
                raw[byte] = k == 0 ? symbol << 4 : raw[byte] + symbol
            }
        }
        return correct(raw, dataLength: dataLength, parityLength: parityLength, frameType: frameType)
    }

    /// CRC-first acceptance, then Reed-Solomon correction (as in the 4FSK path).
    static func correct(_ codeword: [UInt8], dataLength: Int, parityLength: Int, frameType: UInt8) -> [UInt8]? {
        guard codeword.count >= dataLength + 3 + parityLength else { return nil }
        let uncorrected = Array(codeword.prefix(dataLength + 3))
        var block: [UInt8]?
        if ARDOPCRC16.isValid(uncorrected, frameType: frameType) {
            block = uncorrected
        } else if let decoder = try? ARDOPReedSolomonDecoder(corrections: parityLength / 2),
                  case .valid(let corrected) = decoder.decode(Array(codeword.prefix(dataLength + 3 + parityLength))),
                  ARDOPCRC16.isValid(corrected, frameType: frameType) {
            block = corrected
        }
        guard let block, Int(block[0]) <= dataLength else { return nil }
        return Array(block[1 ..< 1 + Int(block[0])])
    }

    /// Upstream `WeightedAngleAvg`: magnitude-weighted vector mean of two phases.
    static func weightedAngleAverage(_ angle1: Int16, _ angle2: Int16, _ magnitude1: Int16, _ magnitude2: Int16) -> Int16 {
        let x = cos(Double(angle1) / 1_000) * Double(magnitude1) + cos(Double(angle2) / 1_000) * Double(magnitude2)
        let y = sin(Double(angle1) / 1_000) * Double(magnitude1) + sin(Double(angle2) / 1_000) * Double(magnitude2)
        return Int16(clamping: Int32.vb(1_000 * atan2(y, x)))
    }

    /// Upstream `WeightedMagnitudeAvg`.
    static func weightedMagnitudeAverage(_ magnitude1: Int16, _ magnitude2: Int16) -> Int16 {
        guard magnitude1 >= 0, magnitude2 >= 0 else { return 0 }
        let denominator = Double(magnitude1) + Double(magnitude2)
        guard denominator > 0 else { return 0 }
        let magnitude = (Double(magnitude1) * Double(magnitude1) + Double(magnitude2) * Double(magnitude2)) / denominator
        guard magnitude.isFinite else { return 0 }
        return Int16(clamping: Int32.vb(max(0, min(Double(Int16.max), magnitude))))
    }
}

// MARK: - Quality

/// Upstream `Main.UpdatePhaseConstellation`'s quality figure: 100 minus the
/// mean phase error as a fraction of half a constellation step, and for
/// 16QAM also scaled by the ring radius errors.  Zero when the inputs are
/// unusable, as upstream leaves it.
public enum ARDOPPSKQuality {
    public static func measure(phases: [Int16], magnitudes: [Int16], modulation: ARDOPModulation) -> Int {
        guard phases.count > 1, phases.count == magnitudes.count, modulation != .fsk4 else { return 0 }
        var magnitudeMax = 0.0
        for magnitude in magnitudes.dropFirst() {
            if magnitude < 0 { return 0 }
            magnitudeMax = max(magnitudeMax, Double(magnitude))
        }
        guard magnitudeMax > 0 else { return 0 }
        let isQAM = modulation == .qam16
        let pskPhases = modulation == .psk4 ? 4.0 : 8.0
        let step = 2 * Double.pi / pskPhases

        var averageInner = 0.0, averageOuter = 0.0
        var innerCount = 0, outerCount = 0
        if isQAM {
            for magnitude in magnitudes.dropFirst() {
                if Double(magnitude) < 0.75 * magnitudeMax {
                    averageInner += Double(magnitude); innerCount += 1
                } else {
                    averageOuter += Double(magnitude); outerCount += 1
                }
            }
            guard innerCount > 0, outerCount > 0 else { return 0 }
            averageInner /= Double(innerCount)
            averageOuter /= Double(outerCount)
            guard averageInner > 0, averageOuter > 0 else { return 0 }
        }

        var phaseErrorSum = 0.0
        var radiusErrorInner = 0.0, radiusErrorOuter = 0.0
        for index in 1 ..< phases.count {
            let phase = 0.001 * Double(phases[index])
            let point = (phase / step).rounded(.toNearestOrEven)
            if Double(magnitudes[index]) > (averageInner + averageOuter) / 2 {
                radiusErrorOuter += abs(averageOuter - Double(magnitudes[index]))
            } else {
                radiusErrorInner += abs(averageInner - Double(magnitudes[index]))
            }
            phaseErrorSum += abs(phase - point * step)
        }
        let symbols = Double(phases.count - 1)
        let phaseQuality = 100 - 200 * (phaseErrorSum / symbols) / step
        if isQAM {
            let radiusFactor = 1 - (radiusErrorInner / (Double(innerCount) * averageInner) + radiusErrorOuter / (Double(outerCount) * averageOuter))
            return Int(Int32.vb(max(0, radiusFactor * phaseQuality)))
        }
        return max(0, Int(Int32.vb(phaseQuality)))
    }
}

// MARK: - Frame decoding with memory ARQ

/// Upstream `DecodePSKData` / `Decode16QAMData` `Static` state: per-carrier
/// corrected data and phase/magnitude averages kept while the same frame
/// type repeats.  Unlike the 4FSK path, upstream's debug-path test here
/// leaves this active in a production install.
struct ARDOPPSKFrameMemory: Sendable {
    private var passed: UInt8 = 0
    private var corrected: [[UInt8]] = Array(repeating: [], count: 8)
    private var phaseAverages: [[Int16]] = Array(repeating: [], count: 8)
    private var magnitudeAverages: [[Int16]] = Array(repeating: [], count: 8)
    private var sumCounts = [Int](repeating: 0, count: 8)

    var passedMask: UInt8 { passed }

    mutating func reset() {
        passed = 0
        corrected = Array(repeating: [], count: 8)
        phaseAverages = Array(repeating: [], count: 8)
        magnitudeAverages = Array(repeating: [], count: 8)
        sumCounts = [Int](repeating: 0, count: 8)
    }

    /// Decodes all carriers of `descriptor`, averaging failed carriers with
    /// earlier attempts.  Returns the payload once every carrier has passed.
    mutating func decode(frameType: UInt8, descriptor: ARDOPFrameDescriptor, carriers: [ARDOPPSKDemodulator.CarrierOutput]) -> [UInt8]? {
        let isQAM = descriptor.modulation == .qam16
        var mask: UInt8 = 0x80
        for (index, carrier) in carriers.enumerated() {
            defer { mask >>= 1 }
            guard passed & mask == 0 else { continue }
            func attempt(phases: [Int16], magnitudes: [Int16]) -> [UInt8]? {
                if isQAM {
                    return ARDOPPSKDecoder.decodeCarrier16QAM(phases: phases, magnitudes: magnitudes, referenceMagnitude: carrier.referenceMagnitude, dataLength: descriptor.dataLength, parityLength: descriptor.reedSolomonLength, frameType: frameType)
                }
                return ARDOPPSKDecoder.decodeCarrierPSK(phases: phases, modulation: descriptor.modulation, dataLength: descriptor.dataLength, parityLength: descriptor.reedSolomonLength, frameType: frameType)
            }
            if let payload = attempt(phases: carrier.phases, magnitudes: carrier.magnitudes) {
                corrected[index] = payload
                passed |= mask
                sumCounts[index] = 0
            } else if sumCounts[index] == 0 {
                phaseAverages[index] = carrier.phases
                magnitudeAverages[index] = carrier.magnitudes
                sumCounts[index] = 1
            } else {
                var phases = carrier.phases
                var magnitudes = carrier.magnitudes
                for k in phases.indices where k < phaseAverages[index].count {
                    phaseAverages[index][k] = ARDOPPSKDecoder.weightedAngleAverage(phaseAverages[index][k], carrier.phases[k], magnitudeAverages[index][k], carrier.magnitudes[k])
                    phases[k] = phaseAverages[index][k]
                    if isQAM {
                        let sum = Int(magnitudeAverages[index][k]) * sumCounts[index] + Int(carrier.magnitudes[k])
                        magnitudeAverages[index][k] = Int16(clamping: sum / (sumCounts[index] + 1))
                        magnitudes[k] = magnitudeAverages[index][k]
                    } else {
                        magnitudeAverages[index][k] = ARDOPPSKDecoder.weightedMagnitudeAverage(magnitudeAverages[index][k], carrier.magnitudes[k])
                    }
                }
                sumCounts[index] += 1
                if let payload = attempt(phases: phases, magnitudes: magnitudes) {
                    corrected[index] = payload
                    passed |= mask
                }
            }
        }
        let complete = UInt8(truncatingIfNeeded: 0xFF << (8 - carriers.count))
        return passed == complete ? Array(corrected[0 ..< carriers.count].joined()) : nil
    }
}
