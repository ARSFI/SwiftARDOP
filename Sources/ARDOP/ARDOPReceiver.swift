//
//  ARDOPReceiver.swift
//  ARDOP
//

import ARDOPCore

/// Public receive API for synchronized classic 4FSK ARDOP waveforms.
///
/// The caller supplies a frame whose 10-symbol identifier begins at sample zero.
/// Acquisition, leader detection, and receive filtering are intentionally separate
/// work so an audio front end can retain a rolling input buffer.
public enum ARDOPReceiver {
    public enum Error: Swift.Error, Equatable, Sendable {
        case unsupportedWaveform
    }

    /// Decodes a synchronized, unfiltered classic FSK frame at 50, 100, or 600 baud.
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

    /// Finds the first session-bound classic data-frame identifier in modem-rate audio.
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

    /// Acquires and decodes the first complete classic FSK frame in a capture buffer.
    public static func decodeFirstFSKFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) throws -> ARDOPDecodedFrame? {
        guard let match = firstFSKFrame(
            in: samples,
            sessionIdentifier: sessionIdentifier,
            sampleStride: sampleStride
        ), let sampleCount = ARDOPFSKFrameDemodulator.expectedSampleCount(for: match.frameType),
        match.sampleOffset + sampleCount <= samples.count else {
            return nil
        }
        let frameSamples = Array(samples[match.sampleOffset ..< match.sampleOffset + sampleCount])
        return try decodeSynchronizedFSK(frameSamples, sessionIdentifier: sessionIdentifier)
    }
}
