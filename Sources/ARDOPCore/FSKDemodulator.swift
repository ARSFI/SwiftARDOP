//
//  FSKDemodulator.swift
//  ARDOPCore
//
//  Symbol-level 4FSK demodulation ported from ARDOP_Win/DemodulateDecode12K.vb
//  at ARDOP 1.0.2.9 (bc11cb3): Demod1Car4FSK, Demod1Car4FSK600bd,
//  Track1Car4FSK, Track1Car4FSK600bd, DemodFrameType4FSK,
//  Decode1Car4FSKFromTones and ComputeDecodeDistance.
//
//  All routines read the mixed, filtered receive buffer (see
//  ReceiveFrontEnd.swift).  Because mixing reverses the sideband, symbol 0 is
//  the *highest* received tone, `centre + 1.5 × baud`.
//

import Foundation

/// Pointer-based 4FSK demodulator working on the mixed receive buffer.
///
/// Symbol-timing history persists across calls, exactly as the `Static`
/// arrays in upstream do, so one instance should live for the life of the
/// receiver.
public struct ARDOPFSKDemodulator: Sendable {
    /// Tone magnitudes of the last frame demodulated (for the monitor's
    /// constellation, upstream `Update4FSKConstellation`).
    public internal(set) var lastToneMagnitudes: [Int32] = []

    public struct Output: Sendable, Equatable {
        /// Demodulated bytes, four symbols per byte, most significant first.
        public let data: [UInt8]
        /// Tone powers, four per symbol in symbol order, as upstream `intToneMags`.
        public let toneMagnitudes: [Int32]
    }

    private var symbolHistory: [UInt8] = [0, 0, 0]
    private var symbolHistory600: [UInt8] = [0, 0, 0]

    public init() {}

    // MARK: - 50 / 100 baud

    /// Upstream `Demod1Car4FSK`.
    ///
    /// `pointer` should be at the approximate start of the first symbol; the
    /// demodulator then tracks symbol timing by ±1 sample whenever three
    /// consecutive symbols differ, which covers about 2000 ppm of sample-rate
    /// error between stations.  Returns `nil` when `symbolCount` is not a
    /// multiple of four or the buffer is too short.
    public mutating func demodulateOneCarrier(
        _ samples: [Int32],
        pointer: Int,
        baud: Int,
        centreFrequency: Int,
        symbolCount: Int
    ) -> Output? {
        let samplesPerSymbol = ARDOPCore.modemSampleRate / baud
        guard symbolCount.isMultiple(of: 4), samples.count - pointer >= samplesPerSymbol * symbolCount else { return nil }

        var pointer = pointer
        var toneMagnitudes = Array(repeating: Int32.zero, count: 4 * symbolCount)
        var data = Array(repeating: UInt8.zero, count: symbolCount / 4)
        // Highest frequency first: equivalent to the lowest sent tone after sideband reversal.
        let searchFrequency = Int32.vb(Double(centreFrequency) + 1.5 * Double(baud))

        for byteIndex in data.indices {
            for symbolIndex in 0 ..< 4 {
                var magnitudes = [0.0, 0.0, 0.0, 0.0]
                for tone in 0 ..< 4 {
                    let bin = Double(searchFrequency - Int32(tone * baud)) / Double(baud)
                    magnitudes[tone] = ARDOPGoertzel.power(samples, pointer: pointer, count: samplesPerSymbol, bin: bin)
                }
                let symbol: UInt8
                if magnitudes[0] > magnitudes[1], magnitudes[0] > magnitudes[2], magnitudes[0] > magnitudes[3] {
                    symbol = 0
                } else if magnitudes[1] > magnitudes[0], magnitudes[1] > magnitudes[2], magnitudes[1] > magnitudes[3] {
                    symbol = 1
                } else if magnitudes[2] > magnitudes[0], magnitudes[2] > magnitudes[1], magnitudes[2] > magnitudes[3] {
                    symbol = 2
                } else {
                    symbol = 3
                }
                data[byteIndex] = (data[byteIndex] << 2) | symbol
                let base = 16 * byteIndex + 4 * symbolIndex
                for tone in 0 ..< 4 { toneMagnitudes[base + tone] = .vb(magnitudes[tone]) }

                symbolHistory[0] = symbolHistory[1]
                symbolHistory[1] = symbolHistory[2]
                symbolHistory[2] = symbol
                if symbolHistory[0] != symbolHistory[1], symbolHistory[1] != symbolHistory[2] {
                    Self.track(samples, pointer: &pointer, samplesPerSymbol: samplesPerSymbol, searchFrequency: Int(searchFrequency), baud: baud, previousSymbol: symbolHistory[1], step: 2)
                }
                pointer += samplesPerSymbol
            }
        }
        lastToneMagnitudes = toneMagnitudes
        return Output(data: data, toneMagnitudes: toneMagnitudes)
    }

    // MARK: - 600 baud

