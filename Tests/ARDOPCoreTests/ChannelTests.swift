//
//  ChannelTests.swift
//  ARDOPCoreTests
//
//  The test channel (Channel.vb port plus extensions) and weak-signal
//  decode floors measured with it.  The floors sit about 2 dB above the
//  thresholds from Scripts/ardopcf_channel.py (lowest S:N with >= 4/5
//  decodes), so a receiver regression shows up here without flaky tests.
//

import Foundation
import Testing
@testable import ARDOPChannel
import ARDOP
import ARDOPCore

@Suite("Channel simulator")
struct ChannelTests {

    private func tone(_ hertz: Double, count: Int = 24_000, amplitude: Double = 10_000) -> [Double] {
        (0 ..< count).map { amplitude * sin(2 * .pi * hertz * Double($0) / 12_000) }
    }

    /// Goertzel power at `hertz` over the whole buffer.
    private func power(_ samples: [Double], at hertz: Double) -> Double {
        let coefficient = 2 * cos(2 * .pi * hertz / 12_000)
        var s1 = 0.0, s2 = 0.0
        for sample in samples {
            let s0 = sample + coefficient * s1 - s2
            s2 = s1
            s1 = s0
        }
        return s1 * s1 + s2 * s2 - coefficient * s1 * s2
    }

    @Test("Upstream's noise has the signal's RMS before mixing, so S:N is as requested")
    func noiseCalibration() {
        var random = ARDOPChannelRandom(seed: 2)
        let silence = [Double](repeating: 0, count: 120_000)
        let output = ARDOPChannelSimulator.addPinkNoise(silence, signalToNoise: 0, referenceRMS: 10_000, random: &random)
        // At 0 dB the mix is (s + n) / 2, so the noise under the frame is half its generated level.
        let noiseRMS = ARDOPChannelSimulator.rms(Array(output[4_096...])) * 2
        #expect(abs(noiseRMS - 10_000) < 200, "noise RMS \(noiseRMS)")
        #expect(output.count == silence.count + 4_096)
    }

    @Test("Above 30 dB upstream adds nothing; the noise lead-in is not scaled (upstream quirk)")
    func upstreamEdges() {
        var random = ARDOPChannelRandom(seed: 1)
        let signal = tone(1_500)
        #expect(ARDOPChannelSimulator.addPinkNoise(signal, signalToNoise: 31, random: &random) == signal)
        let output = ARDOPChannelSimulator.addPinkNoise(signal, signalToNoise: 0, random: &random)
        let lead = ARDOPChannelSimulator.rms(Array(output[0 ..< 4_096]))
        let underFrame = ARDOPChannelSimulator.rms(Array(output[4_096...]).enumerated().map { $1 - signal[$0] / 2 })
        #expect(lead > 1.7 * underFrame, "lead \(lead) vs under frame \(underFrame)")
    }

    @Test("The noise is band-limited to about 3 kHz")
    func noiseBand() {
        var random = ARDOPChannelRandom(seed: 3)
        let noise = ARDOPChannelSimulator.addPinkNoise([Double](repeating: 0, count: 48_000), signalToNoise: 0, referenceRMS: 10_000, random: &random)
        #expect(power(noise, at: 1_500) > 100 * power(noise, at: 5_000))
    }

    @Test("A frequency offset moves a tone by that many hertz, either way")
    func frequencyShift() {
        for shift in [60.0, -90] {
            let shifted = ARDOPChannelSimulator.frequencyShift(tone(1_500), hertz: shift)
            #expect(power(shifted, at: 1_500 + shift) > 1_000 * power(shifted, at: 1_500 - shift), "shift \(shift)")
        }
    }

    @Test("Clock error stretches the waveform by the given ppm")
    func clockError() {
        let signal = tone(1_500, count: 120_000)
        let fast = ARDOPChannelSimulator.clockError(signal, ppm: 1_000)
        #expect(abs(Double(signal.count - fast.count) - 120) <= 1)
    }

    @Test("Watterson fading keeps mean power and actually fades")
    func fading() {
        var random = ARDOPChannelRandom(seed: 4)
        let signal = tone(1_500, count: 240_000)
        let faded = ARDOPChannelSimulator.fade(signal, profile: .poor, random: &random)
        let ratio = ARDOPChannelSimulator.rms(faded) / ARDOPChannelSimulator.rms(signal)
        #expect(ratio > 0.5 && ratio < 1.5, "RMS ratio \(ratio)")
        // 100 ms envelopes over 20 s of a 1 Hz-spread channel span well over 10 dB.
        let envelopes = stride(from: 0, to: faded.count - 1_200, by: 1_200).map { ARDOPChannelSimulator.rms(Array(faded[$0 ..< $0 + 1_200])) }
        let spread = 20 * log10((envelopes.max() ?? 1) / max(envelopes.min() ?? 1, 1))
        #expect(spread > 10, "fade depth \(spread) dB")
    }

    // MARK: - Decode floors

    private func decodes(_ samples: [Int32], session: UInt8? = nil) -> Bool {
        var context = ARDOPFrameReceiver.Context()
        if let session { context.sessionMode = .connected(session) }
        var receiver = ARDOPFrameReceiver()
        let all = samples + [Int32](repeating: 0, count: 12_000)
        var index = 0
        while index < all.count {
            let end = min(index + 1_200, all.count)
            for event in receiver.process(Array(all[index ..< end]), context: context) {
                if case .frameDecoded = event { return true }
            }
            index = end
        }
        return false
    }

    @Test("Data frames decode 4 of 5 tries at their measured floors", arguments: [
        (UInt8(0x48), 16, -4), (0x4A, 64, -2), (0x7A, 600, 10), (0x40, 64, -2),
        (0x46, 128, 6), (0x52, 216, 8), (0x70, 512, 10), (0x74, 1_024, 18),
    ])
    func dataFloors(frameType: UInt8, length: Int, signalToNoise: Int) throws {
        let payload = (0 ..< length).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        let clean = try ARDOPTransmitter.prepare(frameType: frameType, payload: payload, sessionIdentifier: 0x3F, leaderSymbols: 12).samples
        let good = (1 ... 5).filter { decodes(ARDOPChannelSimulator.apply(clean, signalToNoise: signalToNoise, seed: UInt64($0))) }.count
        #expect(good >= 4, Comment(rawValue: String(format: "0x%02X at %d dB: %d/5", frameType, signalToNoise, good)))
    }

    @Test("ACK and NAK decode at -4 dB, on frequency and with a tuning offset")
    func acknowledgementFloors() throws {
        for encoded in [ARDOPControlFrameEncoder.dataAcknowledgement(quality: 90, sessionIdentifier: 0x5A),
                        ARDOPControlFrameEncoder.dataNegativeAcknowledgement(quality: 50, sessionIdentifier: 0x5A)] {
            let clean = try ARDOPTransmitter.prepare(encodedFrame: encoded, leaderSymbols: 12).samples
            for offset in [0.0, 60, -90] {
                let good = (1 ... 5).filter {
                    decodes(ARDOPChannelSimulator.apply(clean, signalToNoise: -4, offsetHz: offset, seed: UInt64($0)), session: 0x5A)
                }.count
                #expect(good >= 4, Comment(rawValue: String(format: "0x%02X offset %+.0f Hz: %d/5", encoded[0], offset, good)))
            }
        }
    }
}
