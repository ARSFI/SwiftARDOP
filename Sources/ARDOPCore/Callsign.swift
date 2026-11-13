//
//  Callsign.swift
//  ARDOPCore
//
//  Callsign and grid-square syntax checks and the 6-bit packing ARDOP uses
//  in ConReq, Ping and ID frames.  Ported from ARDOP_Win/Globals.vb at
//  1.0.2.9 (bc11cb3): CheckValidCallsignSyntax, CompressCallsign,
//  CompressGridSquare, DeCompressCallsign, DeCompressGridSquare,
//  ASCIIto6Bit, Bit6ToASCII.
//

import Foundation

public enum ARDOPCallsign {
    /// Upstream `CheckValidCallsignSyntax`: 3–7 alphanumerics, optionally
    /// followed by `-0`…`-15` or a single letter SSID.
    public static func isValidSyntax(_ callsign: String) -> Bool {
        let test = callsign.trimmingCharacters(in: .whitespaces).uppercased()
        let valid = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        guard let dash = test.firstIndex(of: "-") else {
            guard (3 ... 7).contains(test.count) else { return false }
            return test.allSatisfy { valid.contains($0) }
        }
        let base = test[..<dash].trimmingCharacters(in: .whitespaces)
        guard (3 ... 7).contains(base.count) else { return false }
        let ssid = test[test.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        if let number = Int(ssid) { return (0 ... 15).contains(number) }
        guard ssid.count == 1 else { return false }
        return "ABCDEFHIJKLMNOPQRSTUVWXYZ".contains(ssid) // upstream omits G
    }

    /// Upstream `CompressCallsign`: 8 characters (7 of call plus one SSID
    /// character) packed into 6 bytes.  `0` marks no SSID; `:;<=>?` carry
    /// SSIDs 10–15.
    public static func compress(_ callsign: String) -> [UInt8] {
        let text: String
        if let dash = callsign.firstIndex(of: "-") {
            let base = callsign[..<dash].uppercased().padding(toLength: 7, withPad: " ", startingAt: 0)
            let ssid = callsign[callsign.index(after: dash)...].trimmingCharacters(in: .whitespaces).uppercased()
            if let number = Int(ssid), number >= 10 {
                text = base + String(Array(":;<=>?")[min(number - 10, 5)])
            } else {
                text = base + ssid
            }
        } else {
            text = callsign.padding(toLength: 7, withPad: " ", startingAt: 0).uppercased() + "0"
        }
        return pack6Bit(Array(text.utf8))
    }

    /// Upstream `CompressGridSquare`: up to 8 characters packed into 6 bytes.
    public static func compressGridSquare(_ gridSquare: String) -> [UInt8]? {
        guard gridSquare.count <= 8 else { return nil }
        return pack6Bit(Array(gridSquare.padding(toLength: 8, withPad: " ", startingAt: 0).uppercased().utf8))
    }

    /// Upstream `DeCompressCallsign`.
    public static func decompress(_ bytes: [UInt8]) -> String {
        guard bytes.count == 6 else { return "" }
        let characters = unpack6Bit(bytes)
        let base = String(decoding: characters[0 ..< 7], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        switch characters[7] {
        case 48: return base
        case 58 ... 63: return base + "-" + String(Int(characters[7]) - 48)
        default: return base + "-" + String(decoding: [characters[7]], as: UTF8.self)
        }
    }

    /// Upstream `DeCompressGridSquare`.
    public static func decompressGridSquare(_ bytes: [UInt8]) -> String {
        guard bytes.count == 6 else { return "" }
        return String(decoding: unpack6Bit(bytes), as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Upstream `ASCIIto6Bit`: two groups of four characters, each character
    /// minus 32, packed big-endian into three bytes per group.
    static func pack6Bit(_ ascii: [UInt8]) -> [UInt8] {
        precondition(ascii.count >= 8)
        var output = [UInt8](repeating: 0, count: 6)
        for group in 0 ..< 2 {
            var sum: Int64 = 0
            for index in 0 ..< 4 { sum = 64 * sum + Int64(ascii[4 * group + index]) - 32 }
            for byte in 0 ..< 3 {
                let shift = Int64(8 * (2 - byte))
                output[3 * group + byte] = UInt8((sum & (255 << shift)) >> shift)
            }
        }
        return output
    }

    /// Upstream `Bit6ToASCII`.
    static func unpack6Bit(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count >= 6)
        var output = [UInt8](repeating: 0, count: 8)
        for group in 0 ..< 2 {
            var sum: Int64 = 0
            for index in 0 ..< 3 { sum = 256 * sum + Int64(bytes[3 * group + index]) }
            for character in 0 ..< 4 {
                let shift = Int64(6 * (3 - character))
                output[4 * group + character] = UInt8(32 + ((sum & (63 << shift)) >> shift))
            }
        }
        return output
    }
}
