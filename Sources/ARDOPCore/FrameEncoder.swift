//
//  FrameEncoder.swift
//  ARDOPCore
//
//  Classic data-frame construction ported from ARDOP_Win/EncodeModulate.vb at
//  5d8cfeb. Symbol modulation is intentionally a separate step.
//

import Foundation

/// Builds classic ARDOP data-frame byte blocks before 4FSK, PSK, or QAM modulation.
public enum ARDOPFrameEncoder {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidDataFrame(UInt8)
        case emptyPayload
        case payloadTooLong(maximum: Int, actual: Int)
    }

    /// Encodes a frame header plus one shortened RS-protected block for each carrier.
    ///
    /// The header is the frame identifier followed by the identifier XORed with the
    /// ARQ session ID. Each carrier block contains count, padded data, CRC-16, and
    /// Reed–Solomon parity in ARDOP_Win's wire order.
    public static func encode(frameType: UInt8, payload: [UInt8], sessionIdentifier: UInt8) throws -> [UInt8] {
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.isDataFrame,
              descriptor.dataLength > 0, descriptor.reedSolomonLength > 0 else {
            throw Error.invalidDataFrame(frameType)
        }
        guard !payload.isEmpty else { throw Error.emptyPayload }

        let capacity = descriptor.carrierCount * descriptor.dataLength
        guard payload.count <= capacity else {
            throw Error.payloadTooLong(maximum: capacity, actual: payload.count)
        }

        if descriptor.baud == 600, descriptor.dataLength == 600, descriptor.reedSolomonLength == 150 {
            return try encode600Baud(frameType: frameType, payload: payload, sessionIdentifier: sessionIdentifier)
        }

        var encoded = [frameType, frameType ^ sessionIdentifier]
        let encoder = try ARDOPReedSolomonEncoder(corrections: descriptor.reedSolomonLength / 2)
        var payloadIndex = payload.startIndex

        for _ in 0 ..< descriptor.carrierCount {
            let remaining = payload.distance(from: payloadIndex, to: payload.endIndex)
            let blockCount = min(remaining, descriptor.dataLength)
            var block = [UInt8(blockCount)]
            block.append(contentsOf: payload[payloadIndex ..< payload.index(payloadIndex, offsetBy: blockCount)])
            block.append(contentsOf: repeatElement(0, count: descriptor.dataLength - blockCount))
            block = ARDOPCRC16.appending(to: block, frameType: frameType)
            encoded.append(contentsOf: try encoder.encode(block))
            payloadIndex = payload.index(payloadIndex, offsetBy: blockCount)
        }

        return encoded
    }

    /// ARDOP's 600-baud FSK formats carry three independent 200-byte RS blocks.
    private static func encode600Baud(frameType: UInt8, payload: [UInt8], sessionIdentifier: UInt8) throws -> [UInt8] {
        var encoded = [frameType, frameType ^ sessionIdentifier]
        let encoder = try ARDOPReedSolomonEncoder(corrections: 25)
        var payloadIndex = payload.startIndex

        for _ in 0 ..< 3 {
            let remaining = payload.distance(from: payloadIndex, to: payload.endIndex)
            let blockCount = min(remaining, 200)
            var block = [UInt8(blockCount)]
            block.append(contentsOf: payload[payloadIndex ..< payload.index(payloadIndex, offsetBy: blockCount)])
            block.append(contentsOf: repeatElement(0, count: 200 - blockCount))
            block = ARDOPCRC16.appending(to: block, frameType: frameType)
            encoded.append(contentsOf: try encoder.encode(block))
            payloadIndex = payload.index(payloadIndex, offsetBy: blockCount)
        }

        return encoded
    }
}
