//
//  ControlFrames.swift
//  ARDOPCore
//
//  Classic 4FSK control frames: encoding (ARDOP_Win/EncodeModulate.vb
//  EncodeARQConRequest, EncodePing, Encode4FSKIDFrame, Encode4FSKControl,
//  EncodeConACKwTiming, EncodePingAck, EncodeDATAACK, EncodeDATANAK) and
//  decoding (DemodulateDecode12K.vb DemodDecode4FSKConReq, ...Ping, ...ID,
//  ...ConACK, ...PingACK, Compute4FSKSN) at ARDOP 1.0.2.9 (bc11cb3).
//
//  Encoders return the bytes Mod4FSKData takes: frame type, frame type XOR
//  session ID, then the body.  Decoders read the mixed receive buffer with
//  the pointer at the first body symbol, after the frame type.
//

import Foundation

/// Connection bandwidth and negotiation mode carried by a ConReq frame type.
public struct ARDOPConnectBandwidth: Sendable, Equatable {
    public enum Mode: Sendable { case maximum, forced }
    public let hertz: Int
    public let mode: Mode

    public init(hertz: Int, mode: Mode) {
        self.hertz = hertz
        self.mode = mode
    }

    /// Upstream parses "200MAX", "500FORCED" and so on by prefix.
    public init?(_ text: String) {
        let upper = text.uppercased()
        for (hertz, suffix) in [(200, "M"), (500, "M"), (1_000, "M"), (2_000, "M"), (200, "F"), (500, "F"), (1_000, "F"), (2_000, "F")] where upper.hasPrefix("\(hertz)\(suffix)") {
            self.init(hertz: hertz, mode: suffix == "M" ? .maximum : .forced)
            return
        }
        return nil
    }

    public var frameType: UInt8 {
        let base: UInt8 = mode == .maximum ? 0x31 : 0x35
        switch hertz {
        case 200: return base
        case 500: return base + 1
        case 1_000: return base + 2
        default: return base + 3
        }
    }

    public init?(frameType: UInt8) {
        guard (0x31 ... 0x38).contains(frameType) else { return nil }
        let index = Int(frameType - 0x31)
        self.init(hertz: [200, 500, 1_000, 2_000][index % 4], mode: index < 4 ? .maximum : .forced)
    }
}

