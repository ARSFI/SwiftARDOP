//
//  LeaderAcquisition.swift
//  ARDOPCore
//
//  Signal acquisition ported from ARDOP_Win/DemodulateDecode12K.vb at ARDOP
//  1.0.2.9 (bc11cb3): SearchFor2ToneLeader3, SpectralPeakLocator,
//  EnvelopeCorrelator, Acquire2ToneLeaderSymbolFraming, AcquireFrameSyncRSB,
//  ComputeDecodeDistance / MinimalDistanceFrameType, and the 4FSK quality
//  measure from Main.Update4FSKConstellation.
//
//  Deviations from upstream, both recorded in PORTING.md:
//  - Elapsed time ("20 s since the last good frame type decode") is measured
//    on the 12 kHz sample clock rather than the wall clock.  Identical in real
//    time, deterministic in tests.
//  - The minimal-distance decoder's non-matching branches compare the two
//    *minimum* distances.  1.0.2.9 compared against the distance of the last
//    candidate examined; upstream fixed the connected branch on 2026-10-18
//    and SwiftARDOP applies the same fix to the pending branch.
//

import Foundation

// MARK: - Two-tone leader search

/// Upstream `SearchFor2ToneLeader3`: detects the 50-baud two-tone leader
/// (1475 and 1525 Hz) in raw 12 kHz audio and measures its tuning offset.
public struct ARDOPLeaderSearch: Sendable {
    public struct Settings: Sendable, Equatable {
        /// `MCB.TuningRange`, Hz either side of nominal; 0 disables the coarse search.
        public var tuningRange = 100
        /// `MCB.Squelch`, dB.
        public var squelch = 5
        /// `MCB.SlowCPU`: advance two symbols per failed attempt instead of one.
        public var slowCPU = false
        public init() {}
    }

    public struct Detection: Sendable, Equatable {
        public let offsetHz: Double
        /// Leader S:N referred to a 3 kHz bandwidth, as reported to the host.
        public let signalToNoise: Int
    }

    /// Tuning offset estimate.  Upstream carries this across calls, refining
    /// it on every near-detection, so it persists here too.
    public private(set) var offsetHz: Double = 0
    private var priorFineOffset = 1_000.0
    private var lastGoodFrameTypeDecode = -3_600.0

    public init() {}

    /// Records a good frame-type decode; within 20 s of one the search skips
    /// the coarse pass and re-uses the last offset.
    public mutating func noteGoodFrameTypeDecode(at time: TimeInterval) {
        lastGoodFrameTypeDecode = time
    }

    /// Forces the next search to cover the whole tuning range (upstream sets
    /// `LastGoodTypeDecode` 30 s in the past on LISTEN and codec restarts).
    public mutating func forgetGoodFrameTypeDecode() {
        lastGoodFrameTypeDecode = -3_600
    }

