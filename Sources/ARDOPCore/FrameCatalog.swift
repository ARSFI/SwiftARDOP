//
//  FrameCatalog.swift
//  ARDOPCore
//
//  Classic ARDOP frame definitions ported from ARDOP_Win/FrameInfo.vb at
//  ARDOP 1.0.2.8 (5d8cfeb). Experimental negotiated OFDM and LDPC frames are
//  intentionally excluded until they ship in Winlink Express.
//

import Foundation

public enum ARDOPModulation: String, Sendable, Codable, CaseIterable {
    case fsk4 = "4FSK"
    case psk4 = "4PSK"
    case psk8 = "8PSK"
    case qam16 = "16QAM"
}

public struct ARDOPFrameDescriptor: Sendable, Hashable, Codable {
    public let identifier: UInt8
    public let name: String
    public let isOdd: Bool
    public let carrierCount: Int
    public let modulation: ARDOPModulation
    public let baud: Int
    public let dataLength: Int
    public let reedSolomonLength: Int

    public var isDataFrame: Bool {
        name.hasSuffix(".E") || name.hasSuffix(".O")
    }
}

/// The classic ARDOP frame-type catalogue shared by the encoder, decoder, and ARQ layer.
public enum ARDOPFrameCatalog {
    public static let allDataModeNames = [
        "4FSK.200.50S", "4PSK.200.100S", "4PSK.200.100", "8PSK.200.100", "16QAM.200.100",
        "4FSK.500.100S", "4FSK.500.100", "4PSK.500.100", "8PSK.500.100", "16QAM.500.100",
        "4PSK.1000.100", "8PSK.1000.100", "16QAM.1000.100",
        "4PSK.2000.100", "8PSK.2000.100", "16QAM.2000.100", "4FSK.2000.600S", "4FSK.2000.600"
    ]

    /// Returns the descriptor for a valid, classic ARDOP frame identifier.
    public static func descriptor(for identifier: UInt8) -> ARDOPFrameDescriptor? {
        guard let common = descriptorCommon(for: identifier), let name = name(for: identifier) else { return nil }
        return ARDOPFrameDescriptor(identifier: identifier, name: name, isOdd: identifier & 1 == 1, carrierCount: common.carrierCount, modulation: common.modulation, baud: common.baud, dataLength: common.dataLength, reedSolomonLength: common.reedSolomonLength)
    }

    /// Returns ARDOP's display name for a valid frame type, or `nil` for reserved values.
    public static func name(for identifier: UInt8) -> String? {
        switch identifier {
        case 0x00 ... 0x1F: return "DataNAK"
        case 0x23: return "BREAK"
        case 0x24: return "IDLE"
        case 0x29: return "DISC"
        case 0x2C: return "END"
        case 0x2D: return "ConRejBusy"
        case 0x2E: return "ConRejBW"
        case 0x30: return "IDFrame"
        case 0x31: return "ConReq200M"
        case 0x32: return "ConReq500M"
        case 0x33: return "ConReq1000M"
        case 0x34: return "ConReq2000M"
        case 0x35: return "ConReq200F"
        case 0x36: return "ConReq500F"
        case 0x37: return "ConReq1000F"
        case 0x38: return "ConReq2000F"
        case 0x39: return "ConAck200"
        case 0x3A: return "ConAck500"
        case 0x3B: return "ConAck1000"
        case 0x3C: return "ConAck2000"
        case 0x3D: return "PingAck"
        case 0x3E: return "Ping"
        case 0x40: return "4PSK.200.100.E"
        case 0x41: return "4PSK.200.100.O"
        case 0x42: return "4PSK.200.100S.E"
        case 0x43: return "4PSK.200.100S.O"
        case 0x44: return "8PSK.200.100.E"
        case 0x45: return "8PSK.200.100.O"
        case 0x46: return "16QAM.200.100.E"
        case 0x47: return "16QAM.200.100.O"
        case 0x48: return "4FSK.200.50S.E"
        case 0x49: return "4FSK.200.50S.O"
        case 0x4A: return "4FSK.500.100.E"
        case 0x4B: return "4FSK.500.100.O"
        case 0x4C: return "4FSK.500.100S.E"
        case 0x4D: return "4FSK.500.100S.O"
        case 0x50: return "4PSK.500.100.E"
        case 0x51: return "4PSK.500.100.O"
        case 0x52: return "8PSK.500.100.E"
        case 0x53: return "8PSK.500.100.O"
        case 0x54: return "16QAM.500.100.E"
        case 0x55: return "16QAM.500.100.O"
        case 0x60: return "4PSK.1000.100.E"
        case 0x61: return "4PSK.1000.100.O"
        case 0x62: return "8PSK.1000.100.E"
        case 0x63: return "8PSK.1000.100.O"
        case 0x64: return "16QAM.1000.100.E"
        case 0x65: return "16QAM.1000.100.O"
        case 0x70: return "4PSK.2000.100.E"
        case 0x71: return "4PSK.2000.100.O"
        case 0x72: return "8PSK.2000.100.E"
        case 0x73: return "8PSK.2000.100.O"
        case 0x74: return "16QAM.2000.100.E"
        case 0x75: return "16QAM.2000.100.O"
        case 0x7A: return "4FSK.2000.600.E"
        case 0x7B: return "4FSK.2000.600.O"
        case 0x7C: return "4FSK.2000.600S.E"
        case 0x7D: return "4FSK.2000.600S.O"
        case 0xE0 ... 0xFF: return "DataACK"
        default: return nil
        }
    }

