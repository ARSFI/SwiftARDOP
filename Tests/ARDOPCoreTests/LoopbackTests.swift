//
//  LoopbackTests.swift
//  ARDOPCoreTests
//
//  Two modems on an in-memory channel, driven only through host command
//  lines (MacWinlink's init sequence), in real time.
//

import Foundation
import Synchronization
import Testing
@testable import ARDOP
import ARDOPAudio

@Suite("Loopback channel")
struct LoopbackTests {

    /// Collects one host's output lines and ARQ data.
    final class Recorder: Sendable {
        let lines = Mutex<[String]>([])
        let data = Mutex<[UInt8]>([])

        func watch(_ host: ARDOPHostInterface) {
            Task { for await line in host.lines { self.lines.withLock { $0.append(line) } } }
            Task { for await item in host.data where item.tag == .arq { self.data.withLock { $0 += item.bytes } } }
        }

        func has(_ line: String) -> Bool { lines.withLock { $0.contains(line) } }
        func hasPrefix(_ prefix: String) -> Bool { lines.withLock { $0.contains { $0.hasPrefix(prefix) } } }
    }

    private func station(_ callsign: String, on channel: ARDOPLoopbackChannel) async throws -> (ARDOPHostInterface, Recorder) {
        let host = ARDOPHostInterface()
        let recorder = Recorder()
        recorder.watch(host)
        await host.start()
        try await host.modem.start(audio: channel.port())
        // MacWinlink's InitializeARDOP sequence (ARDOPTransport.initializeModem).
        for command in ["INITIALIZE", "PROTOCOLMODE ARQ", "ARQBW 500MAX", "ARQTIMEOUT 40", "DRIVELEVEL 90",
                        "MYCALL \(callsign)", "CWID FALSE", "AUTOBREAK TRUE", "LISTEN TRUE", "CODEC TRUE"] {
            await host.execute(command)
        }
        return (host, recorder)
    }

    private func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    @Test("CODEC TRUE restarts an injected port instead of opening CoreAudio")
    func codecRestartsInjectedPort() async throws {
        let channel = ARDOPLoopbackChannel()
        let (host, recorder) = try await station("K1ABC", on: channel)
        #expect(await wait(seconds: 2) { recorder.has("CODEC NOW TRUE") }, "\(recorder.lines.withLock { $0 })")
        #expect(await host.modem.isAudioRunning)
        await host.execute("CODEC FALSE")
        #expect(await !host.modem.isAudioRunning)
    }

    @Test("A host-driven ARQ session over the loopback channel delivers every byte", .timeLimit(.minutes(3)))
    func session() async throws {
        let channel = ARDOPLoopbackChannel(noiseAmplitude: 300)
        let (a, aLog) = try await station("K1ABC", on: channel)
        let (b, bLog) = try await station("W1XYZ", on: channel)
        let message = (0 ..< 400).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 3) }
        await a.send(data: message)
        await a.execute("ARQCALL W1XYZ 5")

        let connected = await wait(seconds: 90) { aLog.hasPrefix("CONNECTED W1XYZ") && bLog.hasPrefix("CONNECTED K1ABC") }
        #expect(connected, "A: \(aLog.lines.withLock { $0 })\nB: \(bLog.lines.withLock { $0 })")
        let delivered = await wait(seconds: 120) { bLog.data.withLock { $0.count } >= message.count }
        #expect(delivered, "B received \(bLog.data.withLock { $0.count }) of \(message.count)")
        #expect(bLog.data.withLock { $0 } == message)
        #expect(aLog.has("PTT TRUE") && aLog.has("PTT FALSE"))

        await a.execute("DISCONNECT")
        let closed = await wait(seconds: 30) { aLog.has("DISCONNECTED") && bLog.has("DISCONNECTED") }
        #expect(closed)
        await a.execute("CODEC FALSE")
        await b.execute("CODEC FALSE")
    }
}
