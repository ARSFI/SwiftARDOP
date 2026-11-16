//
//  StreamResampler.swift
//  ARDOPAudio
//
//  Streaming mono sample-rate conversion on AVAudioConverter, which keeps
//  filter state between calls so block boundaries are seamless.  Used off
//  the real-time thread only.
//

import AVFoundation

public final class ARDOPStreamResampler: @unchecked Sendable {
    public enum Error: Swift.Error, Equatable {
        case invalidSampleRate
    }

    public let inputSampleRate: Double
    public let outputSampleRate: Double
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    public init(inputSampleRate: Double, outputSampleRate: Double) throws {
        guard inputSampleRate.isFinite, outputSampleRate.isFinite, inputSampleRate > 0, outputSampleRate > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputSampleRate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputSampleRate, channels: 1, interleaved: false) else {
            throw Error.invalidSampleRate
        }
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        inputFormat = input
        outputFormat = output
        if inputSampleRate == outputSampleRate {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: input, to: output) else { throw Error.invalidSampleRate }
            // Normal/max: linear phase (matters for multi-carrier PSK), about
            // 1 ms of delay down and 4 ms up, and −69 dB at 7 kHz when going
            // 48 → 12 kHz.  Mastering adds 48 ms; minimum phase is not linear.
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal
            self.converter = converter
        }
    }

    /// Converts the next block of a continuous stream.  Output length varies
    /// by a few samples per call while the converter's filter fills; the
    /// converter keeps part of its input in reserve for the next call.
    public func process(_ samples: [Float]) -> [Float] {
        convert(samples, endOfStream: false)
    }

    /// Converts a complete, self-contained block (one transmission) and
    /// flushes everything the converter holds, then resets for the next
    /// block.  Without the flush the converter withholds up to a chunk of
    /// its input, which would clip the end of the frame.
    public func processComplete(_ samples: [Float]) -> [Float] {
        defer { reset() }
        return convert(samples, endOfStream: true)
    }

    private func convert(_ samples: [Float], endOfStream: Bool) -> [Float] {
        guard let converter else { return samples }
        guard !samples.isEmpty, let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let capacity = AVAudioFrameCount(Double(samples.count) * outputSampleRate / inputSampleRate) + 4_096
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return [] }
        nonisolated(unsafe) var supplied = false
        let status = converter.convert(to: output, error: nil) { _, inputStatus in
            if supplied {
                inputStatus.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error else { return [] }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    /// Clears filter state, e.g. between transmissions.
    public func reset() {
        converter?.reset()
    }
}
