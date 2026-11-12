//
//  FrameReceiverTests.swift
//  ARDOPCoreTests
//
//  Streaming acquisition: leader search, symbol framing, frame sync,
//  minimal-distance frame typing and whole-frame decode from chunked audio.
//

import Accelerate
import Foundation
import Testing
@testable import ARDOPCore
import ARDOP

@Suite("Frame receiver")
struct FrameReceiverTests {

    private let session: UInt8 = 0x5A

    /// Feeds a capture in 100 ms blocks, as ARDOP_Win's capture callback does.
    private func stream(_ samples: [Int32], context: ARDOPFrameReceiver.Context = .init(), blockSize: Int = 1_200) -> (events: [ARDOPFrameReceiver.Event], receiver: ARDOPFrameReceiver) {
        var receiver = ARDOPFrameReceiver()
        var events: [ARDOPFrameReceiver.Event] = []
        var index = 0
        while index < samples.count {
            let end = min(index + blockSize, samples.count)
            events += receiver.process(Array(samples[index ..< end]), context: context)
            index = end
        }
        return (events, receiver)
    }

    private func silence(_ count: Int) -> [Int32] { Array(repeating: 0, count: count) }

    /// Deterministic white noise with the given peak amplitude.
    private func noise(_ count: Int, amplitude: Int32, seed: UInt64 = 1) -> [Int32] {
        var state = seed
        return (0 ..< count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(truncatingIfNeeded: Int64(state >> 33) % Int64(2 * amplitude + 1)) - amplitude
        }
    }

    /// Shifts every frequency in a real signal by `hertz`, via the analytic
    /// signal, to mimic a mistuned remote station.
    private func frequencyShift(_ samples: [Int32], by hertz: Double) -> [Int32] {
        let count = 1 << Int(ceil(log2(Double(samples.count))))
        let forward = try! vDSP.DiscreteFourierTransform(count: count, direction: .forward, transformType: .complexComplex, ofType: Double.self)
        let inverse = try! vDSP.DiscreteFourierTransform(count: count, direction: .inverse, transformType: .complexComplex, ofType: Double.self)
        let real = samples.map(Double.init) + Array(repeating: 0, count: count - samples.count)
        let imaginary = Array(repeating: 0.0, count: count)
        var (spectrumReal, spectrumImaginary) = forward.transform(real: real, imaginary: imaginary)
        for bin in 0 ..< count {
            let gain: Double = bin == 0 || bin == count / 2 ? 1 : (bin < count / 2 ? 2 : 0)
            spectrumReal[bin] *= gain
            spectrumImaginary[bin] *= gain
        }
        let (analyticReal, analyticImaginary) = inverse.transform(real: spectrumReal, imaginary: spectrumImaginary)
        return (0 ..< samples.count).map { index in
            let angle = 2 * Double.pi * hertz * Double(index) / 12_000
            return .vb((analyticReal[index] * cos(angle) - analyticImaginary[index] * sin(angle)) / Double(count))
        }
    }

    private func transmission(frameType: UInt8, payload: [UInt8], leaderSymbols: Int = 8) throws -> [Int32] {
        try ARDOPTransmitter.prepare(frameType: frameType, payload: payload, sessionIdentifier: session, leaderSymbols: leaderSymbols).samples
    }

    @Test("Streams a 500 Hz 4FSK frame from leader to payload in 100 ms blocks")
    func streamsDataFrame() throws {
        let payload = Array("The quick brown fox jumps over the lazy dog".utf8)
        let capture = silence(3_000) + (try transmission(frameType: 0x4A, payload: payload)) + silence(3_000)
        let (events, receiver) = stream(capture, context: .init(sessionMode: .connected(session)))

        guard case .leaderDetected(let offset, let signalToNoise)? = events.first else {
            Issue.record("expected leader detection, got \(events)")
            return
        }
        #expect(abs(offset) < 2)
        #expect(signalToNoise > 20)
        #expect(events.contains(.frameTypeAcquired(frameType: 0x4A, leaderReceivedMs: 160)) || events.contains { if case .frameTypeAcquired(0x4A, _) = $0 { return true } else { return false } })
        #expect(events.contains { if case .frameDecoded(0x4A, payload, let quality) = $0 { return quality >= 90 } else { return false } }, "\(events)")
        #expect(receiver.state == .searchingForLeader)
    }

    @Test("Decodes with any block size and with the FEC session when unconnected")
    func blockSizesAndUnconnected() throws {
        let payload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let frame = try ARDOPTransmitter.prepare(frameType: 0x48, payload: payload, sessionIdentifier: 0x3F, leaderSymbols: 12).samples
        let capture = silence(500) + frame + silence(2_000)
        for blockSize in [480, 1_200, 4_096] {
            let (events, _) = stream(capture, context: .init(), blockSize: blockSize)
            #expect(events.contains { if case .frameDecoded(0x48, payload, _) = $0 { return true } else { return false } }, "block \(blockSize): \(events)")
        }
    }

