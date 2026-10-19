//
//  FSKFrameIdentifierDemodulator.swift
//  ARDOPCore
//

import Foundation

/// Coherent 4FSK frame-ID demodulator for a synchronized 10-symbol header.
public enum ARDOPFSKFrameIdentifierDemodulator {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidSampleCount
        case invalidTypeParity
        case sessionMismatch
    }

    public static func decode(_ samples: [Int32], sessionIdentifier: UInt8) throws -> UInt8 {
        let samplesPerSymbol = ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard samples.count == 10 * samplesPerSymbol else { throw Error.invalidSampleCount }
        var symbols: [UInt8] = []
        for symbolIndex in 0 ..< 10 {
            let window = Array(samples[(symbolIndex * samplesPerSymbol) ..< ((symbolIndex + 1) * samplesPerSymbol)])
            symbols.append(detectSymbol(window, polarity: symbolIndex.isMultiple(of: 2) ? 1 : -1))
        }
        let frameType = symbols[0 ..< 4].reduce(UInt8.zero) { ($0 << 2) | $1 }
        let sessionByte = symbols[5 ..< 9].reduce(UInt8.zero) { ($0 << 2) | $1 }
        guard symbols[4] == ARDOPFrameCatalog.typeParity(for: frameType), symbols[9] == symbols[4] else { throw Error.invalidTypeParity }
        guard sessionByte == frameType ^ sessionIdentifier else { throw Error.sessionMismatch }
        return frameType
    }

    private static func detectSymbol(_ samples: [Int32], polarity: Double) -> UInt8 {
        var bestSymbol: UInt8 = 0
        var bestEnergy = -Double.infinity
        for symbol in UInt8.zero ... 3 {
            let frequency = 1_425.0 + Double(symbol) * 50
            var inPhase = 0.0, quadrature = 0.0
            for (index, sample) in samples.enumerated() {
                let angle = 2 * .pi * frequency * Double(index) / Double(ARDOPFSKFrameIdentifierModulator.sampleRate)
                let value = Double(sample) * polarity
                inPhase += value * cos(angle)
                quadrature += value * sin(angle)
            }
            let energy = inPhase * inPhase + quadrature * quadrature
            if energy > bestEnergy { bestEnergy = energy; bestSymbol = symbol }
        }
        return bestSymbol
    }
}
