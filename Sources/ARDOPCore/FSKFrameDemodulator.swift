//
//  FSKFrameDemodulator.swift
//  ARDOPCore
//

import Foundation

/// Synchronized classic 4FSK frame demodulator.
public enum ARDOPFSKFrameDemodulator {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedFrameType(UInt8)
        case invalidSampleCount
    }

    /// Demodulates an unfiltered, synchronized classic FSK waveform with no leader.
    public static func decode(_ samples: [Int32], sessionIdentifier: UInt8) throws -> ARDOPDecodedFrame {
        let headerLength = 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard samples.count >= headerLength else { throw Error.invalidSampleCount }
        let frameType = try ARDOPFSKFrameIdentifierDemodulator.decode(Array(samples.prefix(headerLength)), sessionIdentifier: sessionIdentifier)
        guard let expectedSampleCount = expectedSampleCount(for: frameType) else {
            throw Error.unsupportedFrameType(frameType)
        }
        guard samples.count == expectedSampleCount else { throw Error.invalidSampleCount }
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType) else {
            throw Error.unsupportedFrameType(frameType)
        }
        let samplesPerSymbol = descriptor.baud == 50 ? 240 : (descriptor.baud == 100 ? 120 : 20)
        let byteCount: Int
        if descriptor.baud == 600, descriptor.dataLength == 600, descriptor.reedSolomonLength == 150 {
            byteCount = 3 * (200 + 3 + 50)
        } else {
            byteCount = descriptor.dataLength + descriptor.reedSolomonLength + 3
        }
        var carrierBytes = Array(repeating: Array(repeating: UInt8.zero, count: byteCount), count: descriptor.carrierCount)
        var offset = headerLength
        for byteIndex in 0 ..< byteCount {
            for symbolIndex in 0 ..< 4 {
                let window = Array(samples[offset ..< offset + samplesPerSymbol])
                for carrier in 0 ..< descriptor.carrierCount {
                    let polarity = descriptor.carrierCount == 1 && descriptor.baud != 600 && !symbolIndex.isMultiple(of: 2) ? -1.0 : 1.0
                    carrierBytes[carrier][byteIndex] = (carrierBytes[carrier][byteIndex] << 2) | detect(window, carrier: carrier, carrierCount: descriptor.carrierCount, baud: descriptor.baud, polarity: polarity)
                }
                offset += samplesPerSymbol
            }
        }
        let encoded = [frameType, frameType ^ sessionIdentifier] + carrierBytes.flatMap { $0 }
        return try ARDOPFrameDecoder.decode(encoded, sessionIdentifier: sessionIdentifier)
    }

    /// Exact 12 kHz waveform length for a supported classic FSK data frame.
    public static func expectedSampleCount(for frameType: UInt8) -> Int? {
        let headerLength = 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4,
              (descriptor.carrierCount == 1 || descriptor.carrierCount == 2 || descriptor.carrierCount == 4),
              (descriptor.baud == 50 || descriptor.baud == 100 || descriptor.baud == 600) else {
            return nil
        }
        let samplesPerSymbol = descriptor.baud == 50 ? 240 : (descriptor.baud == 100 ? 120 : 20)
        let byteCount: Int
        if descriptor.baud == 600, descriptor.dataLength == 600, descriptor.reedSolomonLength == 150 {
            byteCount = 3 * (200 + 3 + 50)
        } else {
            byteCount = descriptor.dataLength + descriptor.reedSolomonLength + 3
        }
        return headerLength + byteCount * 4 * samplesPerSymbol
    }

    private static func detect(_ samples: [Int32], carrier: Int, carrierCount: Int, baud: Int, polarity: Double) -> UInt8 {
        var best: (symbol: UInt8, energy: Double) = (0, -.infinity)
        for symbol in UInt8.zero ... 3 {
            let frequency: Double
            if carrierCount == 1 {
                switch baud {
                case 50: frequency = 1_425 + Double(symbol) * 50
                case 100: frequency = 1_350 + Double(symbol) * 100
                case 600: frequency = 600 + Double(symbol) * 600
                default: return 0
                }
            }
            else { frequency = (carrierCount == 2 ? [1_100.0, 1_600.0] : [600.0, 1_100.0, 1_600.0, 2_100.0])[carrier] + Double(symbol) * 100 }
            var i = 0.0, q = 0.0
            for (index, sample) in samples.enumerated() {
                let angle = 2 * .pi * frequency * Double(index) / 12_000
                let value = Double(sample) * polarity
                i += value * cos(angle); q += value * sin(angle)
            }
            let energy = i * i + q * q
            if energy > best.energy { best = (symbol, energy) }
        }
        return best.symbol
    }
}