    /// Upstream `Demod1Car4FSK600bd`.  Same contract as `demodulateOneCarrier`
    /// with the 600 baud tone decision and a ±1 sample tracking probe.
    public mutating func demodulateOneCarrier600Baud(
        _ samples: [Int32],
        pointer: Int,
        baud: Int,
        centreFrequency: Int,
        symbolCount: Int,
        tracking: Bool = true
    ) -> Output? {
        let samplesPerSymbol = ARDOPCore.modemSampleRate / baud
        guard symbolCount.isMultiple(of: 4), samples.count - pointer >= samplesPerSymbol * symbolCount else { return nil }

        var pointer = pointer
        var toneMagnitudes = Array(repeating: Int32.zero, count: 4 * symbolCount)
        var data = Array(repeating: UInt8.zero, count: symbolCount / 4)
        let searchFrequency = Int32.vb(Double(centreFrequency) + 1.5 * Double(baud))
        // Upstream declares the symbol outside the loops; an all-zero window
        // (only possible past the buffer end) therefore repeats the last symbol.
        var symbol: UInt8 = 0

        for byteIndex in data.indices {
            for symbolIndex in 0 ..< 4 {
                var maximum: Int32 = 0
                let base = 16 * byteIndex + 4 * symbolIndex
                for tone in 0 ..< 4 {
                    let bin = Double(searchFrequency - Int32(tone * baud)) / Double(baud)
                    let magnitude = Int32.vb(ARDOPGoertzel.power(samples, pointer: pointer, count: samplesPerSymbol, bin: bin))
                    toneMagnitudes[base + tone] = magnitude
                    if magnitude > maximum {
                        maximum = magnitude
                        symbol = UInt8(tone)
                    }
                }
                data[byteIndex] = (data[byteIndex] << 2) | symbol
                symbolHistory600[0] = symbolHistory600[1]
                symbolHistory600[1] = symbolHistory600[2]
                symbolHistory600[2] = symbol
                if tracking, symbolHistory600[0] != symbolHistory600[1], symbolHistory600[1] != symbolHistory600[2] {
                    Self.track(samples, pointer: &pointer, samplesPerSymbol: samplesPerSymbol, searchFrequency: Int(searchFrequency), baud: baud, previousSymbol: symbolHistory600[1], step: 1)
                }
                pointer += samplesPerSymbol
            }
        }
        lastToneMagnitudes = toneMagnitudes
        return Output(data: data, toneMagnitudes: toneMagnitudes)
    }

    /// Fine symbol timing for 600 baud frames.  **Deviation from upstream**
    /// (see PORTING.md): ARDOP_Win's leader framing resolves symbol timing
    /// only to about ±8 samples, which 50 and 100 baud symbols tolerate but
    /// 20-sample symbols do not.  This scans one symbol period around
    /// `pointer` and returns the offset at which the first `symbolCount`
    /// data symbols show the cleanest tone separation.  ardopcf solves the
    /// same problem with a sliding-DFT tracker.
    public static func refine600BaudTiming(
        _ samples: [Int32],
        pointer: Int,
        baud: Int = 600,
        centreFrequency: Int = 1_500,
        symbolCount: Int = 48
    ) -> Int {
        let samplesPerSymbol = ARDOPCore.modemSampleRate / baud
        let searchFrequency = Int32.vb(Double(centreFrequency) + 1.5 * Double(baud))
        func totalPower(symbol: Int, start: Int) -> Double {
            var total = 0.0
            for tone in 0 ..< 4 {
                let bin = Double(searchFrequency - Int32(tone * baud)) / Double(baud)
                total += ARDOPGoertzel.power(samples, pointer: start + symbol * samplesPerSymbol, count: samplesPerSymbol, bin: bin)
            }
            return total
        }
        // Measure on the first symbols that carry energy, so a faded or
        // missing opening block (as in a retransmission) does not blind the
        // estimate.  A symbol counts when it has a tenth of the strongest
        // symbol power seen in a coarse pass over the available buffer.
        let availableSymbols = max(0, (samples.count - pointer) / samplesPerSymbol)
        var strongest = 0.0
        for symbol in stride(from: 0, to: availableSymbols, by: 16) { strongest = max(strongest, totalPower(symbol: symbol, start: pointer)) }
        var firstSymbol = 0
        while firstSymbol + symbolCount <= availableSymbols, totalPower(symbol: firstSymbol, start: pointer) < 0.1 * strongest { firstSymbol += 1 }
        if firstSymbol + symbolCount > availableSymbols { firstSymbol = 0 }

        func score(at offset: Int) -> Double? {
            let start = pointer + offset + firstSymbol * samplesPerSymbol
            guard start >= 0, samples.count - start >= samplesPerSymbol * symbolCount else { return nil }
            var score = 0.0
            for symbol in 0 ..< symbolCount {
                var maximum = 0.0
                var total = 0.0
                for tone in 0 ..< 4 {
                    let bin = Double(searchFrequency - Int32(tone * baud)) / Double(baud)
                    let power = ARDOPGoertzel.power(samples, pointer: start + symbol * samplesPerSymbol, count: samplesPerSymbol, bin: bin)
                    maximum = max(maximum, power)
                    total += power
                }
                if total > 0 { score += maximum / total }
            }
            return score
        }
        // The unrefined pointer wins ties, so a silent or missing start (as in
        // a retransmission whose first block is damaged) leaves timing alone.
        var bestOffset = 0
        var bestScore = score(at: 0) ?? 0
        for offset in (-samplesPerSymbol / 2) ..< (samplesPerSymbol - samplesPerSymbol / 2) where offset != 0 {
            if let candidate = score(at: offset), candidate > bestScore {
                bestScore = candidate
                bestOffset = offset
            }
        }
        return bestOffset
    }