    public static func identifier(named name: String) -> UInt8? {
        validFrameTypes.first { self.name(for: $0) == name }
    }

    public static func isValidFrameType(_ identifier: UInt8) -> Bool { descriptor(for: identifier) != nil }

    /// True for a frame a transmitting station may receive while waiting for an ACK.
    public static func isValidISSFrameType(_ identifier: UInt8) -> Bool {
        switch identifier {
        case 0x00 ... 0x1F, 0x23, 0x29, 0x2C ... 0x2E, 0x31 ... 0x3C, 0xE0 ... 0xFF: return true
        default: return false
        }
    }

    public static func isShortControlFrame(_ identifier: UInt8) -> Bool {
        switch identifier {
        case 0x00 ... 0x1F, 0x23, 0x24, 0x29, 0x2C ... 0x2E, 0xE0 ... 0xFF: return true
        default: return false
        }
    }

    public static func isDataFrame(_ identifier: UInt8) -> Bool { descriptor(for: identifier)?.isDataFrame == true }

    /// Sample count after a frame ID has been detected, including the upstream 5,000 ppm allowance.
    public static func samplesToComplete(for identifier: UInt8) -> Int? {
        func adjusted(_ samples: Int) -> Int { Int((Double(samples) * 1.005).rounded()) }
        switch identifier {
        case 0x00 ... 0x1F, 0x23, 0x24, 0x29, 0x2C ... 0x2E, 0xE0 ... 0xFF: return 0
        case 0x30 ... 0x38, 0x3E: return adjusted((6 + 6 + 4) * 4 * 240)
        case 0x39 ... 0x3D: return adjusted(240 * 3 * 4)
        case 0x40 ... 0x41, 0x50 ... 0x51, 0x60 ... 0x61, 0x70 ... 0x71: return adjusted(120 + (1 + 64 + 2 + 32) * 4 * 120)
        case 0x42 ... 0x43: return adjusted(120 + (1 + 16 + 2 + 8) * 4 * 120)
        case 0x44 ... 0x45, 0x52 ... 0x53, 0x62 ... 0x63, 0x72 ... 0x73: return adjusted(120 + (120 * (8 * (1 + 108 + 2 + 36)) / 3))
        case 0x46 ... 0x47, 0x54 ... 0x55, 0x64 ... 0x65, 0x74 ... 0x75: return adjusted(120 + (1 + 128 + 2 + 64) * 2 * 120)
        case 0x48 ... 0x49: return adjusted(240 * 4 * (1 + 16 + 2 + 4))
        case 0x4A ... 0x4B: return adjusted(120 * 4 * (1 + 64 + 2 + 16))
        case 0x4C ... 0x4D: return adjusted(120 * 4 * (1 + 32 + 2 + 8))
        case 0x7A ... 0x7B: return adjusted(20 * 4 * 3 * (1 + 200 + 2 + 50))
        case 0x7C ... 0x7D: return adjusted(20 * 4 * (1 + 200 + 2 + 50))
        default: return nil
        }
    }

