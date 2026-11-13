//
//  main.swift
//  ardop-b2b
//
//  Back-to-back interoperability harness.  Reads and writes ARDOP's native
//  12 kHz, 16-bit mono PCM WAV (the format of ardopcf `-T` captures and of
//  ARDOP_Win's EncodeModulate.CreateWaveStream).
//
//    ardop-b2b decode <in.wav> <sessionHex>
//    ardop-b2b stream <in.wav> [sessionHex]
//    ardop-b2b encode <frameTypeHex> <payloadHex> <sessionHex> <leaderSymbols> <out.wav>
//    ardop-b2b control <kind> <args...> <leaderSymbols> <out.wav>
//        kinds: conreq <my> <target> <bw e.g. 500M>; ping <my> <target>; id <call> <grid>;
//               conack <typeHex> <leaderMs> <sessionHex>; pingack <sn> <quality>;
//               ack <quality> <sessionHex>; nak <quality> <sessionHex>; short <typeHex> <sessionHex>
//

import ARDOP
import Foundation

enum HarnessError: Error, CustomStringConvertible {
    case usage
    case invalidHex(String)
    case unsupportedWAV(String)

    var description: String {
        switch self {
        case .usage:
            return """
            usage: ardop-b2b decode <in.wav> <sessionHex>
                   ardop-b2b stream <in.wav> [sessionHex]   (streaming receiver; session => connected)
                   ardop-b2b encode <frameTypeHex> <payloadHex> <sessionHex> <leaderSymbols> <out.wav>
                   ardop-b2b control <kind> <args...> <leaderSymbols> <out.wav>
            """
        case .invalidHex(let text): return "invalid hex: \(text)"
        case .unsupportedWAV(let reason): return "unsupported WAV: \(reason)"
        }
    }
}

// MARK: - WAV

/// Reads a 12 kHz, 16-bit mono PCM WAV, walking chunks rather than assuming a 44-byte header.
func readWAV(_ path: String) throws -> [Int32] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8), data[8 ..< 12] == Data("WAVE".utf8) else {
        throw HarnessError.unsupportedWAV("not RIFF/WAVE")
    }
    var offset = 12
    var formatChecked = false
    while offset + 8 <= data.count {
        let id = String(decoding: data[offset ..< offset + 4], as: UTF8.self)
        let size = u32(offset + 4)
        let body = offset + 8
        if id == "fmt " {
            guard u16(body) == 1, u16(body + 2) == 1, u32(body + 4) == 12_000, u16(body + 14) == 16 else {
                throw HarnessError.unsupportedWAV("need PCM, mono, 12000 Hz, 16-bit")
            }
            formatChecked = true
        } else if id == "data" {
            guard formatChecked else { throw HarnessError.unsupportedWAV("data before fmt") }
            let end = min(body + size, data.count)
            return stride(from: body, to: end - 1, by: 2).map { Int32(Int16(bitPattern: UInt16(u16($0)))) }
        }
        offset = body + size + (size & 1)
    }
    throw HarnessError.unsupportedWAV("no data chunk")
}

func writeWAV(_ samples: [Int32], to path: String) throws {
    var data = Data()
    func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 2))
    data.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(12_000); u32(24_000); u16(2); u16(16)
    data.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
    for sample in samples { u16(UInt16(bitPattern: Int16(clamping: sample))) }
    try data.write(to: URL(fileURLWithPath: path))
}

// MARK: - Hex

