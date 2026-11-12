//
//  FSKFrameAcquisition.swift
//  ARDOPCore
//
//  Exhaustive frame-identifier search over a complete capture.  This is a
//  test and file-harness aid: it finds a session-bound classic data frame
//  without a leader.  The live receiver acquires frames through the leader
//  search, symbol framing and frame sync chain instead.
//

import Foundation

public enum ARDOPFSKFrameAcquisition {
    public struct Match: Sendable, Equatable {
        /// Offset of the first frame-ID sample in the raw capture.
        public let sampleOffset: Int
        public let frameType: UInt8

        public init(sampleOffset: Int, frameType: UInt8) {
            self.sampleOffset = sampleOffset
            self.frameType = frameType
        }
    }

    /// Returns the first valid data-frame identifier in a raw capture.
    ///
    /// `sampleStride` may be increased once a symbol phase is known; one is
    /// appropriate while acquiring it.
    public static func firstDataFrame(in samples: [Int32], sessionIdentifier: UInt8, sampleStride: Int = 1) -> Match? {
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(samples)
        return bestMatch(inMixed: mixed, sessionIdentifier: sessionIdentifier, sampleStride: sampleStride)?.match
    }

    /// Finds and demodulates the first complete data frame in a raw capture.
    /// Returns `nil` when no identifier is found or the frame runs past the end.
    public static func decodeFirstDataFrame(in samples: [Int32], sessionIdentifier: UInt8, sampleStride: Int = 1) throws -> ARDOPDecodedFrame? {
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(samples)
        guard let best = bestMatch(inMixed: mixed, sessionIdentifier: sessionIdentifier, sampleStride: sampleStride) else { return nil }
        var demodulator = ARDOPFSKDemodulator()
        do {
            return try ARDOPFSKFrameDemodulator.decode(mixed: mixed, pointer: best.mixedOffset, frameType: best.match.frameType, sessionIdentifier: sessionIdentifier, demodulator: &demodulator)
        } catch ARDOPFSKFrameDemodulator.Error.invalidSampleCount {
            return nil
        }
    }

    private static func bestMatch(inMixed mixed: [Int32], sessionIdentifier: UInt8, sampleStride: Int) -> (match: Match, mixedOffset: Int)? {
        precondition(sampleStride > 0)
        let delay = ARDOPMixFilter2000Hz.delay
        let identifierLength = 10 * ARDOPFSKFrameIdentifierModulator.symbolSampleCount
        guard mixed.count - delay >= identifierLength else { return nil }

        var best: (match: Match, mixedOffset: Int, score: Int64)?
        for offset in stride(from: delay, through: mixed.count - identifierLength, by: sampleStride) {
            // First byte and its parity symbol are enough to reject most offsets cheaply.
            guard let (frameType, score) = candidate(inMixed: mixed, offset: offset, sessionIdentifier: sessionIdentifier),
                  ARDOPFrameCatalog.isDataFrame(frameType) else { continue }
            if score > (best?.score ?? 0) {
                best = (Match(sampleOffset: offset - delay, frameType: frameType), offset, score)
            }
        }
        return best.map { ($0.match, $0.mixedOffset) }
    }

    /// Exact decode at one offset; the score is the summed power of the chosen tones,
    /// which peaks at the true symbol boundary.
    private static func candidate(inMixed mixed: [Int32], offset: Int, sessionIdentifier: UInt8) -> (UInt8, Int64)? {
        var symbols: [UInt8] = []
        var score: Int64 = 0
        var pointer = offset
        for symbolIndex in 0 ..< 10 {
            var tones = [Int32](repeating: 0, count: 4)
            for tone in 0 ..< 4 {
                tones[tone] = .vb(ARDOPGoertzel.power(mixed, pointer: pointer, count: 240, bin: Double(1_575 - 50 * tone) / 50))
            }
            let symbol = ARDOPFSKDemodulator.symbol(from: tones[...])
            symbols.append(symbol)
            score += Int64(tones[Int(symbol)])
            pointer += 240
            if symbolIndex == 4 {
                let frameType = symbols[0 ..< 4].reduce(UInt8.zero) { ($0 << 2) | $1 }
                guard symbols[4] == ARDOPFrameCatalog.typeParity(for: frameType) else { return nil }
            }
        }
        guard let frameType = try? ARDOPFSKFrameIdentifierDemodulator.frameType(fromSymbols: symbols, sessionIdentifier: sessionIdentifier) else { return nil }
        return (frameType, score)
    }
}
