//
//  ControlFrameTests.swift
//  ARDOPCoreTests
//
//  Callsign packing, control-frame encoders and decoders, transmit filters.
//

import Foundation
import Testing
@testable import ARDOPCore
import ARDOP

@Suite("Control frames")
struct ControlFrameTests {

    private func stream(_ samples: [Int32], context: ARDOPFrameReceiver.Context = .init()) -> [ARDOPFrameReceiver.Event] {
        var receiver = ARDOPFrameReceiver()
        var events: [ARDOPFrameReceiver.Event] = []
        let capture = [Int32](repeating: 0, count: 1_200) + samples + [Int32](repeating: 0, count: 6_000)
        var index = 0
        while index < capture.count {
            let end = min(index + 1_200, capture.count)
            events += receiver.process(Array(capture[index ..< end]), context: context)
            index = end
        }
        return events
    }

    @Test("Callsign syntax follows ARDOP_Win's rules")
    func callsignSyntax() {
        #expect(ARDOPCallsign.isValidSyntax("K1ABC"))
        #expect(ARDOPCallsign.isValidSyntax(" k1abc-15 "))
        #expect(ARDOPCallsign.isValidSyntax("K1ABC-A"))
        #expect(!ARDOPCallsign.isValidSyntax("K1"))
        #expect(!ARDOPCallsign.isValidSyntax("K1ABCDEF"))
        #expect(!ARDOPCallsign.isValidSyntax("K1ABC-16"))
        #expect(!ARDOPCallsign.isValidSyntax("K1/ABC"))
    }

    @Test("Callsigns and grid squares pack into six bytes and back")
    func callsignPacking() {
        // "K1ABC  0" by hand: (43,17,33,34) -> 0xAD1862, (35,0,0,16) -> 0x8C0010.
        #expect(ARDOPCallsign.compress("K1ABC") == [0xAD, 0x18, 0x62, 0x8C, 0x00, 0x10])
        for callsign in ["K1ABC", "W1XYZ-5", "VE3ABC-15", "G4XYZ-10", "N0CALL-A", "AB1CDE"] {
            #expect(ARDOPCallsign.decompress(ARDOPCallsign.compress(callsign)) == callsign, Comment(rawValue: callsign))
        }
        #expect(ARDOPCallsign.decompress(ARDOPCallsign.compress("k1abc")) == "K1ABC")
        #expect(ARDOPCallsign.decompressGridSquare(ARDOPCallsign.compressGridSquare("FM19")!) == "FM19")
        #expect(ARDOPCallsign.decompressGridSquare(ARDOPCallsign.compressGridSquare("FM19ab")!) == "FM19AB")
        #expect(ARDOPCallsign.compressGridSquare("FM19ab12x") == nil)
        #expect(ARDOPCallsign.decompress([1, 2, 3]) == "")
    }

