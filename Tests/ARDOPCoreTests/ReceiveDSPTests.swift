//
//  ReceiveDSPTests.swift
//  ARDOPCoreTests
//
//  Receive-side DSP primitives ported from DemodulateDecode12K.vb (1.0.2.9):
//  Goertzel, NCO mixer, 2000 Hz and 75 Hz filters, symbol demodulation.
//

import Foundation
import Testing
@testable import ARDOPCore

@Suite("Receive DSP")
struct ReceiveDSPTests {

    private func tone(frequency: Double, amplitude: Double, count: Int, phase: Double = 0) -> [Int32] {
        (0 ..< count).map { .vb(amplitude * cos(2 * .pi * frequency * Double($0) / 12_000 + phase)) }
    }

    private func decibels(_ power: Double, relativeTo reference: Double) -> Double {
        10 * log10(power / reference)
    }

    @Test("Goertzel returns tone amplitude on-bin, orthogonal tones vanish, phase is coherent across symbols")
    func goertzelBasics() {
        let samples = tone(frequency: 1_500, amplitude: 10_000, count: 2_400, phase: 0.7)
        let onBin = ARDOPGoertzel.evaluate(samples, pointer: 0, count: 240, bin: 30)
        #expect(abs(sqrt(onBin.magnitudeSquared) - 10_000) < 1)
        // 1525 Hz is bin 30.5: still strong but below the on-bin value.
        let halfBin = ARDOPGoertzel.power(samples, pointer: 0, count: 240, bin: 30.5)
        #expect(halfBin < onBin.magnitudeSquared && halfBin > 0.3 * onBin.magnitudeSquared)
        // 1550 Hz is bin 31: orthogonal over one 240-sample symbol.
        #expect(ARDOPGoertzel.power(samples, pointer: 0, count: 240, bin: 31) < 1)
        // Consecutive 50-baud symbols of a 1500 Hz carrier show no phase step,
        // which is what frame sync relies on.
        let next = ARDOPGoertzel.evaluate(samples, pointer: 240, count: 240, bin: 30)
        #expect(abs(onBin.phase - next.phase) < 1e-9)
        // Out-of-range requests return zero rather than trapping.
        #expect(ARDOPGoertzel.evaluate(samples, pointer: 2_300, count: 240, bin: 30) == .zero)
        #expect(ARDOPGoertzel.evaluate(samples, pointer: -1, count: 240, bin: 30) == .zero)
    }

    @Test("Windowed Goertzel applies ARDOP's Hamming and Hanning windows")
    func goertzelWindows() {
        let samples = tone(frequency: 1_500, amplitude: 10_000, count: 1_200)
        // The window's mean sets the on-bin gain: 0.54 for Hamming, 0.5 for Hanning.
        let hamming = sqrt(ARDOPGoertzel.power(samples, pointer: 0, count: 1_200, bin: 150, window: .hamming))
        let hanning = sqrt(ARDOPGoertzel.power(samples, pointer: 0, count: 1_200, bin: 150, window: .hanning))
        #expect(abs(hamming / 10_000 - 0.54) < 0.01)
        #expect(abs(hanning / 10_000 - 0.5) < 0.01)
        // Windowing widens the main lobe, so an adjacent 10 Hz bin is no longer zero.
        #expect(ARDOPGoertzel.power(samples, pointer: 0, count: 1_200, bin: 151, window: .hamming) > 1_000)
        #expect(ARDOPGoertzel.power(samples, pointer: 0, count: 1_200, bin: 151) < 1)
    }