    /// Examines 1200 samples at `pointer`.  On detection the pointer is left
    /// at the leader; otherwise it advances one symbol (two with `slowCPU`).
    public mutating func search(_ samples: [Int32], pointer: inout Int, now: TimeInterval, settings: Settings) -> Detection? {
        guard pointer >= 0, pointer <= samples.count - 1_200 else { return nil }
        let advance = settings.slowCPU ? 480 : 240
        var coarseOffset = 1_000.0

        if now - lastGoodFrameTypeDecode > 20, settings.tuningRange > 0 {
            // Coarse search: 10 Hz bins across the whole tuning range.
            var bins = Array(repeating: ARDOPGoertzel.Result.zero, count: 56)
            var magnitude = Array(repeating: 0.0, count: 56)
            let startBin = Int((Double(200 - settings.tuningRange) / 10).rounded(.toNearestOrEven))
            let stopBin = 55 - startBin
            for bin in startBin ... stopBin {
                bins[bin] = ARDOPGoertzel.evaluate(samples, pointer: pointer, count: 1_200, bin: Double(bin) + 122.5, window: .hamming)
                magnitude[bin] = bins[bin].magnitudeSquared
            }
            var maxPeakSN = 0.0
            var indexAtMaxPeak = 0
            for bin in (startBin + 5) ... (stopBin - 10) {
                let power = sqrt(magnitude[bin] * magnitude[bin + 5])
                let noise = (magnitude[bin - 5] + magnitude[bin - 3] + magnitude[bin + 8] + magnitude[bin + 10]) * 0.25
                let peak = power / noise
                if peak > maxPeakSN {
                    maxPeakSN = peak
                    indexAtMaxPeak = bin + 122
                }
            }
            guard indexAtMaxPeak - 123 >= startBin, indexAtMaxPeak - 118 <= stopBin else {
                pointer += advance
                priorFineOffset = 1_000
                return nil
            }
            var binAdjust = 0.0
            var interpolations = 0
            let low = indexAtMaxPeak - 122
            let adjust1475 = Self.spectralPeak(bins[low - 1], bins[low], bins[low + 1]).adjustment
            if abs(adjust1475) < 1 {
                binAdjust = adjust1475
                interpolations += 1
            }
            let adjust1525 = Self.spectralPeak(bins[low + 4], bins[low + 5], bins[low + 6]).adjustment
            if abs(adjust1525) < 1 {
                binAdjust += adjust1525
                interpolations += 1
            }
            guard interpolations > 0 else {
                pointer += advance
                priorFineOffset = 1_000
                return nil
            }
            binAdjust /= Double(interpolations)
            coarseOffset = 10 * (Double(indexAtMaxPeak) + binAdjust - 147)
        }

        let trialOffset = coarseOffset < 999 ? coarseOffset : offsetHz
        if abs(trialOffset) > Double(settings.tuningRange), settings.tuningRange > 0 {
            lastGoodFrameTypeDecode = now - 30 // force a full search next time
            pointer += advance
            priorFineOffset = 1_000
            return nil
        }

        // Fine measurement over five symbols with a Hamming window.
        func hamming(_ bin: Double) -> ARDOPGoertzel.Result {
            ARDOPGoertzel.evaluate(samples, pointer: pointer, count: 1_200, bin: bin, window: .hamming)
        }
        let leftCarrier = 147.5 + trialOffset / 10
        let rightCarrier = 152.5 + trialOffset / 10
        var noise = hamming(142.5 + trialOffset / 10).magnitudeSquared
        noise += hamming(145 + trialOffset / 10).magnitudeSquared
        noise += hamming(155 + trialOffset / 10).magnitudeSquared
        noise += hamming(157.5 + trialOffset / 10).magnitudeSquared
        noise *= 0.25
        let left = [hamming(leftCarrier - 1), hamming(leftCarrier), hamming(leftCarrier + 1)]
        let right = [hamming(rightCarrier - 1), hamming(rightCarrier), hamming(rightCarrier + 1)]
        let power = Self.twoTonePower(left[1].magnitudeSquared, right[1].magnitudeSquared)
        let snFull = 10 * log10(power / max(noise, 1_000))

        // Early detection over the first two symbols.
        func early(_ bin: Double) -> Double {
            ARDOPGoertzel.power(samples, pointer: pointer, count: 480, bin: bin)
        }
        var earlyNoise = early(57 + trialOffset / 25) + early(58 + trialOffset / 25) + early(62 + trialOffset / 25)
        earlyNoise = max(1_000, 0.25 * (earlyNoise + early(63 + trialOffset / 25)))
        let earlyPower = Self.twoTonePower(early(59 + trialOffset / 25), early(61 + trialOffset / 25))
        let snEarly = 10 * log10(earlyPower / earlyNoise)

        guard snFull > Double(4 + settings.squelch), snEarly > Double(settings.squelch) else {
            pointer += advance
            priorFineOffset = 1_000
            return nil
        }

        let leftPeak = Self.spectralPeak(left[0], left[1], left[2])
        let rightPeak = Self.spectralPeak(right[0], right[1], right[2])
        let totalMagnitude = leftPeak.magnitude + rightPeak.magnitude
        let interpolated = leftPeak.adjustment * leftPeak.magnitude / totalMagnitude
            + rightPeak.adjustment * rightPeak.magnitude / totalMagnitude
        guard abs(interpolated) < 1 else {
            pointer += advance
            priorFineOffset = 1_000
            return nil
        }
        offsetHz = trialOffset + (interpolated > 0 ? min(interpolated * 10, 3) : max(interpolated * 10, -3))

        // Require two consecutive detections that agree, which suppresses false triggers.
        guard abs(priorFineOffset - offsetHz) < 2.9 else {
            priorFineOffset = offsetHz
            pointer += 240
            return nil
        }
        priorFineOffset = 1_000
        let signalToNoise = Int((snFull - 24.77).rounded(.toNearestOrEven)) // 10 log10(3000 / 10)
        return Detection(offsetHz: offsetHz, signalToNoise: signalToNoise)
    }

