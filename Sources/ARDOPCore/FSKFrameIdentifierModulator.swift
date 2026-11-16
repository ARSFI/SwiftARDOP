//
//  FSKFrameIdentifierModulator.swift
//  ARDOPCore
//
//  50-baud 4FSK frame-ID synthesis ported from ARDOP_Win/EncodeModulate.vb
//  at 5d8cfeb. Filtering and payload modulation are separate stages.
//

import Foundation

/// Produces the unfiltered 12 kHz waveform for ARDOP's two-byte 4FSK frame ID.
public enum ARDOPFSKFrameIdentifierModulator {
    public static let symbolSampleCount = 240
    public static let sampleRate = 12_000
    public static let amplitude = 26_000.0

    /// One 20 ms symbol of the 50-baud two-tone leader (1475 and 1525 Hz),
    /// upstream `int50BaudTwoToneLeaderTemplate`.  The receiver's envelope
    /// correlator matches against this same table.
    public static let twoToneLeaderTemplate: [Int32] = (0 ..< symbolSampleCount).map { index in
        let time = Double(index) / Double(sampleRate)
        return .vb(amplitude * 0.55 * (sin(2 * .pi * 1_475 * time) - sin(2 * .pi * 1_525 * time)))
    }

    /// Encodes the frame type and its session-bound companion into ten 50-baud symbols.
    /// `leaderSymbols` is the number of 20 ms leader/sync symbols to prepend.
    public static func modulate(frameType: UInt8, sessionIdentifier: UInt8, leaderSymbols: Int = 0) -> [Int32] {
        precondition(leaderSymbols >= 0)
        let header = [frameType, frameType ^ sessionIdentifier]
        var samples = leader(leaderSymbols: leaderSymbols)

        for byteIndex in header.indices {
            for symbolIndex in 0 ..< 5 {
                let symbol: UInt8
                if symbolIndex < 4 {
                    symbol = (header[byteIndex] >> UInt8(2 * (3 - symbolIndex))) & 0x03
                } else {
                    symbol = ARDOPFrameCatalog.typeParity(for: frameType)
                }
                let polarity: Int32 = ((byteIndex * 5 + symbolIndex) & 1) == 0 ? 1 : -1
                samples.append(contentsOf: fskSymbol(symbol: symbol, polarity: polarity))
            }
        }
        return samples
    }

    /// Produces an unfiltered classic 4FSK data-frame waveform from an encoded frame.
    public static func modulateData(frameType: UInt8, encodedFrame: [UInt8], leaderSymbols: Int = 0) -> [Int32]? {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4,
              encodedFrame.count >= 2, (encodedFrame.count - 2).isMultiple(of: descriptor.carrierCount) else { return nil }
        if descriptor.baud == 600 { return modulate600Baud(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols) }
        let sessionIdentifier = encodedFrame[0] ^ encodedFrame[1]
        var samples = modulate(frameType: frameType, sessionIdentifier: sessionIdentifier, leaderSymbols: leaderSymbols)
        let bytesPerCarrier = (encodedFrame.count - 2) / descriptor.carrierCount
        let samplesPerSymbol = descriptor.baud == 50 ? 240 : 120
        let scaling: Double = descriptor.carrierCount == 1 ? 1 : (descriptor.carrierCount == 2 ? 0.51 : 0.27)

        for byteIndex in 0 ..< bytesPerCarrier {
            for symbolIndex in 0 ..< 4 {
                var mixed = Array(repeating: 0.0, count: samplesPerSymbol)
                for carrier in 0 ..< descriptor.carrierCount {
                    let byte = encodedFrame[2 + (carrier * bytesPerCarrier) + byteIndex]
                    let symbol = (byte >> UInt8(2 * (3 - symbolIndex))) & 0x03
                    let frequency = dataFrequency(carrier: carrier, symbol: symbol, carrierCount: descriptor.carrierCount, baud: descriptor.baud)
                    let polarity = descriptor.carrierCount == 1 && symbolIndex.isMultiple(of: 2) == false ? -1.0 : 1.0
                    for sampleIndex in 0 ..< samplesPerSymbol {
                        mixed[sampleIndex] += polarity * amplitude * 1.1 * sin(2 * .pi * frequency * Double(sampleIndex) / Double(sampleRate))
                    }
                }
                samples.append(contentsOf: mixed.map { Int32(($0 * scaling).rounded(.toNearestOrEven)) })
            }
        }
        return samples
    }

