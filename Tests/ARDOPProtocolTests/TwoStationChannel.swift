//
//  TwoStationChannel.swift
//  ARDOPProtocolTests
//
//  Two protocol engines joined by an in-memory audio channel.  Each 100 ms
//  block, whatever one station is playing is delivered to the other's
//  capture, exactly as two radios on the same frequency would hear each
//  other.  Both transmitting at once sum on the channel.
//

import ARDOP
import ARDOPProtocol
import Foundation

struct SimulatedStation {
    var engine: ARDOPARQEngine
    var playback: [Int32] = []
    var hostEvents: [ARDOPHostEvent] = []
    var received: [(ARDOPDataTag, [UInt8])] = []
    var transmitted: [UInt8] = []          // frame types, in order
    var monitorEvents: [ARDOPMonitorEvent] = []
    var playbackStartedThisBlock = false

    init(callsign: String, bandwidth: ARDOPARQBandwidth = .init(hertz: 500, mode: .maximum), seed: UInt64) {
        var settings = ARDOPEngineSettings()
        settings.callsign = callsign
        settings.gridSquare = "FM19"
        settings.arqBandwidth = bandwidth
        engine = ARDOPARQEngine(settings: settings, randomSeed: seed)
    }

    var receivedARQData: [UInt8] { received.filter { $0.0 == .arq }.flatMap(\.1) }

    mutating func apply(_ actions: [ARDOPEngineAction]) {
        for action in actions {
            switch action {
            case .transmit(let frame):
                playback = try! ARDOPTransmitter.waveform(for: frame)
                transmitted.append(frame.frameType)
                playbackStartedThisBlock = true
            case .host(let event):
                hostEvents.append(event)
            case .data(let tag, let bytes):
                received.append((tag, bytes))
            case .monitor(let event):
                monitorEvents.append(event)
            }
        }
    }

    /// Takes this block's output; reports whether playback ended during it.
    mutating func output(blockSize: Int) -> (samples: [Int32], finished: Bool) {
        guard !playback.isEmpty else { return (Array(repeating: 0, count: blockSize), false) }
        let count = min(blockSize, playback.count)
        var block = Array(playback.prefix(count))
        playback.removeFirst(count)
        block += Array(repeating: 0, count: blockSize - count)
        return (block, playback.isEmpty)
    }
}

struct TwoStationChannel {
    var a: SimulatedStation
    var b: SimulatedStation
    var time: TimeInterval = 0
    let blockSize = 1_200
    /// Peak amplitude of white noise added at each receiver (0 for a clean channel).
    var noiseAmplitude: Int32 = 0
    /// Channel-time windows during which one direction is silenced (a fade).
    var fadeAToB: [ClosedRange<TimeInterval>] = []
    var fadeBToA: [ClosedRange<TimeInterval>] = []
    /// A third station heard only at B: a tone (Hz, peak amplitude) during a window.
    var interferenceAtB: (window: ClosedRange<TimeInterval>, hertz: Double, amplitude: Double)?
    private var noiseState: UInt64 = 7

    init(a: SimulatedStation, b: SimulatedStation) {
        self.a = a
        self.b = b
        self.a.apply(self.a.engine.start(now: 0))
        self.b.apply(self.b.engine.start(now: 0))
    }

    private mutating func noise(_ count: Int) -> [Int32] {
        guard noiseAmplitude > 0 else { return Array(repeating: 0, count: count) }
        return (0 ..< count).map { _ in
            noiseState = noiseState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int32(truncatingIfNeeded: Int64(noiseState >> 33) % Int64(2 * noiseAmplitude + 1)) - noiseAmplitude
        }
    }

    /// Advances one 100 ms block.
    mutating func step() {
        time += Double(blockSize) / 12_000
        let (fromA, aFinished) = a.output(blockSize: blockSize)
        let (fromB, bFinished) = b.output(blockSize: blockSize)
        let noiseAtA = noise(blockSize), noiseAtB = noise(blockSize)
        var heardAtB = fadeAToB.contains { $0.contains(time) } ? noiseAtB : zip(fromA, noiseAtB).map { $0 + $1 }
        if let interference = interferenceAtB, interference.window.contains(time) {
            let start = Int((time * 12_000).rounded()) - blockSize
            for index in heardAtB.indices {
                heardAtB[index] += Int32(interference.amplitude * sin(2 * .pi * interference.hertz * Double(start + index) / 12_000))
            }
        }
        let heardAtA = fadeBToA.contains { $0.contains(time) } ? noiseAtA : zip(fromB, noiseAtA).map { $0 + $1 }
        a.apply(a.engine.receive(heardAtA, now: time))
        b.apply(b.engine.receive(heardAtB, now: time))
        if aFinished { a.apply(a.engine.playbackFinished(now: time)) }
        if bFinished { b.apply(b.engine.playbackFinished(now: time)) }
        a.apply(a.engine.tick(now: time))
        b.apply(b.engine.tick(now: time))
    }

    /// Steps until `condition` holds or `seconds` of channel time pass.
    @discardableResult
    mutating func run(seconds: Double, until condition: (TwoStationChannel) -> Bool) -> Bool {
        let end = time + seconds
        while time < end {
            step()
            if condition(self) { return true }
        }
        return false
    }
}
