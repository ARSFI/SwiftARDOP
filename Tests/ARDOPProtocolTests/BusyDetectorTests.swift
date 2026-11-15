//
//  BusyDetectorTests.swift
//  ARDOPProtocolTests
//

import Foundation
import Testing
@testable import ARDOPProtocol

@Suite("Busy detector")
struct BusyDetectorTests {

    private func noise(_ count: Int, amplitude: Int32, seed: inout UInt64) -> [Int32] {
        (0 ..< count).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(truncatingIfNeeded: Int64(seed >> 33) % Int64(2 * amplitude + 1)) - amplitude
        }
    }

    private func tone(_ count: Int, hertz: Double, amplitude: Double, start: Int) -> [Int32] {
        (0 ..< count).map { Int32(amplitude * sin(2 * .pi * hertz * Double(start + $0) / 12_000)) }
    }

    @Test("Noise alone never trips; an in-band signal trips after three windows, holds, then clears")
    func tripHoldClear() {
        var detector = ARDOPBusyDetector()
        detector.start(now: 0)
        var seed: UInt64 = 3
        var time = 0.0
        var changes: [(TimeInterval, Bool)] = []
        func feed(_ samples: [Int32]) {
            time += 0.1
            if let change = detector.process(samples, bandwidthHz: 500, tuningRange: 100, now: time) { changes.append((time, change)) }
        }
        for _ in 0 ..< 50 { feed(noise(1_200, amplitude: 2_000, seed: &seed)) }
        #expect(changes.isEmpty, "noise tripped: \(changes)")

        // A 1450 Hz carrier 10 dB-ish above the noise for 3 s.
        for block in 0 ..< 30 {
            feed(zip(noise(1_200, amplitude: 2_000, seed: &seed), tone(1_200, hertz: 1_450, amplitude: 8_000, start: block * 1_200)).map { $0 + $1 })
        }
        #expect(changes.first?.1 == true, "\(changes)")
        let tripTime = changes.first?.0 ?? 0
        #expect(tripTime > 5.1 && tripTime < 5.6, "three consecutive windows: \(tripTime)")

        // Quiet again: stays busy for the 5 s hold, then clears.
        for _ in 0 ..< 80 { feed(noise(1_200, amplitude: 2_000, seed: &seed)) }
        #expect(changes.count == 2 && changes[1].1 == false, "\(changes)")
        if changes.count == 2 { #expect(changes[1].0 - 8.0 >= 5, "held for 5 s after the signal ended") }
        #expect(detector.history.lastBusyClear > detector.history.lastBusyTrip)
    }

    @Test("A signal outside the listening band does not trip a 200 Hz detector")
    func outOfBand() {
        var detector = ARDOPBusyDetector()
        detector.start(now: 0)
        var seed: UInt64 = 5
        var tripped = false
        for block in 0 ..< 60 {
            let samples = zip(noise(1_200, amplitude: 2_000, seed: &seed), tone(1_200, hertz: 2_500, amplitude: 8_000, start: block * 1_200)).map { $0 + $1 }
            if detector.process(samples, bandwidthHz: 200, tuningRange: 100, now: Double(block) / 10) == true { tripped = true }
        }
        #expect(!tripped)
    }

    @Test("With BUSYBLOCK on, a call arriving while the channel is busy gets ConRejBusy")
    func busyBlockRejects() {
        var link = TwoStationChannel(a: SimulatedStation(callsign: "K1ABC", seed: 1), b: SimulatedStation(callsign: "W1XYZ", seed: 2))
        link.noiseAmplitude = 500
        link.b.engine.settings.busyBlock = true
        link.interferenceAtB = (0 ... 4, 1_250, 6_000)
        _ = link.run(seconds: 4.5) { _ in false }
        #expect(link.b.hostEvents.contains(.busy(true)), "\(link.b.hostEvents)")
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 3, now: link.time))
        let rejected = link.run(seconds: 15) { $0.a.hostEvents.contains(.rejectedBusy("W1XYZ")) }
        #expect(rejected, "A: \(link.a.hostEvents)\nB: \(link.b.hostEvents)")
        #expect(link.b.hostEvents.contains(.rejectedBusy("K1ABC")))
        #expect(link.b.transmitted == [0x2D])
        #expect(link.b.engine.state == .disc)
    }

    @Test("With BUSYBLOCK on, a call on a quiet channel is accepted")
    func busyBlockAcceptsQuietChannel() {
        var link = TwoStationChannel(a: SimulatedStation(callsign: "K1ABC", seed: 1), b: SimulatedStation(callsign: "W1XYZ", seed: 2))
        link.noiseAmplitude = 500
        link.b.engine.settings.busyBlock = true
        _ = link.run(seconds: 3) { _ in false }
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        let connected = link.run(seconds: 30) { $0.a.engine.isConnected && $0.b.engine.isConnected }
        #expect(connected, "A: \(link.a.hostEvents)\nB: \(link.b.hostEvents)")
    }
}
