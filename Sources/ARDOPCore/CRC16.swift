//
//  CRC16.swift
//  ARDOPCore
//
//  ARDOP frame CRC ported from ARDOP_Win/Globals.vb at 5d8cfeb.
//

import Foundation

/// CRC-16-CCITT framing used by classic ARDOP data frames.
public enum ARDOPCRC16 {
    /// Appends ARDOP's CRC, whose low byte is XORed with the frame type.
    public static func appending(to bytes: [UInt8], frameType: UInt8) -> [UInt8] {
        let register = value(of: bytes)
        return bytes + [UInt8(register >> 8), UInt8(register & 0xFF) ^ frameType]
    }

    /// Validates a data block that ends in ARDOP's two-byte frame CRC.
    public static func isValid(_ bytes: [UInt8], frameType: UInt8) -> Bool {
        guard bytes.count >= 2 else { return false }
        let payloadEnd = bytes.index(bytes.endIndex, offsetBy: -2)
        let register = value(of: bytes[..<payloadEnd])
        return bytes[payloadEnd] == UInt8(register >> 8)
            && bytes[bytes.index(after: payloadEnd)] == (UInt8(register & 0xFF) ^ frameType)
    }

    private static func value<S: Sequence>(of bytes: S) -> UInt16 where S.Element == UInt8 {
        var register: UInt16 = 0xFFFF
        for byte in bytes {
            for bit in stride(from: 7, through: 0, by: -1) {
                let inputBit = (byte & (1 << UInt8(bit))) != 0
                let highBitSet = (register & 0x8000) != 0
                register = (register << 1) | (inputBit ? 1 : 0)
                if highBitSet { register ^= 0x8810 }
            }
        }
        return register
    }
}
