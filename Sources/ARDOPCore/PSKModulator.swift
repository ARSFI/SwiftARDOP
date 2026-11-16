//
//  PSKModulator.swift
//  ARDOPCore
//
//  PSK and 16QAM modulation ported from ARDOP_Win/EncodeModulate.vb at
//  ARDOP 1.0.2.9 (bc11cb3): GeneratePSKTemplates, ModPSK, ModQAM and
//  GetSym8PSK.  Symbols are differentially encoded per carrier against a
//  reference symbol that follows the 4FSK frame type.  Carriers are
//  centred on 1500 Hz, 200 Hz apart, skipping 1500 Hz in multi-carrier
//  modes; the last carrier's addition applies the crest-factor scaling.
//

import Foundation

public enum ARDOPPSKModulator {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedFrameType(UInt8)
        case invalidEncodedFrame
    }

    static let carrierFrequencies: [Double] = [800, 1_000, 1_200, 1_400, 1_500, 1_600, 1_800, 2_000, 2_200]
    static let samplesPerSymbol = 120
    static let amplitude = 26_000.0

    /// Upstream `intPSK100bdCarTemplate(carrier, phase, sample)`: one 100 baud
    /// symbol of each carrier at phases 0, 45, 90 and 135 degrees.  The
    /// opposite phases are the negated templates.
    static let templates: [[[Int32]]] = carrierFrequencies.map { frequency in
        (0 ..< 4).map { phase in
            (0 ..< samplesPerSymbol).map { sample in
                .vb(amplitude * sin(2 * .pi * Double(phase) / 8 + 2 * .pi * frequency * Double(sample) / 12_000))
            }
        }
    }

    /// Upstream `ModPSK` / `ModQAM`: leader, 4FSK frame type, one reference
    /// symbol per carrier, then differentially encoded data symbols, through
    /// the transmit filter for the frame's bandwidth.
    public static func modulate(encodedFrame: [UInt8], leaderSymbols: Int, trailerLengthMs: Int = ARDOPFSKTransmitFilter.defaultTrailerLengthMs) throws -> [Int32] {
        guard let frameType = encodedFrame.first, let descriptor = ARDOPFrameCatalog.descriptor(for: frameType),
              descriptor.isDataFrame, descriptor.baud == 100, descriptor.modulation != .fsk4 else {
            throw Error.unsupportedFrameType(encodedFrame.first ?? 0)
        }
        let carriers = descriptor.carrierCount
        guard encodedFrame.count > 2, (encodedFrame.count - 2).isMultiple(of: carriers) else { throw Error.invalidEncodedFrame }
        let bytesPerCarrier = (encodedFrame.count - 2) / carriers
        let (startCarrier, scaling): (Int, Double)
        switch carriers {
        case 1: (startCarrier, scaling) = (4, 1.0)
        case 2: (startCarrier, scaling) = (3, 0.53)
        case 4: (startCarrier, scaling) = (2, 0.29)
        default: (startCarrier, scaling) = (0, 0.17)
        }
        let dataSymbols: Int
        switch descriptor.modulation {
        case .psk4: dataSymbols = 4 * bytesPerCarrier
        case .psk8: dataSymbols = 8 * bytesPerCarrier / 3
        case .qam16: dataSymbols = 2 * bytesPerCarrier
        case .fsk4: throw Error.unsupportedFrameType(frameType)
        }

        let sessionIdentifier = encodedFrame[0] ^ encodedFrame[1]
        var samples = ARDOPFSKFrameIdentifierModulator.modulate(frameType: frameType, sessionIdentifier: sessionIdentifier, leaderSymbols: leaderSymbols)
        // Upstream dimensions the buffer one sample longer than it fills.
        samples.append(contentsOf: [Int32](repeating: 0, count: samplesPerSymbol * (1 + dataSymbols) + 1))
        var pointer = samples.count - samplesPerSymbol * (1 + dataSymbols) - 1
        var lastSymbol = [UInt8](repeating: 0, count: 9)

        /// Adds one symbol of `carrier` at template phase index `phase` (0…7), negating for 4…7.
        func add(carrier: Int, phase: Int, scale: Double, isLastCarrier: Bool, at pointer: Int) {
            let table = templates[carrier][phase % 4]
            let negate = phase >= 4
            for n in 0 ..< samplesPerSymbol {
                let value = Double(table[n]) * scale
                var sample = Double(samples[pointer + n])
                sample = negate ? sample - value : sample + value
                var rounded = Int32.vb(sample)
                if isLastCarrier { rounded = .vb(Double(rounded) * scaling) }
                samples[pointer + n] = rounded
            }
        }

        // Reference symbol: phase 0 on every carrier.
        var carrierIndex = startCarrier
        for i in 0 ..< carriers {
            add(carrier: carrierIndex, phase: 0, scale: 1, isLastCarrier: i == carriers - 1, at: pointer)
            carrierIndex += 1
            if carrierIndex == 4 { carrierIndex += 1 }
        }
        pointer += samplesPerSymbol

        var dataPointer = 2
        switch descriptor.modulation {
        case .psk4:
            for _ in 0 ..< bytesPerCarrier {
                for k in 0 ..< 4 {
                    carrierIndex = startCarrier
                    for i in 0 ..< carriers {
                        let symbol = (encodedFrame[dataPointer + i * bytesPerCarrier] >> UInt8(2 * (3 - k))) & 0x03
                        let toSend = (lastSymbol[carrierIndex] + symbol) % 4
                        // 4PSK uses every other 8PSK phase.
                        add(carrier: carrierIndex, phase: Int(toSend) * 2, scale: 1, isLastCarrier: i == carriers - 1, at: pointer)
                        lastSymbol[carrierIndex] = toSend
                        carrierIndex += 1
                        if carrierIndex == 4 { carrierIndex += 1 }
                    }
                    pointer += samplesPerSymbol
                }
                dataPointer += 1
            }
        case .psk8:
            for _ in 0 ..< bytesPerCarrier / 3 {
                for k in 0 ..< 8 {
                    carrierIndex = startCarrier
                    for i in 0 ..< carriers {
                        let symbol = symbol8PSK(encodedFrame, dataPointer: dataPointer, k: k, carrier: i, bytesPerCarrier: bytesPerCarrier)
                        let toSend = (lastSymbol[carrierIndex] + symbol) % 8
                        add(carrier: carrierIndex, phase: Int(toSend), scale: 1, isLastCarrier: i == carriers - 1, at: pointer)
                        lastSymbol[carrierIndex] = toSend
                        carrierIndex += 1
                        if carrierIndex == 4 { carrierIndex += 1 }
                    }
                    pointer += samplesPerSymbol
                }
                dataPointer += 3
            }
        case .qam16:
            for _ in 0 ..< bytesPerCarrier {
                for k in 0 ..< 2 {
                    carrierIndex = startCarrier
                    for i in 0 ..< carriers {
                        let symbol = (encodedFrame[dataPointer + i * bytesPerCarrier] >> UInt8(4 * (1 - k))) & 0x0F
                        let toSend = (lastSymbol[carrierIndex] + (symbol & 0x07)) % 8
                        // Symbols 8…15 are the inner ring at half amplitude.
                        add(carrier: carrierIndex, phase: Int(toSend), scale: symbol < 8 ? 1 : 0.5, isLastCarrier: i == carriers - 1, at: pointer)
                        lastSymbol[carrierIndex] = toSend
                        carrierIndex += 1
                        if carrierIndex == 4 { carrierIndex += 1 }
                    }
                    pointer += samplesPerSymbol
                }
                dataPointer += 1
            }
        case .fsk4:
            break
        }

        switch carriers {
        case 1: return ARDOPFSKTransmitFilter.filter200Hz(samples, trailerLengthMs: trailerLengthMs)
        case 2: return ARDOPFSKTransmitFilter.filter500Hz(samples, trailerLengthMs: trailerLengthMs)
        case 4: return ARDOPFSKTransmitFilter.filter1000Hz(samples, trailerLengthMs: trailerLengthMs)
        default: return ARDOPFSKTransmitFilter.filter2000Hz(samples, trailerLengthMs: trailerLengthMs)
        }
    }

    /// Upstream `GetSym8PSK`: symbol `k` (0…7) of the 24-bit group starting at `dataPointer`.
    static func symbol8PSK(_ encoded: [UInt8], dataPointer: Int, k: Int, carrier: Int, bytesPerCarrier: Int) -> UInt8 {
        let base = dataPointer + carrier * bytesPerCarrier
        let bits = (UInt32(encoded[base]) << 16) | (UInt32(encoded[base + 1]) << 8) | UInt32(encoded[base + 2])
        return UInt8((bits >> UInt32(3 * (7 - k))) & 0x7)
    }
}
