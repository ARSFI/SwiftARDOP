//
//  ARDOPCoreTests.swift
//  ARDOPCoreTests
//

import Foundation
import Testing
@testable import ARDOPCore
import ARDOP
import ARDOPAudio

@Suite("ARDOPCore")
struct ARDOPCoreTests {

    @Test("Modem runs at 12 kHz, as ARDOP_Win does")
    func modemSampleRate() {
        #expect(ARDOPCore.modemSampleRate == 12_000)
    }

    @Test("Audio conversion maps the 48 kHz device stream to ARDOP's 12 kHz stream")
    func audioSampleRateConversion() throws {
        let input = (0 ..< 481).map(Float.init)
        let downsampler = try ARDOPSampleRateConverter(inputSampleRate: 48_000, outputSampleRate: 12_000)
        #expect(downsampler.convert(input) == stride(from: Float.zero, through: 480, by: 4).map { $0 })

        let upsampler = try ARDOPSampleRateConverter(inputSampleRate: 12_000, outputSampleRate: 48_000)
        #expect(upsampler.convert([0, 1]).count == 5)
        #expect(upsampler.convert([0, 1]).last == 1)
    }

    @Test("Test-vector resources are bundled")
    func vectorsBundled() throws {
        let url = try #require(Bundle.module.url(forResource: "Vectors", withExtension: nil))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Classic frame descriptors match ARDOP 1.0.2.8")
    func classicFrameDescriptors() throws {
        let frame = try #require(ARDOPFrameCatalog.descriptor(for: 0x54))

        #expect(frame.name == "16QAM.500.100.E")
        #expect(frame.carrierCount == 2)
        #expect(frame.modulation == .qam16)
        #expect(frame.baud == 100)
        #expect(frame.dataLength == 128)
        #expect(frame.reedSolomonLength == 64)
        #expect(frame.isDataFrame)
        #expect(ARDOPFrameCatalog.descriptor(for: 0x4E) == nil)
    }

    @Test("Classic ARQ mode ladders and frame filtering match ARDOP 1.0.2.8")
    func classicModeLaddersAndFilters() {
        #expect(ARDOPFrameCatalog.dataModes(for: 2_000, tuningRange: 1) == [0x4C, 0x4A, 0x50, 0x60, 0x70, 0x72, 0x74])
        #expect(ARDOPFrameCatalog.dataModes(for: 2_000, tuningRange: 0) == [0x4C, 0x4A, 0x7C, 0x7A])
        #expect(ARDOPFrameCatalog.shiftUpThresholds(for: 500, tuningRange: 1) == [80, 84, 84, 75, 79, 0])
        #expect(ARDOPFrameCatalog.isValidFrameType(0x54))
        #expect(!ARDOPFrameCatalog.isValidFrameType(0x4E))
        #expect(ARDOPFrameCatalog.isValidISSFrameType(0x31))
        #expect(!ARDOPFrameCatalog.isValidISSFrameType(0x40))
    }

    @Test("Frame timing and parity use ARDOP's classic values")
    func frameTimingAndParity() {
        #expect(ARDOPFrameCatalog.samplesToComplete(for: 0x54) == 47_155)
        #expect(ARDOPFrameCatalog.samplesToComplete(for: 0x24) == 0)
        #expect(ARDOPFrameCatalog.samplesToComplete(for: 0x4E) == nil)
        #expect(ARDOPFrameCatalog.typeParity(for: 0x54) == 0)
        #expect(ARDOPFrameCatalog.typeParity(for: 0xFF) == 1)
    }

    @Test("Reed-Solomon encodes shortened classic ARDOP blocks systematically")
    func reedSolomonEncoding() throws {
        let encoder = try ARDOPReedSolomonEncoder(corrections: 4)
        let payload: [UInt8] = [0x41, 0x52, 0x44, 0x4F, 0x50]
        let codeword = try encoder.encode(payload)

        #expect(encoder.maximumPayloadLength == 247)
        #expect(codeword.prefix(payload.count).elementsEqual(payload))
        #expect(codeword.count == payload.count + 8)
        #expect(codeword.suffix(8) == [0x12, 0x70, 0xA4, 0x5C, 0xC1, 0x5D, 0x15, 0x8B])
    }

    @Test("Reed-Solomon rejects unsupported code geometry")
    func reedSolomonValidation() {
        #expect(throws: ARDOPReedSolomonEncoder.Error.unsupportedCorrectionCount(0)) {
            try ARDOPReedSolomonEncoder(corrections: 0)
        }
    }