    @Test("Control frame encoders produce ARDOP_Win's byte layouts")
    func encoders() throws {
        let conReq = try ARDOPControlFrameEncoder.connectRequest(from: "K1ABC", to: "W1XYZ", bandwidth: .init(hertz: 500, mode: .maximum))
        #expect(conReq.count == 18)
        #expect(Array(conReq.prefix(2)) == [0x32, 0x32 ^ 0xFF])
        #expect(Array(conReq[2 ..< 8]) == ARDOPCallsign.compress("K1ABC"))
        #expect(Array(conReq[8 ..< 14]) == ARDOPCallsign.compress("W1XYZ"))
        #expect(ARDOPConnectBandwidth("2000FORCED")?.frameType == 0x38)
        #expect(ARDOPConnectBandwidth(frameType: 0x37) == .init(hertz: 1_000, mode: .forced))

        #expect(try ARDOPControlFrameEncoder.ping(from: "K1ABC", to: "W1XYZ").first == 0x3E)
        let identification = try ARDOPControlFrameEncoder.identification(callsign: "K1ABC", gridSquare: "FM19")
        #expect(Array(identification.prefix(2)) == [0x30, 0xCF])
        #expect(try ARDOPControlFrameEncoder.identification(callsign: "K1ABC", gridSquare: nil)[8 ..< 14].allSatisfy { $0 == 0 })
        #expect(throws: ARDOPControlFrameEncoder.Error.invalidCallsign("K1")) { try ARDOPControlFrameEncoder.identification(callsign: "K1", gridSquare: nil) }

        #expect(try ARDOPControlFrameEncoder.control(0x23, sessionIdentifier: 0x5A) == [0x23, 0x23 ^ 0x5A])
        #expect(throws: ARDOPControlFrameEncoder.Error.notControlFrame(0x48)) { try ARDOPControlFrameEncoder.control(0x48, sessionIdentifier: 0) }

        #expect(try ARDOPControlFrameEncoder.connectAcknowledgement(0x3A, receivedLeaderMs: 245, sessionIdentifier: 0x5A) == [0x3A, 0x3A ^ 0x5A, 24, 24, 24]) // 24.5 rounds to even
        #expect(try ARDOPControlFrameEncoder.connectAcknowledgement(0x3A, receivedLeaderMs: 3_000, sessionIdentifier: 0x5A)[2] == 0)

        #expect(ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: 5, quality: 85) == [0x3D, 0xC2, 0x7E, 0x7E, 0x7E]) // (15 << 3) + round(5.5) = 120 + 6
        #expect(ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: 30, quality: 100)[2] == 0xFF)

        #expect(ARDOPControlFrameEncoder.dataAcknowledgement(quality: 100, sessionIdentifier: 0x5A) == [0xFF, 0xFF ^ 0x5A])
        #expect(ARDOPControlFrameEncoder.dataAcknowledgement(quality: 95, sessionIdentifier: 0) == [0xE0 + 29, 0xE0 + 29]) // 47.5 rounds to 48
        #expect(ARDOPControlFrameEncoder.dataNegativeAcknowledgement(quality: 20, sessionIdentifier: 0) == [0, 0])
    }

    @Test("ConReq, Ping and ID frames round-trip through the streaming receiver")
    func callsignFramesRoundTrip() throws {
        let conReq = try ARDOPTransmitter.prepare(encodedFrame: try ARDOPControlFrameEncoder.connectRequest(from: "K1ABC-7", to: "W1XYZ", bandwidth: .init(hertz: 2_000, mode: .maximum)), leaderSymbols: 8)
        let events = stream(conReq.samples)
        #expect(events.contains { if case .connectRequest(let bandwidth, "K1ABC-7", "W1XYZ", let quality, let sn) = $0 { return bandwidth.hertz == 2_000 && quality > 90 && sn > 20 } else { return false } }, "\(events)")

        let ping = try ARDOPTransmitter.prepare(encodedFrame: try ARDOPControlFrameEncoder.ping(from: "K1ABC", to: "W1XYZ-15"), leaderSymbols: 8)
        let pingEvents = stream(ping.samples)
        #expect(pingEvents.contains { if case .ping("K1ABC", "W1XYZ-15", _, _) = $0 { return true } else { return false } }, "\(pingEvents)")

        let identification = try ARDOPTransmitter.prepare(encodedFrame: try ARDOPControlFrameEncoder.identification(callsign: "K1ABC", gridSquare: "FM19ab"), leaderSymbols: 8)
        let idEvents = stream(identification.samples)
        #expect(idEvents.contains { if case .identification("K1ABC", "FM19AB", _) = $0 { return true } else { return false } }, "\(idEvents)")
    }

    @Test("ConAck and PingAck round-trip and ConAck is accepted while pending")
    func acknowledgementsRoundTrip() throws {
        let conAck = try ARDOPTransmitter.prepare(encodedFrame: try ARDOPControlFrameEncoder.connectAcknowledgement(0x3A, receivedLeaderMs: 240, sessionIdentifier: 0x5A), leaderSymbols: 8)
        let events = stream(conAck.samples, context: .init(sessionMode: .pending(0x5A)))
        #expect(events.contains { if case .connectAcknowledgement(0x3A, 240, _) = $0 { return true } else { return false } }, "\(events)")

        let pingAck = try ARDOPTransmitter.prepare(encodedFrame: ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: 12, quality: 80), leaderSymbols: 8)
        let ackEvents = stream(pingAck.samples)
        #expect(ackEvents.contains(.pingAcknowledgement(signalToNoise: 12, quality: 80)), "\(ackEvents)")

