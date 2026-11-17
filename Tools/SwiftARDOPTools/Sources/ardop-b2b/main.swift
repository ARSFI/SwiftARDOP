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
//    ardop-b2b channel <in.wav> <out.wav> <SNdB> [seed] [offsetHz] [clockPPM] [fading]
//        Upstream's pink noise (Channel.vb) at SNdB, after an optional
//        frequency offset, sound-card clock error and Watterson fading
//        (good, moderate, poor, flutter).
//    ardop-b2b devices
//    ardop-b2b session <deviceUID> [bytes] [bandwidth e.g. 500MAX]
//        Two SwiftARDOP modems in this process on one shared audio device
//        (BlackHole 2ch mixes every output into its input): K1ABC calls
//        W1XYZ, sends `bytes`, then disconnects.
//    ardop-b2b peer <deviceUID> <mycall> [target bytes] [bandwidth]
//        One SwiftARDOP station.  With a target it calls, sends `bytes` of
//        the harness pattern and disconnects; without one it answers and
//        reports what it received.  Used against ardopcf.
//    ardop-b2b hostpeer <device> <mycall>
//        Answering station driven only through ARDOPHostInterface command
//        lines (CAPTURE, PLAYBACK, CODEC TRUE, …), as a host would.
//        kinds: conreq <my> <target> <bw e.g. 500M>; ping <my> <target>; id <call> <grid>;
//               conack <typeHex> <leaderMs> <sessionHex>; pingack <sn> <quality>;
//               ack <quality> <sessionHex>; nak <quality> <sessionHex>; short <typeHex> <sessionHex>
//

import ARDOP
import ARDOPAudio
import ARDOPChannel
import ARDOPProtocol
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
                   ardop-b2b channel <in.wav> <out.wav> <SNdB> [seed] [offsetHz] [clockPPM] [fading]
                   ardop-b2b devices
                   ardop-b2b session <deviceUID> [bytes] [bandwidth]
                   ardop-b2b peer <deviceUID> <mycall> [target bytes] [bandwidth]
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

    case ("channel", 4...8):
        guard let signalToNoise = Int(arguments[3]) else { throw HarnessError.usage }
        let fading = arguments.count > 7 ? ARDOPFadingProfile(arguments[7]) : nil
        if arguments.count > 7, fading == nil { throw HarnessError.usage }
        let output = ARDOPChannelSimulator.apply(
            try readWAV(arguments[1]),
            signalToNoise: signalToNoise,
            offsetHz: arguments.count > 5 ? Double(arguments[5]) ?? 0 : 0,
            clockPPM: arguments.count > 6 ? Double(arguments[6]) ?? 0 : 0,
            fading: fading,
            seed: arguments.count > 4 ? UInt64(arguments[4]) ?? 1 : 1
        )
        try writeWAV(output, to: arguments[2])

    case ("devices", 1):
        for device in ARDOPAudioDevices.all() {
            print("\(device.name) | uid=\(device.uid) | in=\(device.inputChannels) out=\(device.outputChannels) | \(Int(device.nominalSampleRate)) Hz")
        }

    case ("session", 2), ("session", 3), ("session", 4):
        let semaphore = DispatchSemaphore(value: 0)
        let uid = arguments[1]
        let count = arguments.count > 2 ? Int(arguments[2]) ?? 500 : 500
        let bandwidth = arguments.count > 3 ? ARDOPConnectBandwidth(arguments[3]) ?? .init(hertz: 500, mode: .maximum) : .init(hertz: 500, mode: .maximum)
        nonisolated(unsafe) var result = Int32(1)
        Task {
            result = await runSession(deviceUID: uid, byteCount: count, bandwidth: bandwidth)
            semaphore.signal()
        }
        semaphore.wait()
        exit(result)

    case ("peer", 3), ("peer", 5), ("peer", 6):
        let semaphore = DispatchSemaphore(value: 0)
        let target = arguments.count >= 5 ? arguments[3] : nil
        let count = arguments.count >= 5 ? Int(arguments[4]) ?? 0 : 0
        let bandwidth = arguments.count == 6 ? ARDOPConnectBandwidth(arguments[5]) ?? .init(hertz: 500, mode: .maximum) : .init(hertz: 500, mode: .maximum)
        nonisolated(unsafe) var result = Int32(1)
        Task {
            result = await runPeer(deviceUID: arguments[1], callsign: arguments[2], target: target, byteCount: count, bandwidth: bandwidth)
            semaphore.signal()
        }
        semaphore.wait()
        exit(result)

    case ("hostpeer", 3):
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result = Int32(1)
        Task {
            result = await runHostPeer(device: arguments[1], callsign: arguments[2])
            semaphore.signal()
        }
        semaphore.wait()
        exit(result)

    default:
        throw HarnessError.usage
    }
}