    @Test("NCO mixer re-centres on 1500 Hz with the sideband reversed and follows the tuning offset")
    func mixerReversesSideband() {
        // A tone sent 100 Hz above centre lands 100 Hz below it after mixing.
        var frontEnd = ARDOPReceiveFrontEnd()
        let mixed = frontEnd.process(tone(frequency: 1_600, amplitude: 10_000, count: 4_800)[...])
        let low = ARDOPGoertzel.power(mixed, pointer: 2_400, count: 240, bin: 28)   // 1400 Hz
        let high = ARDOPGoertzel.power(mixed, pointer: 2_400, count: 240, bin: 32)  // 1600 Hz
        #expect(decibels(high, relativeTo: low) < -40)

        // A station 50 Hz high is pulled back onto 1500 Hz by the offset.
        var tuned = ARDOPReceiveFrontEnd()
        let corrected = tuned.process(tone(frequency: 1_550, amplitude: 10_000, count: 4_800)[...], offsetHz: 50)
        let centre = ARDOPGoertzel.power(corrected, pointer: 2_400, count: 240, bin: 30)
        let off = ARDOPGoertzel.power(corrected, pointer: 2_400, count: 240, bin: 29)
        #expect(decibels(off, relativeTo: centre) < -40)
    }

    @Test("2000 Hz mix filter passes the band, rejects the mixer image, and carries state across blocks")
    func mixFilter() {
        // Mixing halves amplitude; the filter has unity passband gain.
        var frontEnd = ARDOPReceiveFrontEnd()
        let mixed = frontEnd.process(tone(frequency: 1_500, amplitude: 10_000, count: 4_800)[...])
        let passband = ARDOPGoertzel.power(mixed, pointer: 2_400, count: 240, bin: 30)
        #expect(abs(sqrt(passband) - 5_000) < 250)
        let image = ARDOPGoertzel.power(mixed, pointer: 2_400, count: 240, bin: 90) // 4500 Hz
        #expect(decibels(image, relativeTo: passband) < -40)

        // Band edges: 600 Hz and 2400 Hz (used by 600 baud) pass; 3000 Hz does not.
        for (frequency, limit) in [(600.0, -3.0), (2_400.0, -3.0), (3_000.0, -25.0)] {
            var edge = ARDOPReceiveFrontEnd()
            let out = edge.process(tone(frequency: 3_000 - frequency, amplitude: 10_000, count: 4_800)[...])
            let power = ARDOPGoertzel.power(out, pointer: 2_400, count: 240, bin: frequency / 50)
            if limit < -10 {
                #expect(decibels(power, relativeTo: passband) < limit, "\(frequency) Hz")
            } else {
                #expect(decibels(power, relativeTo: passband) > limit, "\(frequency) Hz")
            }
        }

        // Block boundaries, including a block shorter than the comb, do not change the output.
        let input = tone(frequency: 1_475, amplitude: 8_000, count: 1_537) + tone(frequency: 1_525, amplitude: 8_000, count: 500)
        var oneShot = ARDOPMixFilter2000Hz()
        let reference = oneShot.filter(input)
        var chunked = ARDOPMixFilter2000Hz()
        var pieced: [Int32] = []
        for range in [0 ..< 500, 500 ..< 537, 537 ..< 1_537, 1_537 ..< 2_037] {
            pieced += chunked.filter(Array(input[range]))
        }
        #expect(pieced == reference)

        // Group delay is half the comb length: an impulse peaks 60 samples later.
        var impulse = ARDOPMixFilter2000Hz()
        let response = impulse.filter([20_000] + Array(repeating: 0, count: 239))
        let peak = response.indices.max { abs(response[$0]) < abs(response[$1]) }
        #expect(peak == ARDOPMixFilter2000Hz.delay)
    }

    @Test("75 Hz leader filter isolates the 1500 Hz carrier")
    func filter75Hz() {
        let carrier = tone(frequency: 1_500, amplitude: 10_000, count: 2_400)
        let filteredCarrier = ARDOPFilter75Hz.filter(carrier, pointer: 0, count: 2_400)
        let passband = ARDOPGoertzel.power(filteredCarrier, pointer: 1_200, count: 240, bin: 30)
        #expect(abs(sqrt(passband) - 10_000) < 1_500)

        let adjacent = tone(frequency: 1_650, amplitude: 10_000, count: 2_400)
        let filteredAdjacent = ARDOPFilter75Hz.filter(adjacent, pointer: 0, count: 2_400)
        let stopband = ARDOPGoertzel.power(filteredAdjacent, pointer: 1_200, count: 240, bin: 33)
        #expect(decibels(stopband, relativeTo: passband) < -20)
    }

