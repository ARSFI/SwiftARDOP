//
//  PSKTests.swift
//  ARDOPCoreTests
//
//  PSK and 16QAM modulation, demodulation, tuning-offset correction, quality
//  and per-carrier memory ARQ.
//

import Accelerate
import Foundation
import Testing
@testable import ARDOPCore
import ARDOP

@Suite("PSK and QAM")
struct PSKTests {

    private let session: UInt8 = 0x5A

    private func stream(_ samples: [Int32], into receiver: inout ARDOPFrameReceiver, context: ARDOPFrameReceiver.Context) -> [ARDOPFrameReceiver.Event] {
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

    private func stream(_ samples: [Int32]) -> [ARDOPFrameReceiver.Event] {
        var receiver = ARDOPFrameReceiver()
        return stream(samples, into: &receiver, context: .init(sessionMode: .connected(session)))
    }

    private func payload(_ count: Int, seed: Int) -> [UInt8] {
        (0 ..< count).map { UInt8(truncatingIfNeeded: ($0 &* 31 &+ seed &* 7) ^ ($0 >> 3)) }
    }

    private func decodedPayload(_ events: [ARDOPFrameReceiver.Event], frameType: UInt8) -> (payload: [UInt8], quality: Int)? {
        for event in events {
            if case .frameDecoded(frameType, let payload, let quality) = event { return (payload, quality) }
        }
        return nil
    }

    static let dataFrameTypes: [UInt8] = [
        0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47,   // 200 Hz: 4PSK, 4PSK short, 8PSK, 16QAM
        0x50, 0x51, 0x52, 0x53, 0x54, 0x55,               // 500 Hz, 2 carriers
        0x60, 0x61, 0x62, 0x63, 0x64, 0x65,               // 1000 Hz, 4 carriers
        0x70, 0x71, 0x72, 0x73, 0x74, 0x75,               // 2000 Hz, 8 carriers
    ]

    @Test("Every PSK and 16QAM frame type round-trips with full payload", arguments: dataFrameTypes)
    func roundTrip(frameType: UInt8) throws {
        let descriptor = try #require(ARDOPFrameCatalog.descriptor(for: frameType))
        let payload = payload(descriptor.carrierCount * descriptor.dataLength, seed: Int(frameType))
        let transmission = try ARDOPTransmitter.prepare(frameType: frameType, payload: payload, sessionIdentifier: session, leaderSymbols: 8)
        #expect(transmission.samples.count == 8 * 240 + 2_400 + 120 * (1 + ARDOPPSKDemodulator.symbolsPerCarrier(descriptor)) + 1 + 120)
        let events = stream(transmission.samples)
        let result = try #require(decodedPayload(events, frameType: frameType), "\(descriptor.name): \(events)")
        #expect(result.payload == payload, Comment(rawValue: descriptor.name))
        #expect(result.quality >= 85, "\(descriptor.name) quality \(result.quality)")
    }

    @Test("Short payloads and the odd/even pairing survive multi-carrier framing")
    func partialPayload() throws {
        let events = stream(try ARDOPTransmitter.prepare(frameType: 0x71, payload: [0xDE, 0xAD], sessionIdentifier: session, leaderSymbols: 8).samples)
        #expect(decodedPayload(events, frameType: 0x71)?.payload == [0xDE, 0xAD], "\(events)")
    }

    /// Shifts a real signal by `hertz` via the analytic signal.
    private func frequencyShift(_ samples: [Int32], by hertz: Double) -> [Int32] {
        let count = 1 << Int(ceil(log2(Double(samples.count))))
        let forward = try! vDSP.DiscreteFourierTransform(count: count, direction: .forward, transformType: .complexComplex, ofType: Double.self)
        let inverse = try! vDSP.DiscreteFourierTransform(count: count, direction: .inverse, transformType: .complexComplex, ofType: Double.self)
        let real = samples.map(Double.init) + Array(repeating: 0, count: count - samples.count)
        var (spectrumReal, spectrumImaginary) = forward.transform(real: real, imaginary: Array(repeating: 0.0, count: count))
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

    @Test("PSK decodes through a tuning offset using the leader estimate and residual phase correction")
    func tuningOffset() throws {
        let payload = payload(64, seed: 3)
        let frame = try ARDOPTransmitter.prepare(frameType: 0x40, payload: payload, sessionIdentifier: session, leaderSymbols: 8).samples
        for shift in [27.0, -33.0] {
            let events = stream(frequencyShift(frame, by: shift))
            #expect(decodedPayload(events, frameType: 0x40)?.payload == payload, "shift \(shift): \(events)")
        }
    }

    @Test("Residual tuning offset correction removes a constant phase bias")
    func phaseCorrection() {
        var phases: [Int16] = (0 ..< 64).map { Int16(([0, 1_571, 3_142, -1_571][$0 % 4]) + 300) }
        ARDOPPSKDemodulator.correctPhaseForTuningOffset(&phases, modulation: .psk4)
        #expect(phases.allSatisfy { abs(Int($0) - [0, 1_571, 3_142, -1_571][Int(phases.firstIndex(of: $0)! % 4)]) <= 1 || abs(abs(Int($0)) - 3_142) <= 1 })
        #expect(phases[0] == 0 && phases[1] == 1_571)
    }

    @Test("Phase quality is 100 for clean constellations and falls with jitter")
    func quality() {
        let clean: [Int16] = (0 ..< 65).map { Int16([0, 1_571, 3_142, -1_571][$0 % 4]) }
        let magnitudes = [Int16](repeating: 1_000, count: 65)
        #expect(ARDOPPSKQuality.measure(phases: clean, magnitudes: magnitudes, modulation: .psk4) == 100)
        let jittered = clean.map { $0 + 300 }
        #expect(ARDOPPSKQuality.measure(phases: jittered, magnitudes: magnitudes, modulation: .psk4) < 70)
        // 16QAM needs both rings present.
        let twoRings = magnitudes.enumerated().map { $0.offset % 2 == 0 ? Int16(1_000) : Int16(500) }
        #expect(ARDOPPSKQuality.measure(phases: clean, magnitudes: twoRings, modulation: .qam16) == 100)
        #expect(ARDOPPSKQuality.measure(phases: clean, magnitudes: magnitudes, modulation: .qam16) == 0)
    }

    @Test("Carriers that already passed are kept across a retransmission")
    func carrierMemory() throws {
        let payload = payload(128, seed: 9)
        let transmission = try ARDOPTransmitter.prepare(frameType: 0x50, payload: payload, sessionIdentifier: session, leaderSymbols: 8)
        let dataStart = 8 * 240 + 2_400 + 120
        /// Replaces one carrier's energy with noise across the data symbols by
        /// adding a strong tone at that carrier's frequency.
        func jammed(carrierHertz: Double) -> [Int32] {
            var samples = transmission.samples
            for index in dataStart ..< transmission.samples.count - 120 {
                samples[index] = Int32(clamping: Int(samples[index]) + Int(20_000 * sin(2 * .pi * carrierHertz * Double(index) / 12_000 + 1.0)))
            }
            return samples
        }
        var receiver = ARDOPFrameReceiver()
        let context = ARDOPFrameReceiver.Context(sessionMode: .connected(session))
        let first = stream(jammed(carrierHertz: 1_600), into: &receiver, context: context)
        #expect(decodedPayload(first, frameType: 0x50) == nil, "\(first)")
        #expect(receiver.passedCarriers == 0x80, "first attempt should pass the 1400 Hz carrier only")
        let second = stream(jammed(carrierHertz: 1_400), into: &receiver, context: context)
        #expect(decodedPayload(second, frameType: 0x50)?.payload == payload, "\(second)")
    }
}