    /// Rejects a single carrier; geometrically averages two tones within 4:1.
    private static func twoTonePower(_ left: Double, _ right: Double) -> Double {
        if left > 4 * right { return right }
        if right > 4 * left { return left }
        return sqrt(left * right)
    }

    /// Upstream `SpectralPeakLocator`, calibrated for the Hamming window.
    static func spectralPeak(_ below: ARDOPGoertzel.Result, _ centre: ARDOPGoertzel.Result, _ above: ARDOPGoertzel.Result) -> (adjustment: Double, magnitude: Double) {
        let centreMagnitude = sqrt(centre.magnitudeSquared)
        let leftMagnitude = sqrt(below.magnitudeSquared)
        let rightMagnitude = sqrt(above.magnitudeSquared)
        return (1.22 * (rightMagnitude - leftMagnitude) / (leftMagnitude + centreMagnitude + rightMagnitude), centreMagnitude)
    }
}

// MARK: - Symbol framing and frame sync

/// Symbol and frame synchronisation on the mixed receive buffer.
public enum ARDOPLeaderFraming {
    /// Upstream `EnvelopeCorrelator`: offset (0…359) of the symbol boundary
    /// after `pointer`, found by correlating a 75 Hz-filtered copy of the
    /// leader with one symbol of the leader template.  `nil` when there are
    /// not 720 samples or the correlation peak is not pronounced.
    public static func envelopeCorrelator(_ mixed: [Int32], pointer: Int) -> Int? {
        guard mixed.count >= pointer + 720 else { return nil }
        let filtered = ARDOPFilter75Hz.filter(mixed, pointer: pointer, count: 720)
        let template = ARDOPFSKFrameIdentifierModulator.twoToneLeaderTemplate
        var correlationMax = -1_000_000.0
        var indexAtMax = 0
        var maxProduct = 0.0
        for offset in 0 ..< 360 {
            var sum = 0.0
            for index in 0 ..< 240 {
                // 120 accommodates the 75 Hz filter delay.
                let product = Double(template[index]) * Double(filtered[120 + index + offset])
                sum += product
                if abs(product) > maxProduct { maxProduct = abs(product) }
            }
            if abs(sum) > correlationMax {
                correlationMax = abs(sum)
                indexAtMax = offset
            }
        }
        return correlationMax > 40 * maxProduct ? indexAtMax : nil
    }

    /// Upstream `Acquire2ToneLeaderSymbolFraming`: moves `pointer` to the
    /// nearest symbol boundary using the envelope correlator and the phase of
    /// the 1500 Hz leader carrier (nominally 0 or 180°).
    public static func acquireSymbolFraming(_ mixed: [Int32], pointer: inout Int) -> Bool {
        guard let correlation = envelopeCorrelator(mixed, pointer: pointer) else { return false }
        let localPointer = pointer + correlation
        var minimumError = 5_000.0
        var indexAtMinimum = 0
        for offset in -2 ... 2 {
            let phase = ARDOPGoertzel.evaluate(mixed, pointer: localPointer + offset, count: 240, bin: 30).phase
            let error = abs(phase - (phase / .pi).rounded(.toNearestOrEven) * .pi)
            if error < minimumError {
                minimumError = error
                indexAtMinimum = offset
            }
        }
        pointer = localPointer + indexAtMinimum
        return true
    }

    /// Upstream `AcquireFrameSyncRSB`: finds the sync symbol, the one leader
    /// symbol with no 180° phase step from its predecessor.  On success the
    /// pointer is left at the first frame-type symbol and the measured leader
    /// length in milliseconds is returned.  On failure the pointer backs up
    /// two symbols so the search can resume when more samples arrive.
    public static func acquireFrameSync(_ mixed: [Int32], pointer: inout Int) -> Int? {
        let availableSymbols = (mixed.count - pointer) / 240
        guard availableSymbols >= 3 else { return nil }
        var localPointer = pointer
        func phase(at pointer: Int) -> Double {
            ARDOPGoertzel.evaluate(mixed, pointer: pointer, count: 240, bin: 30).phase
        }
        func wrapped(_ difference: Double) -> Double {
            if difference > .pi { return difference - 2 * .pi }
            if difference < -.pi { return difference + 2 * .pi }
            return difference
        }
        var phase1 = phase(at: localPointer)
        localPointer += 240
        var phase2 = phase(at: localPointer)
        localPointer += 240
        for _ in 0 ... (availableSymbols - 3) {
            let phase3 = phase(at: localPointer)
            let difference12 = wrapped(phase1 - phase2)
            let difference23 = wrapped(phase2 - phase3)
            if abs(difference12) > 0.6667 * .pi, abs(difference23) < 0.3333 * .pi {
                // 30 is the initial read-pointer offset for the filter delay.
                let leaderReceivedMs = Int((Double(localPointer - 30) / 12).rounded(.toNearestOrEven))
                pointer = localPointer + 240
                return leaderReceivedMs
            }
            phase1 = phase2
            phase2 = phase3
            localPointer += 240
        }
        pointer = localPointer - 480
        return nil
    }
}

