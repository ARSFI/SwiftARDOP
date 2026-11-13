//
//  FSKTransmitFilter.swift
//  ARDOPCore
//
//  Transmit band-limiting filters ported from ARDOP_Win/EncodeModulate.vb at
//  1.0.2.9 (bc11cb3): AddTrailer, FSXmtFilter200_1500Hz, FSXmtFilter500_1500Hz,
//  FSXmtFilter1000_1500Hz and FSXmtFilter2000_1500Hz.  All four are
//  frequency-sampling filters (120-sample comb plus resonators 100 Hz apart,
//  centred on 1500 Hz) that differ only in which resonators are summed and
//  with what weights.  Each appends the trailer first, then filters with a
//  60-sample delay and hard-clips at ±32700.
//

import Foundation

public enum ARDOPFSKTransmitFilter {
    /// `MCB.TrailerLength` in ms; upstream default 0 gives a single 10 ms trailer symbol.
    public static let defaultTrailerLengthMs = 0

    private static let radius = 0.9995
    private static let length = 120
    private static let delay = 60
    private static let radiusN = pow(radius, Double(length))
    private static let radiusSquared = radius * radius
    private static let trailerSymbol: [Int32] = (0 ..< 120).map { .vb(26_000 * sin(2 * .pi * 1_500 * Double($0) / 12_000)) }

    /// Upstream `AddTrailer`: one 1500 Hz symbol plus one per 10 ms of trailer length.
    public static func appendingTrailer(_ samples: [Int32], trailerLengthMs: Int = defaultTrailerLengthMs) -> [Int32] {
        var output = samples
        for _ in 0 ..< (1 + trailerLengthMs / 10) { output.append(contentsOf: trailerSymbol) }
        return output
    }

    /// 200 Hz filter for 50 baud single-carrier frames (bins 14…16).
    public static func filter200Hz(_ input: [Int32], trailerLengthMs: Int = defaultTrailerLengthMs) -> [Int32] {
        apply(input, bins: 14 ... 16, trailerLengthMs: trailerLengthMs) { $0 == 15 ? -1 : 0.7389 }
    }

    /// 500 Hz filter for 100 baud single-carrier frames (bins 12…18).
    public static func filter500Hz(_ input: [Int32], trailerLengthMs: Int = defaultTrailerLengthMs) -> [Int32] {
        let weights = [0.10601, -0.59383, 1, -1, 1, -0.59383, 0.10601]
        return apply(input, bins: 12 ... 18, trailerLengthMs: trailerLengthMs) { weights[$0 - 12] }
    }

    /// 1000 Hz filter for two-carrier frames (bins 10…20).
    public static func filter1000Hz(_ input: [Int32], trailerLengthMs: Int = defaultTrailerLengthMs) -> [Int32] {
        apply(input, bins: 10 ... 20, trailerLengthMs: trailerLengthMs) { bin in
            if bin == 10 || bin == 20 { return 0.377 }
            return bin.isMultiple(of: 2) ? 1 : -1
        }
    }

    /// 2000 Hz filter for four-carrier and 600 baud frames (bins 5…25).
    public static func filter2000Hz(_ input: [Int32], trailerLengthMs: Int = defaultTrailerLengthMs) -> [Int32] {
        apply(input, bins: 5 ... 25, trailerLengthMs: trailerLengthMs) { bin in
            if bin == 5 || bin == 25 { return -0.371 }
            return bin.isMultiple(of: 2) ? 1 : -1
        }
    }

    private static func apply(_ samples: [Int32], bins: ClosedRange<Int>, trailerLengthMs: Int, weight: (Int) -> Double) -> [Int32] {
        let input = appendingTrailer(samples, trailerLengthMs: trailerLengthMs)
        guard !input.isEmpty else { return [] }
        let coefficients = bins.map { 2 * radius * cos(2 * .pi * Double($0) / Double(length)) }
        let weights = bins.map(weight)
        var z1 = Array(repeating: 0.0, count: bins.count)
        var z2 = Array(repeating: 0.0, count: bins.count)
        var zin1 = 0.0, zin2 = 0.0
        var output = Array(repeating: Int32.zero, count: input.count)

        for index in 0 ..< input.count + delay {
            let zin: Double
            if index < length {
                zin = Double(input[index])
            } else if index < input.count {
                zin = Double(input[index]) - radiusN * Double(input[index - length])
            } else {
                zin = -radiusN * Double(input[index - length])
            }
            let comb = zin - zin2 * radiusSquared
            zin2 = zin1
            zin1 = zin

            // Upstream accumulates into the Int32 output element, rounding after each resonator.
            var accumulator: Int32 = 0
            for resonator in 0 ..< bins.count {
                let current = comb + coefficients[resonator] * z1[resonator] - radiusSquared * z2[resonator]
                z2[resonator] = z1[resonator]
                z1[resonator] = current
                if index >= delay { accumulator = .vb(Double(accumulator) + weights[resonator] * current) }
            }
            if index >= delay {
                output[index - delay] = max(-32_700, min(32_700, .vb(Double(accumulator) * 0.00833333333)))
            }
        }
        return output
    }
}