    @Test("Measures and corrects a remote tuning offset either side of nominal")
    func tuningOffset() throws {
        let payload = Array(repeating: UInt8(0xA5), count: 32)
        let frame = try transmission(frameType: 0x4C, payload: payload)
        for shift in [43.0, -37.0] {
            let capture = silence(2_400) + frequencyShift(frame, by: shift) + silence(2_400)
            let (events, _) = stream(capture, context: .init(sessionMode: .connected(session)))
            guard case .leaderDetected(let offset, _)? = events.first else {
                Issue.record("shift \(shift): expected leader detection, got \(events)")
                continue
            }
            #expect(abs(offset - shift) < 3, "shift \(shift) measured \(offset)")
            #expect(events.contains { if case .frameDecoded(0x4C, payload, _) = $0 { return true } else { return false } }, "shift \(shift): \(events)")
        }
    }

    @Test("Short control frames are reported from their frame type alone")
    func shortControlFrame() {
        let header = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0x24, sessionIdentifier: session, leaderSymbols: 8)
        let capture = silence(1_200) + header + silence(2_400)
        let (events, _) = stream(capture, context: .init(sessionMode: .connected(session)))
        #expect(events.contains { if case .frameTypeAcquired(0x24, _) = $0 { return true } else { return false } }, "\(events)")
        #expect(events.contains { if case .frameDecoded(0x24, [], let quality) = $0 { return quality > 80 } else { return false } }, "\(events)")

        // A DataACK carries its quality in the low five bits.
        let ack = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0xF0, sessionIdentifier: session, leaderSymbols: 8)
        let (ackEvents, _) = stream(silence(1_200) + ack + silence(2_400), context: .init(sessionMode: .connected(session), restrictToISSFrames: true))
        #expect(ackEvents.contains(.frameDecoded(frameType: 0xF0, payload: [], quality: 38 + 2 * 16)), "\(ackEvents)")
    }

    @Test("Noise and silence produce no events and do not grow the buffer")
    func rejectsNoise() {
        var receiver = ARDOPFrameReceiver()
        var events: [ARDOPFrameReceiver.Event] = []
        for block in 0 ..< 60 {
            events += receiver.process(noise(1_200, amplitude: 3_000, seed: UInt64(block + 7)))
        }
        events += receiver.process(silence(12_000))
        #expect(events.isEmpty, "\(events)")
        #expect(receiver.bufferedSampleCount < 2_400)
        #expect(receiver.state == .searchingForLeader)
    }

    @Test("Frame survives additive noise")
    func noisyFrame() throws {
        let payload = Array("73 de SwiftARDOP".utf8)
        let frame = try transmission(frameType: 0x4A, payload: payload)
        let noisy = zip(frame, noise(frame.count, amplitude: 4_000)).map { $0 + $1 }
        let capture = noise(2_400, amplitude: 4_000, seed: 3) + noisy + noise(2_400, amplitude: 4_000, seed: 5)
        let (events, _) = stream(capture, context: .init(sessionMode: .connected(session)))
        #expect(events.contains { if case .frameDecoded(0x4A, payload, _) = $0 { return true } else { return false } }, "\(events)")
    }

    @Test("Minimal-distance frame typing follows the session rules")
    func minimalDistance() throws {
        func tones(_ frameType: UInt8, session: UInt8) throws -> [Int32] {
            let header = ARDOPFSKFrameIdentifierModulator.modulate(frameType: frameType, sessionIdentifier: session)
            let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(header)
            return try #require(ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: ARDOPMixFilter2000Hz.delay))
        }
        // Connected with the right session: accepted and refreshes tuning.
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x4A, session: 0x5A), context: .init(sessionMode: .connected(0x5A)))
                == .init(frameType: 0x4A, refreshesTuning: true))
        // Connected with another session: a data frame still decodes from the first copy (non-matching path).
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x4A, session: 0x5A), context: .init(sessionMode: .connected(0x11)))?.frameType == 0x4A)
        // But a critical DISC from another session is refused when connected...
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x29, session: 0x5A), context: .init(sessionMode: .connected(0x11))) == nil)
        // ...and accepted when disconnected if it belongs to the previous session.
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x29, session: 0x5A), context: .init(lastARQSessionIdentifier: 0x5A))?.frameType == 0x29)
        // In ISS only ISS-valid frames are candidates, so a data frame cannot win.
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x4A, session: 0x5A), context: .init(sessionMode: .connected(0x5A), restrictToISSFrames: true))?.frameType != 0x4A)
        // Pending: a repeated ConReq carries the FEC session.
        #expect(ARDOPFrameTypeDecoder.frameType(fromToneMagnitudes: try tones(0x32, session: 0xFF), context: .init(sessionMode: .pending(0x5A)))?.frameType == 0x32)
    }

    @Test("4FSK quality peaks at 98 for clean tones and falls as tones blur")
    func quality() {
        // Upstream's radius is capped at 42 of 43, so a perfect frame scores 100 - 2.4 = 98.
        let clean = (0 ..< 40).map { Int32($0 % 4 == 0 ? 1_000_000 : 0) }
        #expect(ARDOP4FSKQuality.measure(clean) == 98)
        let blurred = (0 ..< 40).map { Int32($0 % 4 == 0 ? 1_000_000 : 600_000) }
        #expect(ARDOP4FSKQuality.measure(blurred)! < 60)
        #expect(ARDOP4FSKQuality.measure(Array(repeating: 1, count: 36)) == nil)
    }
}
