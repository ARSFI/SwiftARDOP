//
//  FSKFrameAcquisition.swift
//  ARDOPCore
//

import Foundation

/// Finds classic 4FSK frame identifiers in an already sampled 12 kHz buffer.
///
/// This is the protocol-level acquisition boundary: it validates the ARDOP type
/// parity and session-bound identifier before a frame decoder commits to a data
/// length. Filtering, leader detection, and carrier-frequency tracking remain
/// upstream responsibilities of the live audio receive chain.
public enum ARDOPFSKFrameAcquisition {
    public struct Match: Sendable, Equatable {
        /// Offset of the first frame-ID sample in the searched buffer.
        public let sampleOffset: Int
        public let frameType: UInt8

        public init(sampleOffset: Int, frameType: UInt8) {
            self.sampleOffset = sampleOffset
            self.frameType = frameType
        }
    }

    /// Returns the first valid data-frame identifier in a buffer.
    ///
    /// `sampleStride` may be increased after a synchronizer has established a
    /// symbol phase. A stride of one is appropriate while acquiring that phase.
    public static func firstDataFrame(
        in samples: [Int32],
        sessionIdentifier: UInt8,
        sampleStride: Int = 1
    ) -> Match? {
        precondition(sampleStride > 0)
        let identifierLength = 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard samples.count >= identifierLength else { return nil }

        let finalOffset = samples.count - identifierLength
        var bestMatch: (match: Match, score: Double)?
        for offset in stride(from: 0, through: finalOffset, by: sampleStride) {
            let identifierSamples = Array(samples[offset ..< offset + identifierLength])
            guard let frameType = try? ARDOPFSKFrameIdentifierDemodulator.decode(
                identifierSamples,
                sessionIdentifier: sessionIdentifier
            ), ARDOPFrameCatalog.isDataFrame(frameType) else {
                continue
            }
            let score = identifierScore(identifierSamples, frameType: frameType, sessionIdentifier: sessionIdentifier)
            if score > (bestMatch?.score ?? 0) {
                bestMatch = (Match(sampleOffset: offset, frameType: frameType), score)
            }
        }
        return bestMatch?.match
    }

    /// Scores the exact known 10-symbol identifier at a candidate phase. The
    /// transmitter restarts the oscillator at every symbol boundary, so this
    /// distinguishes the true boundary from an almost-valid shifted header.
    private static func identifierScore(_ samples: [Int32], frameType: UInt8, sessionIdentifier: UInt8) -> Double {
        let bytes = [frameType, frameType ^ sessionIdentifier]
        let samplesPerSymbol = ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        var score = 0.0
        for symbolIndex in 0 ..< 10 {
            let byteIndex = symbolIndex / 5
            let positionInByte = symbolIndex % 5
            let symbol: UInt8
            if positionInByte < 4 {
                symbol = (bytes[byteIndex] >> UInt8(2 * (3 - positionInByte))) & 0x03
            } else {
                symbol = ARDOPFrameCatalog.typeParity(for: frameType)
            }
            let frequency = 1_425.0 + Double(symbol) * 50
            var inPhase = 0.0
            var quadrature = 0.0
            for sampleIndex in 0 ..< samplesPerSymbol {
                let angle = 2 * .pi * frequency * Double(sampleIndex) / Double(ARDOPFSKFrameIdentifierModulator.sampleRate)
                let value = Double(samples[symbolIndex * samplesPerSymbol + sampleIndex])
                inPhase += value * cos(angle)
                quadrature += value * sin(angle)
            }
            score += inPhase * inPhase + quadrature * quadrature
        }
        return score
    }
}