// MARK: - Frame type by minimal distance

/// Upstream `MinimalDistanceFrameType`: picks the valid frame type whose
/// expected tones are closest to the received frame-type tone powers, with
/// acceptance thresholds that depend on the ARQ session state.
public enum ARDOPFrameTypeDecoder {
    public enum SessionMode: Sendable, Equatable {
        /// FEC, monitoring, or no ARQ session yet: session ID 0xFF.
        case unconnected
        /// Between decoding a ConReq and receiving the ConAck.
        case pending(UInt8)
        case connected(UInt8)

        var sessionIdentifier: UInt8 {
            switch self {
            case .unconnected: return 0xFF
            case .pending(let identifier), .connected(let identifier): return identifier
            }
        }
    }

    public struct Context: Sendable, Equatable {
        public var sessionMode: SessionMode = .unconnected
        /// Session ID of the previous ARQ connection, for a late DISC.
        public var lastARQSessionIdentifier: UInt8 = 0xFF
        /// True in protocol states ISS and IDLE: only ACK, NAK, END, DISC,
        /// BREAK, ConRej and ConAck frames are candidates.
        public var restrictToISSFrames = false
        /// True while the IRS waits for the caller's ConAck (state IRS,
        /// substate IRSConAck): data frames cannot arrive, so they are not
        /// candidates.  Upstream fix adopted from 1.0.3.x (2026-10-27).
        public var awaitingConnectionAcknowledgement = false

        public init(sessionMode: SessionMode = .unconnected, lastARQSessionIdentifier: UInt8 = 0xFF, restrictToISSFrames: Bool = false, awaitingConnectionAcknowledgement: Bool = false) {
            self.sessionMode = sessionMode
            self.lastARQSessionIdentifier = lastARQSessionIdentifier
            self.restrictToISSFrames = restrictToISSFrames
            self.awaitingConnectionAcknowledgement = awaitingConnectionAcknowledgement
        }
    }

    public struct Decision: Sendable, Equatable {
        public let frameType: UInt8
        /// True on the acceptance paths where upstream records a good decode,
        /// which keeps the leader search in its narrow mode.
        public let refreshesTuning: Bool
    }

    private static func isCritical(_ frameType: UInt8) -> Bool {
        frameType >= 0xE0 || frameType == 0x23 || frameType == 0x2C || frameType == 0x29
    }