    @Test("Reed-Solomon receive decoding accepts clean and repaired blocks")
    func reedSolomonReceiveValidation() throws {
        let encoder = try ARDOPReedSolomonEncoder(corrections: 4)
        let decoder = try ARDOPReedSolomonDecoder(corrections: 4)
        let payload: [UInt8] = [0x41, 0x52, 0x44, 0x4F, 0x50]
        let codeword = try encoder.encode(payload)

        #expect(decoder.decode(codeword) == .valid(payload: payload))
        var damaged = codeword
        damaged[2] ^= 0x01
        #expect(decoder.decode(damaged) == .valid(payload: payload))
    }

    @Test("Reed-Solomon repairs a damaged shortened ARDOP block")
    func reedSolomonCorrection() throws {
        let payload: [UInt8] = [0x41, 0x52, 0x44, 0x4F, 0x50]
        let encoder = try ARDOPReedSolomonEncoder(corrections: 4)
        var damaged = try encoder.encode(payload)
        for index in [0, 2, 5, 8] { damaged[index] ^= 0x5A }
        let decoder = try ARDOPReedSolomonDecoder(corrections: 4)

        #expect(decoder.decode(damaged) == .valid(payload: payload))
    }

    @Test("Reed-Solomon rejects damage beyond its correction budget")
    func reedSolomonUncorrectableDamage() throws {
        let encoder = try ARDOPReedSolomonEncoder(corrections: 4)
        var damaged = try encoder.encode([0x41, 0x52, 0x44, 0x4F, 0x50])
        for index in [0, 1, 2, 3, 4] { damaged[index] ^= 0x5A }
        let decoder = try ARDOPReedSolomonDecoder(corrections: 4)

        #expect(decoder.decode(damaged) == .requiresCorrection)
    }

    @Test("Frame decoder reassembles clean multi-carrier ARDOP frames")
    func frameDecoding() throws {
        let payload = Array(repeating: UInt8(0xA5), count: 130)
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x54, payload: payload, sessionIdentifier: 0x5A)
        let decoded = try ARDOPFrameDecoder.decode(encoded, sessionIdentifier: 0x5A)