    /// Upstream `Track1Car4FSK` / `Track1Car4FSK600bd`: compare the previous
    /// symbol's tone power `step` samples early and late and nudge the pointer
    /// one sample towards the stronger side.
    private static func track(
        _ samples: [Int32],
        pointer: inout Int,
        samplesPerSymbol: Int,
        searchFrequency: Int,
        baud: Int,
        previousSymbol: UInt8,
        step: Int
    ) {
        let bin = Double(searchFrequency - baud * Int(previousSymbol)) / Double(baud)
        let previous = pointer - samplesPerSymbol
        let early = ARDOPGoertzel.power(samples, pointer: previous - step, count: samplesPerSymbol, bin: bin)
        let centre = ARDOPGoertzel.power(samples, pointer: previous, count: samplesPerSymbol, bin: bin)
        let late = ARDOPGoertzel.power(samples, pointer: previous + step, count: samplesPerSymbol, bin: bin)
        if early > centre, early > late {
            pointer -= 1
        } else if late > centre, late > early {
            pointer += 1
        }
    }

    // MARK: - Frame type

    /// Upstream `DemodFrameType4FSK`: tone powers for the ten 50-baud frame-type
    /// symbols starting at `pointer`, four per symbol ordered 1575, 1525, 1475,
    /// 1425 Hz.  `nil` when fewer than 2400 samples remain.
    public static func frameTypeToneMagnitudes(_ samples: [Int32], pointer: Int) -> [Int32]? {
        guard pointer >= 0, samples.count - pointer >= 2_400 else { return nil }
        var toneMagnitudes = Array(repeating: Int32.zero, count: 40)
        var pointer = pointer
        for symbol in 0 ..< 10 {
            for tone in 0 ..< 4 {
                let bin = Double(1_575 - 50 * tone) / 50
                toneMagnitudes[4 * symbol + tone] = .vb(ARDOPGoertzel.power(samples, pointer: pointer, count: 240, bin: bin))
            }
            pointer += 240
        }
        return toneMagnitudes
    }

    /// Upstream `Decode1Car4FSKFromTones`: hard decisions from stored tone powers.
    public static func decodeFromTones(_ toneMagnitudes: [Int32]) -> [UInt8] {
        var data = Array(repeating: UInt8.zero, count: toneMagnitudes.count / 16)
        for byteIndex in data.indices {
            for symbolIndex in 0 ..< 4 {
                let index = 16 * byteIndex + 4 * symbolIndex
                let tones = toneMagnitudes[index ..< index + 4]
                data[byteIndex] = (data[byteIndex] << 2) | Self.symbol(from: tones)
            }
        }
        return data
    }

    /// Upstream's strict-comparison tone decision: ties fall through to symbol 3.
    public static func symbol(from tones: ArraySlice<Int32>) -> UInt8 {
        let t = Array(tones)
        if t[0] > t[1], t[0] > t[2], t[0] > t[3] { return 0 }
        if t[1] > t[0], t[1] > t[2], t[1] > t[3] { return 1 }
        if t[2] > t[0], t[2] > t[1], t[2] > t[3] { return 2 }
        return 3
    }

    /// Upstream `ComputeDecodeDistance`: how far five received symbols are from
    /// the symbols `frameType XOR identifier` plus its parity symbol would
    /// produce, normalised to 0…1.  `tonePointer` is 0 for the first header
    /// byte and 20 for the second.
    public static func decodeDistance(
        tonePointer: Int,
        toneMagnitudes: [Int32],
        frameType: UInt8,
        identifier: UInt8
    ) -> Double {
        var distance = 0.0
        var mask: UInt8 = 0xC0
        for symbol in 0 ..< 5 {
            let base = tonePointer + 4 * symbol
            // Int64 where upstream sums into Int32; identical unless VB would have thrown.
            var sum = Int64(0)
            for tone in 0 ..< 4 { sum += Int64(toneMagnitudes[base + tone]) }
            if sum == 0 { sum = 1 }
            let toneIndex: Int
            if symbol < 4 {
                toneIndex = Int(((frameType ^ identifier) & mask) >> UInt8(6 - 2 * symbol))
            } else {
                toneIndex = Int(ARDOPFrameCatalog.typeParity(for: frameType))
            }
            distance += 1 - Double(toneMagnitudes[base + toneIndex]) / Double(sum)
            mask >>= 2
        }
        return distance / 5
    }
}