/// An answering station configured and run purely through host command lines.
func runHostPeer(device: String, callsign: String) async -> Int32 {
    let host = ARDOPHostInterface()
    await host.start()
    let start = Date()
    func stamp() -> String { String(format: "%7.2f", Date().timeIntervalSince(start)) }
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var received: [UInt8] = []
        var disconnected = false
        func update(_ change: (State) -> Void) { lock.lock(); change(self); lock.unlock() }
        func read<T>(_ value: (State) -> T) -> T { lock.lock(); defer { lock.unlock() }; return value(self) }
    }
    let state = State()
    Task {
        for await line in host.lines where !line.hasPrefix("BUFFER") && !line.hasPrefix("PTT") {
            print("\(stamp()) host< \(line)")
            if line == "DISCONNECTED" { state.update { $0.disconnected = true } }
        }
    }
    Task {
        for await item in host.data {
            print("\(stamp()) data< \(item.tag.rawValue) \(item.bytes.count) bytes")
            if item.tag == .arq { state.update { $0.received += item.bytes } }
        }
    }
    for command in ["INITIALIZE", "CAPTURE \(device)", "PLAYBACK \(device)", "PROTOCOLMODE ARQ", "MYCALL \(callsign)",
                    "GRIDSQUARE FM19", "ARQBW 500MAX", "DRIVELEVEL 90", "LISTEN TRUE", "CODEC TRUE"] {
        print("\(stamp()) host> \(command)")
        await host.execute(command)
    }
    let deadline = Date().addingTimeInterval(600)
    while Date() < deadline, !state.read({ $0.disconnected }) {
        try? await Task.sleep(for: .milliseconds(200))
    }
    try? await Task.sleep(for: .seconds(2))
    await host.execute("CODEC FALSE")
    let received = state.read { $0.received }
    print("PEER RESULT disconnected=\(state.read { $0.disconnected }) received=\(received.count) hex=\(hexString(Array(received.prefix(16))))")
    return received.isEmpty ? 1 : 0
}

/// The byte pattern both the harness and the ardopcf script use.
func harnessPattern(_ count: Int) -> [UInt8] {
    (0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 7) }
}

/// One station against an external peer (ardopcf).  Returns an exit status.
func runPeer(deviceUID: String, callsign: String, target: String?, byteCount: Int, bandwidth: ARDOPConnectBandwidth) async -> Int32 {
    var settings = ARDOPEngineSettings()
    settings.callsign = callsign
    settings.gridSquare = "FM19"
    settings.arqBandwidth = bandwidth
    let modem = ARDOPModem(settings: settings)
    let start = Date()
    func stamp() -> String { String(format: "%7.2f", Date().timeIntervalSince(start)) }

    final class Log: @unchecked Sendable {
        let lock = NSLock()
        var received: [UInt8] = []
        var disconnected = false
        var connected = false
        func update(_ change: (Log) -> Void) { lock.lock(); change(self); lock.unlock() }
        func read<T>(_ value: (Log) -> T) -> T { lock.lock(); defer { lock.unlock() }; return value(self) }
    }
    let log = Log()
    Task {
        for await event in modem.events {
            switch event {
            case .host(.buffer): continue
            case .host(let host):
                print("\(stamp()) \(callsign) \(host.hostText)")
                if host == .disconnected { log.update { $0.disconnected = true } }
                if case .connected = host { log.update { $0.connected = true } }
            case .data(let tag, let bytes):
                print("\(stamp()) \(callsign) data \(tag.rawValue) \(bytes.count) bytes")
                if tag == .arq { log.update { $0.received += bytes } }
            case .ptt(let on):
                print("\(stamp()) \(callsign) PTT \(on ? "ON" : "OFF")")
            }
        }
    }
    // ARDOP_B2B_RECORD=path.wav records everything this station captures.
    final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var samples: [Int32] = []
        func add(_ block: [Int32]) { lock.lock(); samples += block; lock.unlock() }
    }
    let recordPath = ProcessInfo.processInfo.environment["ARDOP_B2B_RECORD"]
    let recorder = Recorder()
    if recordPath != nil { await modem.setCaptureTap { recorder.add($0) } }
    do {
        try await modem.start(captureDeviceUID: deviceUID, playbackDeviceUID: deviceUID)
    } catch {
        print("audio start failed: \(error)")
        return 1
    }
    defer {
        if let recordPath { try? writeWAV(recorder.samples, to: recordPath) }
    }
    let deadline = Date().addingTimeInterval(Double(byteCount) / 10 + 240)
    if let target {
        await modem.send(harnessPattern(byteCount))
        await modem.connect(to: target, repeats: 10)
        var disconnectSent = false
        while Date() < deadline, !log.read({ $0.disconnected }) {
            try? await Task.sleep(for: .milliseconds(200))
            if !disconnectSent, log.read({ $0.connected }), await modem.state == .idle {
                print("\(stamp()) \(callsign) host DISCONNECT")
                _ = await modem.disconnect()
                disconnectSent = true
            }
        }
    } else {
        print("\(stamp()) \(callsign) listening")
        while Date() < deadline, !log.read({ $0.disconnected }) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
    try? await Task.sleep(for: .seconds(2))
    await modem.stop()
    let received = log.read { $0.received }
    print("PEER RESULT disconnected=\(log.read { $0.disconnected }) received=\(received.count) hex=\(hexString(Array(received.prefix(16))))")
    if target == nil {
        return received.isEmpty ? 1 : 0
    }
    return log.read { $0.disconnected } ? 0 : 1
}