        let ack = try ARDOPTransmitter.prepare(encodedFrame: ARDOPControlFrameEncoder.dataAcknowledgement(quality: 90, sessionIdentifier: 0x5A), leaderSymbols: 8)
        let dataAckEvents = stream(ack.samples, context: .init(sessionMode: .connected(0x5A), restrictToISSFrames: true))
        #expect(dataAckEvents.contains(.frameDecoded(frameType: 0xE0 + 26, payload: [], quality: 90)), "\(dataAckEvents)")
    }

    @Test("Signal-to-noise estimate tracks a clean 64-symbol body")
    func signalToNoise() {
        let clean = (0 ..< 256).map { Int32($0 % 4 == 0 ? 1_000_000 : 1_000) }
        #expect(ARDOPFSKSignalToNoise.compute(clean) == 12) // 10 log10(999) - 17.8
        #expect(ARDOPFSKSignalToNoise.compute(Array(repeating: 1_000, count: 256)) == -68)
        #expect(ARDOPFSKSignalToNoise.compute(Array(repeating: 1, count: 40)) == nil)
    }

    @Test("Transmit filters append the trailer, keep the band and clip")
    func transmitFilters() {
        let tone = (0 ..< 2_400).map { Int32.vb(20_000 * sin(2 * .pi * 1_500 * Double($0) / 12_000)) }
        for (name, filtered) in [("200", ARDOPFSKTransmitFilter.filter200Hz(tone)), ("500", ARDOPFSKTransmitFilter.filter500Hz(tone)), ("1000", ARDOPFSKTransmitFilter.filter1000Hz(tone)), ("2000", ARDOPFSKTransmitFilter.filter2000Hz(tone))] {
            #expect(filtered.count == tone.count + 120, Comment(rawValue: name))
            let passband = ARDOPGoertzel.power(filtered, pointer: 1_200, count: 240, bin: 30)
            #expect(abs(sqrt(passband) - 20_000) < 2_000, "\(name) passband")
            #expect(filtered.allSatisfy { (-32_700 ... 32_700).contains($0) }, Comment(rawValue: name))
        }
        // 2000 Hz passes 600 and 2400 Hz; 200 Hz does not.
        let wide = (0 ..< 2_400).map { Int32.vb(10_000 * sin(2 * .pi * 2_400 * Double($0) / 12_000)) }
        let through2000 = ARDOPGoertzel.power(ARDOPFSKTransmitFilter.filter2000Hz(wide), pointer: 1_200, count: 240, bin: 48)
        let through200 = ARDOPGoertzel.power(ARDOPFSKTransmitFilter.filter200Hz(wide), pointer: 1_200, count: 240, bin: 48)
        #expect(10 * log10(through200 / through2000) < -30)
    }

    @Test("600 baud blocks that already passed survive a retransmission with different damage")
    func sixHundredBaudBlockAccumulation() throws {
        let payload = (0 ..< 600).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
        let transmission = try ARDOPTransmitter.prepare(frameType: 0x7A, payload: payload, sessionIdentifier: 0x5A, leaderSymbols: 8)
        let dataStart = 8 * 240 + 2_400
        let blockSamples = 253 * 4 * 20
        func damaged(block: Int) -> [Int32] {
            var samples = transmission.samples
            for index in (dataStart + block * blockSamples) ..< (dataStart + (block + 1) * blockSamples) { samples[index] = 0 }
            return samples
        }
        var receiver = ARDOPFrameReceiver()
        let context = ARDOPFrameReceiver.Context(sessionMode: .connected(0x5A))
        var events: [ARDOPFrameReceiver.Event] = []
        let silence = [Int32](repeating: 0, count: 6_000)
        for capture in [silence + damaged(block: 1) + silence, silence + damaged(block: 0) + silence] {
            var index = 0
            while index < capture.count {
                let end = min(index + 1_200, capture.count)
                events += receiver.process(Array(capture[index ..< end]), context: context)
                index = end
            }
        }
        let decoded = events.filter { if case .frameDecoded(0x7A, payload, _) = $0 { return true } else { return false } }
        let failed = events.filter { if case .frameFailed(0x7A, _) = $0 { return true } else { return false } }
        #expect(failed.count == 1, "\(events)")
        #expect(decoded.count == 1, "\(events)")
    }
}
