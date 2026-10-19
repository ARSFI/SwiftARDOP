//
//  CRC8.swift
//  ARDOPCore
//
//  ARDOP session ID generation ported from ARDOP_Win/Globals.vb at 5d8cfeb.
//

import Foundation

/// The CRC-8 primitive and callsign-derived session ID used by classic ARDOP.
public enum ARDOPCRC8 {
    /// Computes the CRC-8 value using ARDOP's initial register and polynomial.
    public static func value(of bytes: [UInt8]) -> UInt8 {
        var register: UInt8 = 0xFF
        for byte in bytes {
            for bit in stride(from: 7, through: 0, by: -1) {
                let inputBit = (byte & (1 << UInt8(bit))) != 0
                let highBitSet = (register & 0x80) != 0
                register = (register << 1) | (inputBit ? 1 : 0)
                if highBitSet { register ^= 0xC6 }
            }
        }
        return register
    }

    /// Creates the classic ARDOP session identifier from the caller and target callsigns.
    /// A calculated `0xFF` is remapped to `0x00`, as `0xFF` is reserved for FEC mode.
    public static func sessionIdentifier(calling: String, target: String) -> UInt8 {
        let callsigns = calling.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            + target.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let crc = value(of: Array(callsigns.utf8))
        return crc == 0xFF ? 0 : crc
    }
}