    public static func dataModes(for bandwidth: Int, tuningRange: Int) -> [UInt8]? {
        switch bandwidth {
        case 200: return [0x48, 0x42, 0x40, 0x44, 0x46]
        case 500: return [0x48, 0x42, 0x40, 0x50, 0x52, 0x54]
        case 1_000: return [0x4C, 0x4A, 0x50, 0x60, 0x62, 0x64]
        case 2_000: return tuningRange > 0 ? [0x4C, 0x4A, 0x50, 0x60, 0x70, 0x72, 0x74] : [0x4C, 0x4A, 0x7C, 0x7A]
        default: return nil
        }
    }

    public static func shiftUpThresholds(for bandwidth: Int, tuningRange: Int) -> [UInt8]? {
        switch bandwidth {
        case 200: return [80, 84, 84, 85, 0]
        case 500: return [80, 84, 84, 75, 79, 0]
        case 1_000: return [80, 80, 80, 80, 75, 0]
        case 2_000: return tuningRange > 0 ? [80, 80, 80, 76, 85, 75, 0] : [60, 85, 85, 0]
        default: return nil
        }
    }

    /// Two-bit parity symbol used in the ARDOP frame-type encoding.
    public static func typeParity(for identifier: UInt8) -> UInt8 {
        var parity: UInt8 = 1
        for shift in stride(from: 6, through: 0, by: -2) { parity ^= (identifier >> UInt8(shift)) & 0x03 }
        return parity & 0x03
    }

    public static let validFrameTypes: [UInt8] = (UInt8.min ... UInt8.max).filter(isValidFrameType)
    public static let validISSFrameTypes: [UInt8] = (UInt8.min ... UInt8.max).filter(isValidISSFrameType)

    private static func descriptorCommon(for identifier: UInt8) -> (carrierCount: Int, modulation: ARDOPModulation, baud: Int, dataLength: Int, reedSolomonLength: Int)? {
        switch identifier {
        case 0x00 ... 0x1F, 0x23, 0x24, 0x29, 0x2C ... 0x2E, 0xE0 ... 0xFF: return (1, .fsk4, 50, 0, 0)
        case 0x30 ... 0x38, 0x3E: return (1, .fsk4, 50, 12, 4)
        case 0x39 ... 0x3D: return (1, .fsk4, 50, 3, 0)
        case 0x40 ... 0x41: return (1, .psk4, 100, 64, 32)
        case 0x42 ... 0x43: return (1, .psk4, 100, 16, 8)
        case 0x44 ... 0x45: return (1, .psk8, 100, 108, 36)
        case 0x46 ... 0x47: return (1, .qam16, 100, 128, 64)
        case 0x48 ... 0x49: return (1, .fsk4, 50, 16, 4)
        case 0x4A ... 0x4B: return (1, .fsk4, 100, 64, 16)
        case 0x4C ... 0x4D: return (1, .fsk4, 100, 32, 8)
        case 0x50 ... 0x51: return (2, .psk4, 100, 64, 32)
        case 0x52 ... 0x53: return (2, .psk8, 100, 108, 36)
        case 0x54 ... 0x55: return (2, .qam16, 100, 128, 64)
        case 0x60 ... 0x61: return (4, .psk4, 100, 64, 32)
        case 0x62 ... 0x63: return (4, .psk8, 100, 108, 36)
        case 0x64 ... 0x65: return (4, .qam16, 100, 128, 64)
        case 0x70 ... 0x71: return (8, .psk4, 100, 64, 32)
        case 0x72 ... 0x73: return (8, .psk8, 100, 108, 36)
        case 0x74 ... 0x75: return (8, .qam16, 100, 128, 64)
        case 0x7A ... 0x7B: return (1, .fsk4, 600, 600, 150)
        case 0x7C ... 0x7D: return (1, .fsk4, 600, 200, 50)
        default: return nil
        }
    }
}
