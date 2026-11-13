//
//  FrameDecoder.swift
//  ARDOPCore
//
//  Classic ARDOP frame-block decoding. Demodulators supply the encoded bytes.
//

import Foundation

public enum ARDOPFrameDecoder {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidFrameType(UInt8)
        case invalidLength
        case sessionMismatch
        case requiresCorrection(carrier: Int)
        case invalidCRC(carrier: Int)
        case invalidByteCount(carrier: Int)
    }

    /// Decodes an encoded classic ARDOP data frame after symbol demodulation.
    public static func decode(_ encodedFrame: [UInt8], sessionIdentifier: UInt8) throws -> ARDOPDecodedFrame {
        guard encodedFrame.count >= 2 else { throw Error.invalidLength }
        let frameType = encodedFrame[0]
        guard encodedFrame[1] == frameType ^ sessionIdentifier else { throw Error.sessionMismatch }
        guard let descriptor = ARDOPFrameCatalog.descriptor(for: frameType), descriptor.isDataFrame,
              descriptor.dataLength > 0, descriptor.reedSolomonLength > 0 else {
            throw Error.invalidFrameType(frameType)
        }

        let blocks: [(dataLength: Int, parityLength: Int)]
        if descriptor.baud == 600, descriptor.dataLength == 600, descriptor.reedSolomonLength == 150 {
            blocks = Array(repeating: (200, 50), count: 3)
        } else {
            blocks = Array(repeating: (descriptor.dataLength, descriptor.reedSolomonLength), count: descriptor.carrierCount)
        }
        let expectedLength = 2 + blocks.reduce(0) { $0 + $1.dataLength + 3 + $1.parityLength }
        guard encodedFrame.count == expectedLength else { throw Error.invalidLength }

        var offset = 2
        var payload: [UInt8] = []
        for (carrier, block) in blocks.enumerated() {
            let blockLength = block.dataLength + 3 + block.parityLength
            let codeword = Array(encodedFrame[offset ..< offset + blockLength])
            // Upstream CorrectRawDataWithRS accepts a block whose CRC already
            // passes without consulting the RS parity, then tries correction.
            let decodedBlock: [UInt8]
            let uncorrected = Array(codeword.prefix(block.dataLength + 3))
            if ARDOPCRC16.isValid(uncorrected, frameType: frameType) {
                decodedBlock = uncorrected
            } else {
                let decoder = try ARDOPReedSolomonDecoder(corrections: block.parityLength / 2)
                guard case let .valid(corrected) = decoder.decode(codeword) else {
                    throw Error.requiresCorrection(carrier: carrier)
                }
                guard ARDOPCRC16.isValid(corrected, frameType: frameType) else { throw Error.invalidCRC(carrier: carrier) }
                decodedBlock = corrected
            }
            let count = Int(decodedBlock[0])
            guard count <= block.dataLength else { throw Error.invalidByteCount(carrier: carrier) }
            payload.append(contentsOf: decodedBlock[1 ..< 1 + count])
            offset += blockLength
        }
        return ARDOPDecodedFrame(frameType: frameType, payload: payload)
    }
}

public struct ARDOPDecodedFrame: Sendable, Equatable {
    public let frameType: UInt8
    public let payload: [UInt8]
}
