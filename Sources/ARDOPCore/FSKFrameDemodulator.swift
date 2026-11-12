//
//  FSKFrameDemodulator.swift
//  ARDOPCore
//
//  Whole-frame classic 4FSK demodulation on the mixed receive buffer,
//  following upstream DemodDecode4FSKData / Decode4FSK600bdData at ARDOP
//  1.0.2.9 for the single-carrier frames in the classic catalogue.  Memory
//  ARQ (tone-magnitude averaging across repeats) and per-block pass
//  accumulation belong to the ARQ layer and are not part of this routine.
//

import Foundation

public enum ARDOPFSKFrameDemodulator {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedFrameType(UInt8)
        case invalidSampleCount
    }

    /// Demodulates a synchronized raw waveform whose frame identifier starts at
    /// sample zero.  The samples are mixed and filtered first.
    public static func decode(_ samples: [Int32], sessionIdentifier: UInt8) throws -> ARDOPDecodedFrame {
        let headerLength = 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard samples.count >= headerLength else { throw Error.invalidSampleCount }
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(samples)
        var demodulator = ARDOPFSKDemodulator()
        return try decode(mixed: mixed, pointer: ARDOPMixFilter2000Hz.delay, sessionIdentifier: sessionIdentifier, demodulator: &demodulator)
    }

    /// Demodulates a frame whose identifier starts at `pointer` in an already
    /// mixed and filtered buffer.
    public static func decode(
        mixed: [Int32],
        pointer: Int,
        sessionIdentifier: UInt8,
        demodulator: inout ARDOPFSKDemodulator
    ) throws -> ARDOPDecodedFrame {
        guard let tones = ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: pointer) else { throw Error.invalidSampleCount }
        let frameType = try ARDOPFSKFrameIdentifierDemodulator.frameType(fromToneMagnitudes: tones, sessionIdentifier: sessionIdentifier)
        return try decode(mixed: mixed, pointer: pointer, frameType: frameType, sessionIdentifier: sessionIdentifier, demodulator: &demodulator)
    }

    /// Demodulates the body of a frame whose type is already known; `pointer`
    /// is the start of the frame identifier.
    public static func decode(
        mixed: [Int32],
        pointer: Int,
        frameType: UInt8,
        sessionIdentifier: UInt8,
        demodulator: inout ARDOPFSKDemodulator
    ) throws -> ARDOPDecodedFrame {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4,
              descriptor.carrierCount == 1, let byteCount = encodedByteCount(for: descriptor) else {
            throw Error.unsupportedFrameType(frameType)
        }
        let dataPointer = pointer + 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        let output: ARDOPFSKDemodulator.Output?
        if descriptor.baud == 600 {
            output = demodulator.demodulateOneCarrier600Baud(mixed, pointer: dataPointer, baud: 600, centreFrequency: 1_500, symbolCount: byteCount * 4)
        } else {
            output = demodulator.demodulateOneCarrier(mixed, pointer: dataPointer, baud: descriptor.baud, centreFrequency: 1_500, symbolCount: byteCount * 4)
        }
        guard let output else { throw Error.invalidSampleCount }
        let encoded = [frameType, frameType ^ sessionIdentifier] + output.data
        return try ARDOPFrameDecoder.decode(encoded, sessionIdentifier: sessionIdentifier)
    }

    /// Exact raw 12 kHz waveform length of a supported classic FSK data frame.
    public static func expectedSampleCount(for frameType: UInt8) -> Int? {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4,
              descriptor.carrierCount == 1, let byteCount = encodedByteCount(for: descriptor) else { return nil }
        let samplesPerSymbol = ARDOPCore.modemSampleRate / descriptor.baud
        return 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount + byteCount * 4 * samplesPerSymbol
    }

    /// Bytes on the air after the frame identifier: count, data, CRC and RS parity per block.
    static func encodedByteCount(for descriptor: ARDOPFrameDescriptor) -> Int? {
        guard descriptor.isDataFrame, [50, 100, 600].contains(descriptor.baud) else { return nil }
        if descriptor.baud == 600, descriptor.dataLength == 600, descriptor.reedSolomonLength == 150 {
            return 3 * (200 + 3 + 50)
        }
        return descriptor.dataLength + descriptor.reedSolomonLength + 3
    }
}