func hexString(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

func hexBytes(_ text: String) throws -> [UInt8] {
    let characters = Array(text.utf8)
    guard characters.count.isMultiple(of: 2) else { throw HarnessError.invalidHex(text) }
    return try stride(from: 0, to: characters.count, by: 2).map { index in
        guard let byte = UInt8(String(decoding: characters[index ..< index + 2], as: UTF8.self), radix: 16) else {
            throw HarnessError.invalidHex(text)
        }
        return byte
    }
}

func hexByte(_ text: String) throws -> UInt8 {
    let trimmed = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
    guard let value = UInt8(trimmed, radix: 16) else { throw HarnessError.invalidHex(text) }
    return value
}

// MARK: - Commands

func run(_ arguments: [String]) throws {
    switch (arguments.first, arguments.count) {
    case ("decode", 3):
        let samples = try readWAV(arguments[1])
        let session = try hexByte(arguments[2])
        let start = Date()
        guard let match = ARDOPReceiver.firstFSKFrame(in: samples, sessionIdentifier: session) else {
            print("NO ACQUISITION")
            return
        }
        print(String(format: "acquired type=0x%02X at sample %d", match.frameType, match.sampleOffset))
        do {
            if let frame = try ARDOPReceiver.decodeFirstFSKFrame(in: samples, sessionIdentifier: session) {
                let elapsed = Date().timeIntervalSince(start)
                print(String(format: "DECODED type=0x%02X payload=%@ (%.2fs)", frame.frameType, hexString(frame.payload), elapsed))
            } else {
                print("NO FRAME")
            }
        } catch {
            print("DECODE ERROR: \(error)")
        }

    case ("stream", 2), ("stream", 3):
        // Feeds the capture to the streaming receiver in 100 ms blocks, the
        // way a sound-card callback would, and prints every event.
        // Live audio continues after a frame; a capture may stop at its last
        // sample, so follow it with a second of silence.
        let samples = try readWAV(arguments[1]) + [Int32](repeating: 0, count: 12_000)
        var context = ARDOPFrameReceiver.Context()
        if arguments.count == 3 { context.sessionMode = .connected(try hexByte(arguments[2])) }
        var receiver = ARDOPFrameReceiver()
        let start = Date()
        var decoded: (UInt8, [UInt8])?
        var index = 0
        while index < samples.count {
            let end = min(index + 1_200, samples.count)
            for event in receiver.process(Array(samples[index ..< end]), context: context) {
                switch event {
                case .leaderDetected(let offset, let sn):
                    print(String(format: "leader offset=%.1fHz S:N=%ddB at %.2fs", offset, sn, Double(index) / 12_000))
                case .frameTypeAcquired(let type, let leaderMs):
                    print(String(format: "type=0x%02X leader=%dms", type, leaderMs))
                case .frameTypeRejected:
                    print("frame type rejected")
                case .frameDecoded(let type, let payload, let quality):
                    print(String(format: "decoded type=0x%02X quality=%d", type, quality))
                    decoded = (type, payload)
                case .frameFailed(let type, let quality):
                    print(String(format: "FAILED type=0x%02X quality=%d", type, quality))
                case .frameUnsupported(let type):
                    print(String(format: "unsupported type=0x%02X", type))
                case .connectRequest(let bandwidth, let caller, let target, let quality, let sn):
                    print("CONREQ \(bandwidth.hertz)\(bandwidth.mode == .maximum ? "M" : "F") \(caller)>\(target) quality=\(quality) S:N=\(sn)")
                    decoded = (0x31, Array("\(caller)>\(target)".utf8))
                case .ping(let caller, let target, let quality, let sn):
                    print("PING \(caller)>\(target) quality=\(quality) S:N=\(sn)")
                    decoded = (0x3E, Array("\(caller)>\(target)".utf8))
                case .identification(let callsign, let grid, let quality):
                    print("ID \(callsign) [\(grid)] quality=\(quality)")
                    decoded = (0x30, Array("\(callsign) \(grid)".utf8))
                case .connectAcknowledgement(let type, let ms, let quality):
                    print(String(format: "CONACK type=0x%02X leader=%dms quality=%d", type, ms, quality))
                    decoded = (type, Array("\(ms)".utf8))
                case .pingAcknowledgement(let sn, let quality):
                    print("PINGACK S:N=\(sn) quality=\(quality)")
                    decoded = (0x3D, Array("\(sn) \(quality)".utf8))
                }
            }
            index = end
        }
        if let (type, payload) = decoded {
            print(String(format: "DECODED type=0x%02X payload=%@ (%.2fs)", type, hexString(payload), Date().timeIntervalSince(start)))
        } else {
            print("NO FRAME")
        }

    case ("encode", 6):
        let transmission = try ARDOPTransmitter.prepare(
            frameType: try hexByte(arguments[1]),
            payload: try hexBytes(arguments[2]),
            sessionIdentifier: try hexByte(arguments[3]),
            leaderSymbols: Int(arguments[4]) ?? 12
        )
        // Half a second of silence either side so a receiver can settle.
        let silence = [Int32](repeating: 0, count: 6_000)
        try writeWAV(silence + transmission.samples + silence, to: arguments[5])
        let peak = transmission.samples.map { abs($0) }.max() ?? 0
        print("wrote \(transmission.samples.count) samples filtered=\(transmission.isFiltered) peak=\(peak)")

    case ("control", _) where arguments.count >= 4:
        let out = arguments[arguments.count - 1]
        let leaderSymbols = Int(arguments[arguments.count - 2]) ?? 12
        let args = Array(arguments[2 ..< arguments.count - 2])
        let encoded: [UInt8]
        switch (arguments[1], args.count) {
        case ("conreq", 3):
            guard let bandwidth = ARDOPConnectBandwidth(args[2]) else { throw HarnessError.usage }
            encoded = try ARDOPControlFrameEncoder.connectRequest(from: args[0], to: args[1], bandwidth: bandwidth)
        case ("ping", 2): encoded = try ARDOPControlFrameEncoder.ping(from: args[0], to: args[1])
        case ("id", 2): encoded = try ARDOPControlFrameEncoder.identification(callsign: args[0], gridSquare: args[1])
        case ("conack", 3): encoded = try ARDOPControlFrameEncoder.connectAcknowledgement(try hexByte(args[0]), receivedLeaderMs: Int(args[1]) ?? 0, sessionIdentifier: try hexByte(args[2]))
        case ("pingack", 2): encoded = ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: Int(args[0]) ?? 0, quality: Int(args[1]) ?? 0)
        case ("ack", 2): encoded = ARDOPControlFrameEncoder.dataAcknowledgement(quality: Int(args[0]) ?? 0, sessionIdentifier: try hexByte(args[1]))
        case ("nak", 2): encoded = ARDOPControlFrameEncoder.dataNegativeAcknowledgement(quality: Int(args[0]) ?? 0, sessionIdentifier: try hexByte(args[1]))
        case ("short", 2): encoded = try ARDOPControlFrameEncoder.control(try hexByte(args[0]), sessionIdentifier: try hexByte(args[1]))
        default: throw HarnessError.usage
        }
        let transmission = try ARDOPTransmitter.prepare(encodedFrame: encoded, leaderSymbols: leaderSymbols)
        let silence = [Int32](repeating: 0, count: 6_000)
        try writeWAV(silence + transmission.samples + silence, to: out)
        print(String(format: "wrote type=0x%02X bytes=%@ samples=%d", encoded[0], hexString(encoded), transmission.samples.count))

    default:
        throw HarnessError.usage
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
