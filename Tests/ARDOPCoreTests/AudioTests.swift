//
//  AudioTests.swift
//  ARDOPCoreTests
//
//  Hardware-free parts of ARDOPAudio: drive level, ring buffer, resampler.
//

import Foundation
import Testing
@testable import ARDOPAudio
import ARDOPCore

@Suite("Audio")
struct AudioTests {

    @Test("Drive level follows ARDOP_Win's DirectSound volume law")
    func driveLevel() {
        func decibels(_ level: Int) -> Double { 20 * log10(Double(ARDOPAudio.driveGain(level: level))) }
        #expect(abs(decibels(100)) < 0.001)
        #expect(abs(decibels(90) + 5) < 0.001)
        #expect(abs(decibels(50) + 25) < 0.001)
        #expect(abs(decibels(0) + 50) < 0.001)
        #expect(ARDOPAudio.driveGain(level: 120) == 1)
    }

    @Test("Ring buffer wraps, reports availability and refuses to overwrite")
    func ringBuffer() {
        let ring = ARDOPAudioRingBuffer(capacity: 8)
        #expect(ring.write([1, 2, 3, 4, 5]) == 5)
        #expect(ring.readAll() == [1, 2, 3, 4, 5])
        #expect(ring.write([6, 7, 8, 9, 10, 11, 12, 13, 14]) == 8, "full ring stores only its capacity")
        #expect(ring.overflowCount.load(ordering: .relaxed) == 1)
        #expect(ring.availableToRead == 8)
        var out = [Float](repeating: 0, count: 3)
        out.withUnsafeMutableBufferPointer { #expect(ring.read(into: $0.baseAddress!, count: 3) == 3) }
        #expect(out == [6, 7, 8])
        ring.discardAll()
        #expect(ring.availableToRead == 0)
    }

    private func tone(_ hertz: Double, rate: Double, count: Int, start: Int = 0) -> [Float] {
        (0 ..< count).map { Float(0.5 * sin(2 * .pi * hertz * Double(start + $0) / rate)) }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        sqrt(samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count))
    }

    @Test("48 kHz to 12 kHz keeps the ARDOP band, rejects what would alias, and streams seamlessly")
    func downsample() throws {
        let resampler = try ARDOPStreamResampler(inputSampleRate: 48_000, outputSampleRate: 12_000)
        // Feed 1 s of 1500 Hz in irregular blocks, as capture callbacks deliver it.
        let input = tone(1_500, rate: 48_000, count: 48_000)
        var output: [Float] = []
        var index = 0
        for size in [512, 471, 1_024, 300].cycled(until: input.count) {
            let end = min(index + size, input.count)
            output += resampler.process(Array(input[index ..< end]))
            index = end
        }
        #expect(abs(output.count - 12_000) < 64, "\(output.count)")
        let steady = output[2_000 ..< 10_000]
        #expect(abs(rms(steady) - 0.5 / sqrt(2)) < 0.01)
        // The 1500 Hz tone should be the only thing there: correlate against an ideal tone.
        let ints = steady.map { Int32($0 * 32_768) }
        let onTone = ARDOPGoertzel.power(ints, pointer: 0, count: 2_400, bin: 300)   // 1500 Hz at 2400 points
        let offTone = ARDOPGoertzel.power(ints, pointer: 0, count: 2_400, bin: 320)  // 1600 Hz
        #expect(10 * log10(offTone / onTone) < -50)

        // 7 kHz would fold to 5 kHz at 12 kHz and 8 kHz to 4 kHz; both must be filtered out.
        for (hertz, limit) in [(7_000.0, -65.0), (8_000.0, -100.0)] {
            let alias = try ARDOPStreamResampler(inputSampleRate: 48_000, outputSampleRate: 12_000)
            let folded = alias.process(tone(hertz, rate: 48_000, count: 48_000))
            #expect(20 * log10(rms(folded[2_000 ..< 10_000]) / (0.5 / sqrt(2))) < limit, "\(hertz) Hz")
        }
    }

    @Test("12 kHz to 44.1 kHz and back preserves a modem waveform")
    func roundTrip() throws {
        let up = try ARDOPStreamResampler(inputSampleRate: 12_000, outputSampleRate: 44_100)
        let down = try ARDOPStreamResampler(inputSampleRate: 44_100, outputSampleRate: 12_000)
        let original = tone(1_475, rate: 12_000, count: 12_000).enumerated().map { $0.element + Float(0.3 * sin(2 * .pi * 1_525 * Double($0.offset) / 12_000)) }
        let back = down.process(up.process(original))
        #expect(abs(back.count - original.count) < 256, "converter delay is a few ms")
        #expect(abs(rms(back[1_000 ..< 10_000]) - rms(original[1_000 ..< 10_000])) < 0.01)
    }

    @Test("Same-rate resampling is the identity")
    func identity() throws {
        let same = try ARDOPStreamResampler(inputSampleRate: 12_000, outputSampleRate: 12_000)
        #expect(same.process([0.1, 0.2, 0.3]) == [0.1, 0.2, 0.3])
        #expect(throws: ARDOPStreamResampler.Error.invalidSampleRate) { try ARDOPStreamResampler(inputSampleRate: 0, outputSampleRate: 12_000) }
    }

    @Test("A complete transmission is converted in full: nothing is held back at the end", arguments: [44_100.0, 48_000.0])
    func completeBlockKeepsItsEnd(deviceRate: Double) throws {
        let resampler = try ARDOPStreamResampler(inputSampleRate: 12_000, outputSampleRate: deviceRate)
        // A short frame-sized burst that ends with a loud final 40 ms.
        let frame = [Float](repeating: 0.1, count: 4_000) + tone(1_500, rate: 12_000, count: 480)
        for _ in 0 ..< 3 {
            let out = resampler.processComplete(frame)
            let expected = Double(frame.count) * deviceRate / 12_000
            #expect(Double(out.count) >= expected - 2, "\(out.count) of \(expected)")
            // The final 40 ms (the tone) must be present at full level.
            let tailStart = Int(Double(4_000) * deviceRate / 12_000) + 50
            let tail = out[tailStart ..< min(out.count, tailStart + Int(0.03 * deviceRate))]
            #expect(abs(rms(tail) - 0.5 / sqrt(2)) < 0.03, "tail rms \(rms(tail))")
        }
    }

    @Test("System default devices are listed devices with the right direction")
    func defaultDevices() {
        // A Mac always has some default device; CI may not, so only check what exists.
        if let input = ARDOPAudioDevices.defaultInput() {
            #expect(input.hasInput)
            #expect(ARDOPAudioDevices.all().contains(input))
        }
        if let output = ARDOPAudioDevices.defaultOutput() {
            #expect(output.hasOutput)
        }
    }
}

private extension Array where Element == Int {
    /// Repeats the block sizes until they cover `total` samples.
    func cycled(until total: Int) -> [Int] {
        var sizes: [Int] = []
        var sum = 0
        while sum < total {
            for size in self where sum < total { sizes.append(size); sum += size }
        }
        return sizes
    }
}