    /// Produces a transmit-ready waveform for a classic 200 Hz, 50-baud 4FSK frame.
    public static func modulateFiltered200Hz(frameType: UInt8, encodedFrame: [UInt8], leaderSymbols: Int = 0) -> [Int32]? {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType),
              descriptor.modulation == .fsk4, descriptor.carrierCount == 1, descriptor.baud == 50,
              let rawSamples = modulateData(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols) else {
            return nil
        }
        return ARDOPFSKTransmitFilter.filter200Hz(rawSamples)
    }

    public static func modulateFiltered500Hz(frameType: UInt8, encodedFrame: [UInt8], leaderSymbols: Int = 0) -> [Int32]? {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4,
              descriptor.carrierCount == 1, descriptor.baud == 100,
              let rawSamples = modulateData(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols) else { return nil }
        return ARDOPFSKTransmitFilter.filter500Hz(rawSamples)
    }

    /// Upstream `ModTwoToneTest`: 250 leader symbols (5 s), unfiltered, used
    /// to set the transmitter's drive level.
    public static func twoToneTest() -> [Int32] {
        leader(leaderSymbols: 250)
    }

    private static func leader(leaderSymbols: Int) -> [Int32] {
        guard leaderSymbols > 0 else { return [] }
        var samples: [Int32] = []
        samples.reserveCapacity(leaderSymbols * symbolSampleCount)
        var polarity: Int32 = leaderSymbols.isMultiple(of: 2) ? 1 : -1

        for symbolIndex in 0 ..< leaderSymbols {
            let syncPolarity: Int32 = symbolIndex == leaderSymbols - 1 ? -polarity : polarity
            for sampleIndex in 0 ..< symbolSampleCount {
                let time = Double(sampleIndex) / Double(sampleRate)
                let value = amplitude * 0.55 * (sin(2 * .pi * 1_475 * time) - sin(2 * .pi * 1_525 * time))
                samples.append(Int32((value * Double(syncPolarity)).rounded(.toNearestOrEven)))
            }
            polarity = -polarity
        }
        return samples
    }

    private static func fskSymbol(symbol: UInt8, polarity: Int32) -> [Int32] {
        let frequency = 1_425.0 + (Double(symbol) * 50)
        return (0 ..< symbolSampleCount).map { sampleIndex in
            let time = Double(sampleIndex) / Double(sampleRate)
            let value = amplitude * 1.1 * sin(2 * .pi * frequency * time)
            return Int32(value.rounded(.toNearestOrEven)) * polarity
        }
    }

    private static func dataFrequency(carrier: Int, symbol: UInt8, carrierCount: Int, baud: Int) -> Double {
        if carrierCount == 1 { return baud == 50 ? 1_425 + (Double(symbol) * 50) : 1_350 + (Double(symbol) * 100) }
        let bases: [Double] = carrierCount == 2 ? [1_100, 1_600] : [600, 1_100, 1_600, 2_100]
        return bases[carrier] + (Double(symbol) * 100)
    }

    private static func modulate600Baud(frameType: UInt8, encodedFrame: [UInt8], leaderSymbols: Int) -> [Int32] {
        let sessionIdentifier = encodedFrame[0] ^ encodedFrame[1]
        var samples = modulate(frameType: frameType, sessionIdentifier: sessionIdentifier, leaderSymbols: leaderSymbols)
        for byte in encodedFrame.dropFirst(2) {
            for shift in stride(from: 6, through: 0, by: -2) {
                let frequency = 600.0 + Double((byte >> UInt8(shift)) & 0x03) * 600
                samples.append(contentsOf: (0 ..< 20).map { index in
                    Int32((amplitude * 1.1 * sin(2 * .pi * frequency * Double(index) / Double(sampleRate))).rounded(.toNearestOrEven))
                })
            }
        }
        return samples
    }
}