        #expect(decoded.frameType == 0x54)
        #expect(decoded.payload == payload)
    }

    @Test("Frame CRC binds payload integrity to its ARDOP frame type")
    func frameCRC() {
        let frame = ARDOPCRC16.appending(to: [3, 0x41, 0x52, 0x44], frameType: 0x54)

        #expect(frame == [3, 0x41, 0x52, 0x44, 0xAC, 0x60])
        #expect(ARDOPCRC16.isValid(frame, frameType: 0x54))
        #expect(!ARDOPCRC16.isValid(frame, frameType: 0x55))
        #expect(!ARDOPCRC16.isValid([3, 0x41, 0x52, 0x45, 0xAC, 0x60], frameType: 0x54))
    }

    @Test("Session IDs normalize callsigns and use ARDOP's CRC-8")
    func sessionIdentifier() {
        #expect(ARDOPCRC8.value(of: Array("K1ABCW1XYZ".utf8)) == 0x5A)
        #expect(ARDOPCRC8.sessionIdentifier(calling: " k1abc ", target: "w1xyz ") == 0x5A)
    }

    @Test("Frame encoder creates per-carrier RS and CRC protected blocks")
    func frameEncoding() throws {
        let frame = try ARDOPFrameEncoder.encode(frameType: 0x54, payload: [0x41, 0x52, 0x44], sessionIdentifier: 0x5A)

        #expect(Array(frame.prefix(2)) == [0x54, 0x0E])
        #expect(frame.count == 2 + (2 * (128 + 3 + 64)))
        #expect(frame[2] == 3)
        #expect(frame[3 ..< 6].elementsEqual([0x41, 0x52, 0x44]))
        #expect(frame[197] == 0) // Second carrier's zero-byte-count block.
    }

    @Test("600 baud FSK splits data into three independent RS blocks")
    func sixHundredBaudFrameEncoding() throws {
        let frame = try ARDOPFrameEncoder.encode(frameType: 0x7A, payload: Array(repeating: 0xA5, count: 401), sessionIdentifier: 0x5A)

        #expect(frame.count == 2 + (3 * (200 + 3 + 50)))
        #expect(frame[2] == 200)
        #expect(frame[255] == 200)
        #expect(frame[508] == 1)
    }

    @Test("4FSK frame identifier has ten alternating-polarity symbols")
    func fskFrameIdentifierModulation() {
        let samples = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0x54, sessionIdentifier: 0x5A)

        #expect(samples.count == 10 * 240)
        #expect(samples[0] == 0)
        #expect(samples[240] == 0)
        #expect(samples[1] == -samples[241])
    }

    @Test("4FSK header demodulation recovers the session-bound frame type")
    func fskFrameIdentifierDemodulation() throws {
        let samples = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0x54, sessionIdentifier: 0x5A)
        #expect(try ARDOPFSKFrameIdentifierDemodulator.decode(samples, sessionIdentifier: 0x5A) == 0x54)
        #expect(throws: ARDOPFSKFrameIdentifierDemodulator.Error.sessionMismatch) {
            try ARDOPFSKFrameIdentifierDemodulator.decode(samples, sessionIdentifier: 0x5B)
        }
    }

    @Test("FSK acquisition finds a session-bound data frame at its sample offset")
    func fskFrameAcquisition() {
        let sessionIdentifier: UInt8 = 0x5A
        let header = ARDOPFSKFrameIdentifierModulator.modulate(frameType: 0x48, sessionIdentifier: sessionIdentifier)
        let leadingNoise = Array(repeating: Int32.zero, count: 37)
        let capture = leadingNoise + header + Array(repeating: Int32.zero, count: 23)

        #expect(
            ARDOPFSKFrameAcquisition.firstDataFrame(in: capture, sessionIdentifier: sessionIdentifier)
                == .init(sampleOffset: 37, frameType: 0x48)
        )
        #expect(ARDOPFSKFrameAcquisition.firstDataFrame(in: capture, sessionIdentifier: 0x5B) == nil)
    }

    @Test("Synchronized 4FSK frame path round-trips a classic 200 Hz frame")
    func fskFrameDemodulation() throws {
        let payload: [UInt8] = [0x41, 0x52, 0x44]
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x48, payload: payload, sessionIdentifier: 0x5A)
        let samples = try #require(ARDOPFSKFrameIdentifierModulator.modulateData(frameType: 0x48, encodedFrame: encoded))
        let decoded = try ARDOPFSKFrameDemodulator.decode(samples, sessionIdentifier: 0x5A)
        #expect(decoded.payload == payload)
    }


    @Test("4FSK data modulation includes the header and all carrier blocks")
    func fskDataModulation() throws {
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x4C, payload: [0x41], sessionIdentifier: 0x5A)
        let samples = try #require(ARDOPFSKFrameIdentifierModulator.modulateData(frameType: 0x4C, encodedFrame: encoded))

        #expect(samples.count == (10 * 240) + (encoded.count - 2) * 4 * 120)
    }

    @Test("200 Hz FSK filter appends the trailer symbol and clips safely")
    func fskTransmitFilter() {
        let output = ARDOPFSKTransmitFilter.filter200Hz(Array(repeating: 40_000, count: 240))
        #expect(output.count == 240 + 120)
        #expect(output.allSatisfy { (-32_700 ... 32_700).contains($0) })
    }

    @Test("200 Hz FSK frame path joins encoding, modulation, and filtering")
    func filtered200HzFramePath() throws {
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x48, payload: [0x41], sessionIdentifier: 0x5A)
        let samples = try #require(ARDOPFSKFrameIdentifierModulator.modulateFiltered200Hz(frameType: 0x48, encodedFrame: encoded))

        #expect(samples.count == (10 * 240) + (encoded.count - 2) * 4 * 240 + 120)
        #expect(ARDOPFSKFrameIdentifierModulator.modulateFiltered200Hz(frameType: 0x4C, encodedFrame: encoded) == nil)
    }

    @Test("500 Hz FSK frame path is filter-ready")
    func filtered500HzFramePath() throws {
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x4C, payload: [0x41], sessionIdentifier: 0x5A)
        let samples = try #require(ARDOPFSKFrameIdentifierModulator.modulateFiltered500Hz(frameType: 0x4C, encodedFrame: encoded))
        #expect(samples.count == (10 * 240) + (encoded.count - 2) * 4 * 120 + 120)
    }

    @Test("Public transmitter prepares a classic filtered ARDOP waveform")
    func publicTransmitter() throws {
        let transmission = try ARDOPTransmitter.prepare(frameType: 0x48, payload: [0x41], sessionIdentifier: 0x5A)
        #expect(transmission.encodedFrame.prefix(2).elementsEqual([0x48, 0x12]))
        #expect(transmission.isFiltered)
        #expect(!transmission.samples.isEmpty)
    }

    @Test("Public modem actor owns session state and transmit preparation")
    func modemFacade() async throws {
        let modem = ARDOPModem()
        #expect(await modem.start() == .disc)
        #expect(await modem.beginConnect() == .connecting)
        #expect(await modem.acceptConnect() == .iss)
        let transmission = try await modem.prepareTransmission(frameType: 0x48, payload: [0x41], sessionIdentifier: 0x5A)
        #expect(!transmission.samples.isEmpty)
        #expect(await modem.disconnect() == .disc)
    }

    @Test("Public receiver decodes a synchronized classic FSK frame")
    func publicReceiver() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x48, payload: [0x41], sessionIdentifier: sessionIdentifier)
        let samples = try #require(
            ARDOPFSKFrameIdentifierModulator.modulateData(
                frameType: 0x48,
                encodedFrame: encoded
            )
        )

        let decoded = try ARDOPReceiver.decodeSynchronizedFSK(samples, sessionIdentifier: sessionIdentifier)
        #expect(decoded == ARDOPDecodedFrame(frameType: 0x48, payload: [0x41]))
    }

    @Test("Public receiver acquires and decodes a complete buffered FSK frame")
    func bufferedPublicReceiver() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x48, payload: [0x41], sessionIdentifier: sessionIdentifier)
        let frame = try #require(ARDOPFSKFrameIdentifierModulator.modulateData(frameType: 0x48, encodedFrame: encoded))
        let capture = Array(repeating: Int32.zero, count: 37) + frame + Array(repeating: Int32.zero, count: 19)

        let decoded = try ARDOPReceiver.decodeFirstFSKFrame(in: capture, sessionIdentifier: sessionIdentifier)
        #expect(decoded == ARDOPDecodedFrame(frameType: 0x48, payload: [0x41]))
    }

    @Test("Synchronized 600 baud FSK frame path round-trips classic data")
    func sixHundredBaudFrameDemodulation() throws {
        let sessionIdentifier: UInt8 = 0x5A
        let payload = Array("SwiftARDOP".utf8)
        let encoded = try ARDOPFrameEncoder.encode(frameType: 0x7A, payload: payload, sessionIdentifier: sessionIdentifier)
        let samples = try #require(ARDOPFSKFrameIdentifierModulator.modulateData(frameType: 0x7A, encodedFrame: encoded))

        let decoded = try ARDOPFSKFrameDemodulator.decode(samples, sessionIdentifier: sessionIdentifier)
        #expect(decoded == ARDOPDecodedFrame(frameType: 0x7A, payload: payload))
    }

    @Test("600 baud FSK uses twenty samples per payload symbol and the 2000 Hz filter")
    func sixHundredBaudModulation() throws {
        let transmission = try ARDOPTransmitter.prepare(frameType: 0x7A, payload: [0x41], sessionIdentifier: 0x5A)
        #expect(transmission.samples.count == (10 * 240) + (transmission.encodedFrame.count - 2) * 4 * 20 + 120)
        #expect(transmission.isFiltered)
    }
}
