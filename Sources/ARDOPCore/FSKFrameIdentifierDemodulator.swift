//
//  FSKFrameIdentifierDemodulator.swift
//  ARDOPCore
//
//  Exact decoding of the ten-symbol 4FSK frame type from tone powers.  This
//  is the strict, session-bound check used by tests and the file harness;
//  the live receiver's minimal-distance decoder (upstream
//  MinimalDistanceFrameType) is layered on the same tone powers.
//

import Foundation

public enum ARDOPFSKFrameIdentifierDemodulator {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidSampleCount
        case invalidTypeParity
        case sessionMismatch
    }

    /// Decodes a synchronized, raw 2400-sample frame identifier.
    ///
    /// The samples are run through the receive front end first, as every
    /// ARDOP demodulator expects.
    public static func decode(_ samples: [Int32], sessionIdentifier: UInt8) throws -> UInt8 {
        guard samples.count == 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount else { throw Error.invalidSampleCount }
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(samples)
        guard let tones = ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: ARDOPMixFilter2000Hz.delay) else {
            throw Error.invalidSampleCount
        }
        return try frameType(fromToneMagnitudes: tones, sessionIdentifier: sessionIdentifier)
    }

    /// Hard-decision symbols for the ten frame-type symbols.
    public static func symbols(fromToneMagnitudes tones: [Int32]) -> [UInt8] {
        precondition(tones.count == 40)
        return (0 ..< 10).map { ARDOPFSKDemodulator.symbol(from: tones[(4 * $0) ..< (4 * $0 + 4)]) }
    }

    /// Exact frame-type decode: both parity symbols must match and the second
    /// byte must equal the first XORed with `sessionIdentifier`.
    public static func frameType(fromToneMagnitudes tones: [Int32], sessionIdentifier: UInt8) throws -> UInt8 {
        try frameType(fromSymbols: symbols(fromToneMagnitudes: tones), sessionIdentifier: sessionIdentifier)
    }

    static func frameType(fromSymbols symbols: [UInt8], sessionIdentifier: UInt8) throws -> UInt8 {
        let frameType = symbols[0 ..< 4].reduce(UInt8.zero) { ($0 << 2) | $1 }
        let sessionByte = symbols[5 ..< 9].reduce(UInt8.zero) { ($0 << 2) | $1 }
        guard symbols[4] == ARDOPFrameCatalog.typeParity(for: frameType), symbols[9] == symbols[4] else { throw Error.invalidTypeParity }
        guard sessionByte == frameType ^ sessionIdentifier else { throw Error.sessionMismatch }
        return frameType
    }
}