public enum ARDOPControlFrameEncoder {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidCallsign(String)
        case invalidGridSquare(String)
        case notControlFrame(UInt8)
    }

    /// Connection requests and pings always use session ID 0xFF.
    public static let unconnectedSessionIdentifier: UInt8 = 0xFF

    /// Upstream `EncodeARQConRequest`: two compressed callsigns protected by RS(16,12).
    public static func connectRequest(from myCallsign: String, to targetCallsign: String, bandwidth: ARDOPConnectBandwidth) throws -> [UInt8] {
        if targetCallsign.trimmingCharacters(in: .whitespaces).uppercased() == "CQ" {
            guard ARDOPCallsign.isValidSyntax(myCallsign) else { throw Error.invalidCallsign(myCallsign) }
        } else {
            // Upstream accepts the pair if either callsign is valid.
            guard ARDOPCallsign.isValidSyntax(myCallsign) || ARDOPCallsign.isValidSyntax(targetCallsign) else {
                throw Error.invalidCallsign(myCallsign + ">" + targetCallsign)
            }
        }
        return try callsignFrame(frameType: bandwidth.frameType, first: ARDOPCallsign.compress(myCallsign), second: ARDOPCallsign.compress(targetCallsign))
    }

    /// Upstream `EncodePing`.
    public static func ping(from myCallsign: String, to targetCallsign: String) throws -> [UInt8] {
        guard ARDOPCallsign.isValidSyntax(myCallsign) || ARDOPCallsign.isValidSyntax(targetCallsign) else {
            throw Error.invalidCallsign(myCallsign + ">" + targetCallsign)
        }
        return try callsignFrame(frameType: 0x3E, first: ARDOPCallsign.compress(myCallsign), second: ARDOPCallsign.compress(targetCallsign))
    }

    /// Upstream `Encode4FSKIDFrame`: callsign plus 4, 6 or 8 character grid square.
    public static func identification(callsign: String, gridSquare: String?) throws -> [UInt8] {
        guard ARDOPCallsign.isValidSyntax(callsign) else { throw Error.invalidCallsign(callsign) }
        var grid = [UInt8](repeating: 0, count: 6)
        if let gridSquare {
            guard let compressed = ARDOPCallsign.compressGridSquare(gridSquare) else { throw Error.invalidGridSquare(gridSquare) }
            grid = compressed
        }
        return try callsignFrame(frameType: 0x30, first: ARDOPCallsign.compress(callsign), second: grid)
    }

    private static func callsignFrame(frameType: UInt8, first: [UInt8], second: [UInt8]) throws -> [UInt8] {
        let encoder = try ARDOPReedSolomonEncoder(corrections: 2)
        return [frameType, frameType ^ unconnectedSessionIdentifier] + (try encoder.encode(first + second))
    }

    /// Upstream `Encode4FSKControl`: BREAK, IDLE, DISC, END, ConRejBusy, ConRejBW.
    public static func control(_ frameType: UInt8, sessionIdentifier: UInt8) throws -> [UInt8] {
        guard ARDOPFrameCatalog.isShortControlFrame(frameType) else { throw Error.notControlFrame(frameType) }
        return [frameType, frameType ^ sessionIdentifier]
    }

    /// Upstream `EncodeConACKwTiming`: the received leader length in 10 ms
    /// units, repeated three times.
    public static func connectAcknowledgement(_ frameType: UInt8, receivedLeaderMs: Int, sessionIdentifier: UInt8) throws -> [UInt8] {
        guard (0x39 ... 0x3C).contains(frameType) else { throw Error.notControlFrame(frameType) }
        var timing = UInt8(min(255, Int((Double(receivedLeaderMs) / 10).rounded(.toNearestOrEven))))
        if receivedLeaderMs > 2_550 || receivedLeaderMs < 0 { timing = 0 }
        return [frameType, frameType ^ sessionIdentifier, timing, timing, timing]
    }

    /// Upstream `EncodePingAck`: S:N (-10…21 dB, 5 bits) and quality (30…100 in 3 bits), repeated three times.
    public static func pingAcknowledgement(signalToNoise: Int, quality: Int) -> [UInt8] {
        var value: UInt8
        if signalToNoise >= 21 {
            value = 0xF8
        } else {
            value = UInt8(truncatingIfNeeded: (signalToNoise + 10) & 0x1F) << 3
        }
        let scaledQuality = max(0, Int((Double(quality - 30) / 10).rounded(.toNearestOrEven)))
        value &+= UInt8(truncatingIfNeeded: scaledQuality & 0x7)
        return [0x3D, 0x3D ^ unconnectedSessionIdentifier, value, value, value]
    }

    /// Upstream `EncodeDATAACK`: quality 38…100 scaled into the low five bits.
    public static func dataAcknowledgement(quality: Int, sessionIdentifier: UInt8) -> [UInt8] {
        let frameType = 0xE0 + UInt8(scaledQuality(quality))
        return [frameType, frameType ^ sessionIdentifier]
    }

    /// Upstream `EncodeDATANAK`.
    public static func dataNegativeAcknowledgement(quality: Int, sessionIdentifier: UInt8) -> [UInt8] {
        let frameType = UInt8(scaledQuality(quality))
        return [frameType, frameType ^ sessionIdentifier]
    }

    private static func scaledQuality(_ quality: Int) -> Int {
        // CInt(intQuality / 2) rounds ties to even.
        max(0, Int(Int32.vb(Double(quality) / 2)) - 19)
    }
}

public enum ARDOPControlFrameDecoder {
    public struct CallsignFrame: Sendable, Equatable {
        public let first: String
        public let second: String
        public let quality: Int
        public let signalToNoise: Int?
    }