    public static func frameType(fromToneMagnitudes tones: [Int32], context: Context) -> Decision? {
        let candidates = context.restrictToISSFrames ? ARDOPFrameCatalog.validISSFrameTypes : ARDOPFrameCatalog.validFrameTypes
        let sessionIdentifier = context.sessionMode.sessionIdentifier
        let alternateIdentifier: UInt8
        if case .pending = context.sessionMode {
            alternateIdentifier = 0xFF
        } else {
            alternateIdentifier = context.lastARQSessionIdentifier
        }

        var minimum1 = 5.0, minimum2 = 5.0, minimum3 = 5.0
        var type1: UInt8 = 0, type2: UInt8 = 0, type3: UInt8 = 0
        for candidate in candidates {
            if context.awaitingConnectionAcknowledgement, ARDOPFrameCatalog.isDataFrame(candidate) { continue }
            let distance1 = ARDOPFSKDemodulator.decodeDistance(tonePointer: 0, toneMagnitudes: tones, frameType: candidate, identifier: 0)
            let distance2 = ARDOPFSKDemodulator.decodeDistance(tonePointer: 20, toneMagnitudes: tones, frameType: candidate, identifier: sessionIdentifier)
            let distance3 = ARDOPFSKDemodulator.decodeDistance(tonePointer: 20, toneMagnitudes: tones, frameType: candidate, identifier: alternateIdentifier)
            if distance1 < minimum1 { minimum1 = distance1; type1 = candidate }
            if distance2 < minimum2 { minimum2 = distance2; type2 = candidate }
            if distance3 < minimum3 { minimum3 = distance3; type3 = candidate }
        }

        switch context.sessionMode {
        case .unconnected:
            if type1 == 0x29, type3 == 0x29, minimum1 < 0.3 || minimum3 < 0.3 {
                return Decision(frameType: type1, refreshesTuning: false) // DISC from the previous session
            }
            if type1 == type2, minimum1 < 0.4 || minimum2 < 0.4 {
                return Decision(frameType: type1, refreshesTuning: true)
            }
            if minimum1 < 0.4, minimum1 < minimum2, ARDOPFrameCatalog.isDataFrame(type1) {
                return Decision(frameType: type1, refreshesTuning: false) // monitoring a session with another ID
            }
            if minimum2 < 0.4, minimum2 < minimum1, ARDOPFrameCatalog.isDataFrame(type2) {
                return Decision(frameType: type2, refreshesTuning: false)
            }
            return nil

        case .pending:
            if type1 == type2 {
                return minimum1 < 0.4 || minimum2 < 0.4 ? Decision(frameType: type1, refreshesTuning: true) : nil
            }
            if type1 == type3 {
                // A repeated ConReq: the ISS missed our ConAck.
                if (0x31 ... 0x38).contains(type1), minimum1 < 0.4 || minimum3 < 0.4 {
                    return Decision(frameType: type1, refreshesTuning: true)
                }
                return nil
            }
            // Upstream fix adopted from 1.0.3.x (2026-10-26): a single
            // disagreeing copy must not abort set-up as ConRejBusy/ConRejBW;
            // a captured ConAck was misread as BUSY and ended a usable call.
            if minimum1 < minimum2, minimum1 < 0.3, type1 != 0x2D, type1 != 0x2E { return Decision(frameType: type1, refreshesTuning: false) }
            if minimum2 < minimum1, minimum2 < 0.3, type2 != 0x2D, type2 != 0x2E { return Decision(frameType: type2, refreshesTuning: false) }
            return nil

        case .connected:
            if type1 == type2 {
                let threshold = isCritical(type1) ? 0.35 : 0.4
                return minimum1 < threshold || minimum2 < threshold ? Decision(frameType: type1, refreshesTuning: true) : nil
            }
            if minimum1 < minimum2, minimum1 < 0.3, !isCritical(type1) { return Decision(frameType: type1, refreshesTuning: true) }
            if minimum2 < minimum1, minimum2 < 0.3, !isCritical(type2) { return Decision(frameType: type2, refreshesTuning: true) }
            return nil
        }
    }
}

// MARK: - 4FSK quality

/// The quality figure upstream computes in `Main.Update4FSKConstellation`
/// from 4FSK tone powers: how far each symbol's dominant tone stands above
/// the other three.  Because the per-symbol radius is capped at 42 of 43, a
/// perfectly clean frame scores 98, not 100.
public enum ARDOP4FSKQuality {
    public static func measure(_ tones: [Int32]) -> Int? {
        guard tones.count >= 40, tones.count.isMultiple(of: 4) else { return nil }
        var distanceSum = 0.0
        for index in stride(from: 0, to: tones.count, by: 4) {
            let t = tones[index ..< index + 4].map(Int64.init)
            let scale = Double(t.reduce(0, +)) / 80
            var radius = 0
            if scale > 0 {
                let others: Int64
                if t[0] > t[1], t[0] > t[2], t[0] > t[3] {
                    others = t[1] + t[2] + t[3]
                } else if t[1] > t[0], t[1] > t[2], t[1] > t[3] {
                    others = t[0] + t[2] + t[3]
                } else if t[2] > t[0], t[2] > t[1], t[2] > t[3] {
                    others = t[0] + t[1] + t[3]
                } else {
                    others = t[0] + t[1] + t[2]
                }
                radius = Int(max(5, 42 - Double(others) / scale).rounded(.toNearestOrEven))
            }
            distanceSum += Double(43 - radius)
        }
        let symbols = Double(tones.count / 4)
        return max(0, Int((100 - 2.4 * (distanceSum / symbols)).rounded(.toNearestOrEven)))
    }
}