    /// Stretches a waveform by `factor` with linear interpolation to mimic a
    /// sample-rate mismatch between stations.
    private func resample(_ samples: [Int32], factor: Double) -> [Int32] {
        let count = Int(Double(samples.count) / factor)
        return (0 ..< count).map { index in
            let position = Double(index) * factor
            let lower = Int(position)
            let upper = min(lower + 1, samples.count - 1)
            let fraction = position - Double(lower)
            return .vb(Double(samples[lower]) * (1 - fraction) + Double(samples[upper]) * fraction)
        }
    }

    @Test("One-carrier 4FSK demodulator recovers 100 baud data and tracks a 1500 ppm clock error")
    func oneCarrierDemodulationWithTracking() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let payload = (0 ..< 64).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x4A, payload: payload, sessionIdentifier: sessionIdentifier)
        let waveform = try #require(ARDOPFSKFrameIdentifierModulator.modulateFiltered500Hz(frameType: 0x4A, encodedFrame: encoded))

        for factor in [1.0, 1.0015, 0.9985] {
            // A real capture has silence after the frame; a stretched clock makes the frame shorter.
            let capture = resample(waveform, factor: factor) + Array(repeating: Int32.zero, count: 480)
            let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(capture)
            let pointer = ARDOPMixFilter2000Hz.delay
            let tones = try #require(ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: pointer))
            #expect(try ARDOPFSKFrameIdentifierDemodulator.frameType(fromToneMagnitudes: tones, sessionIdentifier: sessionIdentifier) == 0x4A)

            var demodulator = ARDOPFSKDemodulator()
            let result = demodulator.demodulateOneCarrier(mixed, pointer: pointer + 2_400, baud: 100, centreFrequency: 1_500, symbolCount: (64 + 16 + 3) * 4)
            let output = try #require(result)
            #expect(output.data == Array(encoded.dropFirst(2)), "clock factor \(factor)")
            #expect(ARDOPFSKDemodulator.decodeFromTones(output.toneMagnitudes) == output.data)
        }
    }

    @Test("Decode distance is small for the sent frame type and large for others")
    func decodeDistance() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let header = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0x4A, sessionIdentifier: sessionIdentifier)
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(header)
        let tones = try #require(ARDOPFSKDemodulator.frameTypeToneMagnitudes(mixed, pointer: ARDOPMixFilter2000Hz.delay))

        #expect(ARDOPFSKDemodulator.decodeDistance(tonePointer: 0, toneMagnitudes: tones, frameType: 0x4A, identifier: 0) < 0.1)
        #expect(ARDOPFSKDemodulator.decodeDistance(tonePointer: 20, toneMagnitudes: tones, frameType: 0x4A, identifier: sessionIdentifier) < 0.1)
        #expect(ARDOPFSKDemodulator.decodeDistance(tonePointer: 20, toneMagnitudes: tones, frameType: 0x4A, identifier: 0xFF) > 0.3)
        #expect(ARDOPFSKDemodulator.decodeDistance(tonePointer: 0, toneMagnitudes: tones, frameType: 0x48, identifier: 0) > 0.3)
    }

    @Test("600 baud demodulator recovers all three blocks through the 2000 Hz filter")
    func sixHundredBaudDemodulation() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let payload = (0 ..< 600).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x7A, payload: payload, sessionIdentifier: sessionIdentifier)
        let waveform = try #require(ARDOPFSKFrameIdentifierModulator.modulateData(frameType: 0x7A, encodedFrame: encoded))
        let mixed = ARDOPReceiveFrontEnd.mixedAndFiltered(waveform)

        var demodulator = ARDOPFSKDemodulator()
        let result = demodulator.demodulateOneCarrier600Baud(mixed, pointer: ARDOPMixFilter2000Hz.delay + 2_400, baud: 600, centreFrequency: 1_500, symbolCount: 3 * 253 * 4)
        let output = try #require(result)
        #expect(output.data == Array(encoded.dropFirst(2)))
    }
}