/// Two modems sharing one audio device.  Returns a process exit status.
func runSession(deviceUID: String, byteCount: Int, bandwidth: ARDOPConnectBandwidth) async -> Int32 {
    func settings(_ call: String) -> ARDOPEngineSettings {
        var settings = ARDOPEngineSettings()
        settings.callsign = call
        settings.gridSquare = "FM19"
        settings.arqBandwidth = bandwidth
        return settings
    }
    let caller = ARDOPModem(settings: settings("K1ABC"))
    let answerer = ARDOPModem(settings: settings("W1XYZ"))
    let start = Date()
    func stamp() -> String { String(format: "%7.2f", Date().timeIntervalSince(start)) }
    let message = harnessPattern(byteCount)

    final class Received: @unchecked Sendable {
        let lock = NSLock()
        var bytes: [UInt8] = []
        var disconnected = 0
        func add(_ data: [UInt8]) { lock.lock(); bytes += data; lock.unlock() }
        func noteDisconnect() { lock.lock(); disconnected += 1; lock.unlock() }
        var snapshot: (Int, Int) { lock.lock(); defer { lock.unlock() }; return (bytes.count, disconnected) }
        var all: [UInt8] { lock.lock(); defer { lock.unlock() }; return bytes }
    }
    let received = Received()

    for (name, modem) in [("K1ABC", caller), ("W1XYZ", answerer)] {
        Task {
            for await event in modem.events {
                switch event {
                case .host(.buffer):
                    continue
                case .host(let host):
                    print("\(stamp()) \(name) \(host.hostText)")
                    if host == .disconnected { received.noteDisconnect() }
                case .data(let tag, let bytes):
                    print("\(stamp()) \(name) data \(tag.rawValue) \(bytes.count) bytes")
                    if name == "W1XYZ", tag == .arq { received.add(bytes) }
                case .ptt(let on):
                    print("\(stamp()) \(name) PTT \(on ? "ON" : "OFF")")
                }
            }
        }
    }

    do {
        try await caller.start(captureDeviceUID: deviceUID, playbackDeviceUID: deviceUID)
        try await answerer.start(captureDeviceUID: deviceUID, playbackDeviceUID: deviceUID)
    } catch {
        print("audio start failed: \(error)")
        return 1
    }
    await caller.send(message)
    await caller.connect(to: "W1XYZ", repeats: 5)

    let deadline = Date().addingTimeInterval(Double(byteCount) / 10 + 120)
    var disconnectSent = false
    while Date() < deadline {
        try? await Task.sleep(for: .milliseconds(200))
        let (got, disconnects) = received.snapshot
        if got >= byteCount, !disconnectSent, await caller.state == .idle {
            print("\(stamp()) K1ABC host DISCONNECT")
            _ = await caller.disconnect()
            disconnectSent = true
        }
        if disconnects >= 2 { break }
    }
    try? await Task.sleep(for: .seconds(1))
    await caller.stop()
    await answerer.stop()
    let ok = received.all == message
    print(ok ? "SESSION OK: \(byteCount) bytes delivered intact" : "SESSION FAILED: W1XYZ received \(received.snapshot.0) of \(byteCount) bytes")
    return ok ? 0 : 1
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
