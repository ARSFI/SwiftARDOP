//
//  ARDOPTransmitter.swift
//  ARDOP
//

import ARDOPCore
import ARDOPProtocol

/// Public classic-ARDOP transmit API for consumers such as MacWinlink.
public enum ARDOPTransmitter {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedFrameType(UInt8)
        case frameEncodingFailed
    }

    /// Encodes a data frame and produces its transmit waveform.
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
        return try prepare(encodedFrame: encodedFrame, leaderSymbols: leaderSymbols)
    }

    /// Produces the transmit waveform for an already encoded 4FSK frame: a
    /// data frame from `ARDOPFrameEncoder` or a control frame from
    /// `ARDOPControlFrameEncoder`.  Upstream `Mod4FSKData` / `Mod4FSK600BdData`
    /// followed by the transmit filter for the frame's bandwidth.
    public static func prepare(encodedFrame: [UInt8], leaderSymbols: Int = 0, trailerLengthMs: Int = ARDOPFSKTransmitFilter.defaultTrailerLengthMs) throws -> ARDOPTransmission {
        guard let frameType = encodedFrame.first,
              let descriptor = ARDOPFrameCatalog.descriptor(for: frameType) else {
            throw Error.unsupportedFrameType(encodedFrame.first ?? 0)
        }
        if descriptor.modulation != .fsk4 {
            // Upstream ModPSK / ModQAM, including the bandwidth's transmit filter.
            let samples = try ARDOPPSKModulator.modulate(encodedFrame: encodedFrame, leaderSymbols: leaderSymbols, trailerLengthMs: trailerLengthMs)
            return ARDOPTransmission(frameType: frameType, encodedFrame: encodedFrame, samples: samples, isFiltered: true)
        }
        guard descriptor.carrierCount == 1 else { throw Error.unsupportedFrameType(frameType) }
        guard let raw = ARDOPFSKFrameIdentifierModulator.modulateData(frameType: frameType, encodedFrame: encodedFrame, leaderSymbols: leaderSymbols) else {
            throw Error.frameEncodingFailed
        }
        let samples: [Int32]
        switch descriptor.baud {
        case 50: samples = ARDOPFSKTransmitFilter.filter200Hz(raw, trailerLengthMs: trailerLengthMs)
        case 100: samples = ARDOPFSKTransmitFilter.filter500Hz(raw, trailerLengthMs: trailerLengthMs)
        default: samples = ARDOPFSKTransmitFilter.filter2000Hz(raw, trailerLengthMs: trailerLengthMs)
        }
        return ARDOPTransmission(frameType: frameType, encodedFrame: encodedFrame, samples: samples, isFiltered: true)
    }
}

extension ARDOPTransmitter {
    /// The 12 kHz waveform for a frame the protocol engine wants on the air.
    public static func waveform(for frame: ARDOPOutgoingFrame, trailerLengthMs: Int = ARDOPFSKTransmitFilter.defaultTrailerLengthMs) throws -> [Int32] {
        if frame.isTwoToneTest { return ARDOPFSKFrameIdentifierModulator.twoToneTest() }
        var samples = try prepare(encodedFrame: frame.encoded, leaderSymbols: frame.leaderSymbols, trailerLengthMs: trailerLengthMs).samples
        if let cw = frame.cwIdentification {
            // Upstream SendID: `ReDim Preserve intSamples(Length + 4800)` (4801 zeros), then the CW.
            samples += [Int32](repeating: 0, count: 4_801)
            samples += ARDOPCWIdentifier.waveform(cw)
        }
        return samples
    }
}

public struct ARDOPTransmission: Sendable, Equatable {
    public let frameType: UInt8
    public let encodedFrame: [UInt8]
    public let samples: [Int32]
    public let isFiltered: Bool
}
