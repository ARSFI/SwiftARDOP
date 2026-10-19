//
//  ARDOPTransmitter.swift
//  ARDOP
//

import ARDOPCore

/// Public classic-ARDOP transmit API for consumers such as MacWinlink.
public enum ARDOPTransmitter {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedFrameType(UInt8)
        case frameEncodingFailed
    }

    /// Creates a complete encoded frame and its current 12 kHz transmit waveform.
    ///
    /// The 200 Hz and 500 Hz one-carrier modes are filtered. Wider classic FSK
    /// modes currently return their unfiltered waveform while their filters are
    /// being ported.
    public static func prepare(
        frameType: UInt8,
        payload: [UInt8],
        sessionIdentifier: UInt8,
        leaderSymbols: Int = 0
    ) throws -> ARDOPTransmission {
        let encodedFrame = try ARDOPFrameEncoder.encode(
            frameType: frameType,
            payload: payload,
            sessionIdentifier: sessionIdentifier
        )
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.modulation == .fsk4 else {
            throw Error.unsupportedFrameType(frameType)
        }

        let samples: [Int32]?
        if descriptor.carrierCount == 1, descriptor.baud == 50 {
            samples = ARDOPFSKFrameIdentifierModulator.modulateFiltered200Hz(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols)
        } else if descriptor.carrierCount == 1, descriptor.baud == 100 {
            samples = ARDOPFSKFrameIdentifierModulator.modulateFiltered500Hz(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols)
        } else {
            samples = ARDOPFSKFrameIdentifierModulator.modulateData(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols)
        }
        guard let samples else { throw Error.frameEncodingFailed }
        return ARDOPTransmission(frameType: frameType, encodedFrame: encodedFrame, samples: samples, isFiltered: descriptor.carrierCount == 1 && descriptor.baud < 600)
    }
}

public struct ARDOPTransmission: Sendable, Equatable {
    public let frameType: UInt8
    public let encodedFrame: [UInt8]
    public let samples: [Int32]
    public let isFiltered: Bool
}
