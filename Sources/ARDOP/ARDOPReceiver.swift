//
//  ARDOPReceiver.swift
//  ARDOP
//

import ARDOPCore

/// Public receive API for classic 4FSK ARDOP waveforms in complete captures.
///
/// Raw 12 kHz samples are mixed and filtered exactly as ARDOP_Win does before
/// demodulation.  Streaming acquisition (leader search, symbol framing and
/// frame sync on a rolling buffer) is the receive engine's job.
public enum ARDOPReceiver {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedWaveform
    }

    /// Decodes a synchronized classic FSK frame whose identifier starts at sample zero.
    public static func decodeSynchronizedFSK(
        _ samples: [Int32],
        sessionIdentifier: UInt8
    ) throws -> ARDOPDecodedFrame {
        do {
            return try ARDOPFSKFrameDemodulator.decode(samples, sessionIdentifier: sessionIdentifier)
        } catch let error as ARDOPFSKFrameDemodulator.Error {
            switch error {
            case .unsupportedFrameType:
                throw Error.unsupportedWaveform
            case .invalidSampleCount:
                throw error
            }
        }
    }

    /// Finds the first session-bound classic data-frame identifier in a capture.
    public static func firstFSKFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) -> ARDOPFSKFrameAcquisition.Match? {
        ARDOPFSKFrameAcquisition.firstDataFrame(
            in: samples,
            sessionIdentifier: sessionIdentifier,
            sampleStride: sampleStride
        )
    }

    /// Acquires and decodes the first complete classic FSK frame in a capture.
    public static func decodeFirstFSKFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) throws -> ARDOPDecodedFrame? {
        try ARDOPFSKFrameAcquisition.decodeFirstDataFrame(
            in: samples,
            sessionIdentifier: sessionIdentifier,
            sampleStride: sampleStride
        )
    }
}