    /// Decodes the 16-byte RS(16,12) body shared by ConReq, Ping and ID frames.
    /// Upstream accepts the block when RS decoding succeeds and at least two
    /// of the four re-encoded parity bytes match what was received.
    public static func callsignFrame(_ mixed: [Int32], pointer: Int, demodulator: inout ARDOPFSKDemodulator, measureSignalToNoise: Bool) -> (frame: CallsignFrame?, quality: Int) {
        guard let output = demodulator.demodulateOneCarrier(mixed, pointer: pointer, baud: 50, centreFrequency: 1_500, symbolCount: 16 * 4) else { return (nil, 0) }
        let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
        guard let decoder = try? ARDOPReedSolomonDecoder(corrections: 2), let encoder = try? ARDOPReedSolomonEncoder(corrections: 2),
              case .valid(let data) = decoder.decode(output.data), let check = try? encoder.encode(data) else { return (nil, quality) }
        let matches = (12 ..< 16).filter { check[$0] == output.data[$0] }.count
        guard matches >= 2 else { return (nil, quality) }
        let signalToNoise = measureSignalToNoise ? ARDOPFSKSignalToNoise.compute(output.toneMagnitudes) : nil
        return (CallsignFrame(first: Array(data[0 ..< 6]), second: Array(data[6 ..< 12]), quality: quality, signalToNoise: signalToNoise), quality)
    }

    /// Upstream `DemodDecode4FSKConACK`: timing in ms from a two-of-three vote.
    public static func connectAcknowledgement(_ mixed: [Int32], pointer: Int, demodulator: inout ARDOPFSKDemodulator) -> (receivedLeaderMs: Int?, quality: Int) {
        guard let output = demodulator.demodulateOneCarrier(mixed, pointer: pointer, baud: 50, centreFrequency: 1_500, symbolCount: 3 * 4) else { return (nil, 0) }
        let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
        let bytes = output.data
        if bytes[0] == bytes[1] || bytes[0] == bytes[2] { return (10 * Int(bytes[0]), quality) }
        if bytes[1] == bytes[2] { return (10 * Int(bytes[1]), quality) }
        return (nil, quality)
    }

    /// Upstream `DemodDecode4FSKPingACK`.
    public static func pingAcknowledgement(_ mixed: [Int32], pointer: Int, demodulator: inout ARDOPFSKDemodulator) -> (report: (signalToNoise: Int, quality: Int)?, quality: Int) {
        guard let output = demodulator.demodulateOneCarrier(mixed, pointer: pointer, baud: 50, centreFrequency: 1_500, symbolCount: 3 * 4) else { return (nil, 0) }
        let quality = ARDOP4FSKQuality.measure(output.toneMagnitudes) ?? 0
        let bytes = output.data
        let value: UInt8
        if bytes[0] == bytes[1] || bytes[0] == bytes[2] {
            value = bytes[0]
        } else if bytes[1] == bytes[2] {
            value = bytes[1]
        } else {
            return (nil, quality)
        }
        return ((Int((value & 0xF8) >> 3) - 10, Int(value & 0x7) * 10 + 30), quality)
    }
}

private extension ARDOPControlFrameDecoder.CallsignFrame {
    init(first: [UInt8], second: [UInt8], quality: Int, signalToNoise: Int?) {
        self.init(first: ARDOPCallsign.decompress(first), second: ARDOPCallsign.decompress(second), quality: quality, signalToNoise: signalToNoise)
    }
}

/// Upstream `Compute4FSKSN`: S:N in a 3 kHz bandwidth estimated from the 64
/// symbols of a ConReq or Ping body (dominant tone against the mean of the
/// other three).  `nil` unless exactly 64 symbols are supplied.
public enum ARDOPFSKSignalToNoise {
    public static func compute(_ tones: [Int32]) -> Int? {
        guard tones.count.isMultiple(of: 4), tones.count / 4 == 64 else { return nil }
        var average = 0.0
        for symbol in 0 ..< 64 {
            var dominant: Int64 = 0
            var sum: Int64 = 10 // miniscule value to prevent a divide by zero
            for tone in 0 ..< 4 {
                let value = Int64(tones[4 * symbol + tone])
                if value > dominant { dominant = value }
                sum += value
            }
            let averageOther = (sum - dominant) / 3
            let signal = Double(dominant - averageOther)
            var symbolSN: Double
            if averageOther <= 0 || signal <= 0 {
                symbolSN = -50
            } else {
                symbolSN = 10 * log10(signal / Double(averageOther))
                if !symbolSN.isFinite { symbolSN = -50 }
            }
            average += max(-50, min(50, symbolSN))
        }
        average = average / 64 - 17.8 // 50 Hz bin to 3 kHz: 10 log10(3000 / 50)
        guard average.isFinite else { return -100 }
        return Int(Int32.vb(max(-100, min(50, average))))
    }
}
