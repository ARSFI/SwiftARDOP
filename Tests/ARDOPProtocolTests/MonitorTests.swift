//
//  MonitorTests.swift
//  ARDOPProtocolTests
//
//  The monitor feed: the values ARDOP_Win's main window shows, at the
//  points upstream posts them to queTNCStatus.
//

import Foundation
import Testing
import ARDOPCore
@testable import ARDOPProtocol
import ARDOP

@Suite("Monitor feed")
struct MonitorTests {

    @Test("A monitored session reports what ARDOP_Win's window shows")
    func session() {
        var link = TwoStationChannel(a: SimulatedStation(callsign: "K1ABC", seed: 1), b: SimulatedStation(callsign: "W1XYZ", seed: 2))
        link.a.engine.monitorEnabled = true
        link.b.engine.monitorEnabled = true
        link.a.apply(link.a.engine.send((0 ..< 300).map { UInt8(truncatingIfNeeded: $0 &* 7) }))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        let delivered = link.run(seconds: 120) { $0.b.receivedARQData.count >= 300 }
        #expect(delivered)

        let a = link.a.monitorEvents, b = link.b.monitorEvents
        // Caller: status item, transmit label in upstream's format, state.
        #expect(a.contains(.activity("Calling W1XYZ")))
        #expect(a.contains(.transmittedFrame("ConReq500M_K1ABC>W1XYZ")), "\(a.compactMap { if case .transmittedFrame(let t) = $0 { t } else { nil } })")
        #expect(a.contains(.transmittedFrame(nil)), "cleared when playback ends")
        #expect(a.contains(.state(.iss)))
        #expect(a.contains(.activity("Connected W1XYZ")))
        // Answering station: offset, the ConReq label with its tag, quality and constellation.
        #expect(b.contains { if case .leader = $0 { true } else { false } })
        #expect(b.contains(.receivedFrame(ARDOPMonitorFrame(name: "ConReq500M_K1ABC > W1XYZ", phase: .decoded))))
        #expect(b.contains(.activity("Connected K1ABC")))
        #expect(b.contains { if case .quality(let q, .fsk4) = $0 { q > 50 } else { false } })
        // A data frame (500MAX starts at 4PSK.200.100) is announced while arriving, then reported decoded.
        let frames = b.compactMap { if case .receivedFrame(let frame?) = $0 { frame } else { nil } }
        #expect(frames.contains { $0.phase == .receiving && $0.name.hasPrefix("4PSK.200.100") }, "\(frames)")
        #expect(frames.contains { $0.phase == .decoded && $0.name.hasPrefix("4PSK.200.100") })
        #expect(b.contains { if case .quality(let q, .phase(_, _, .psk4)) = $0 { q > 50 } else { false } })
        // The caller hears ACKs with their quality tag, plotted from the frame-type tones.
        let aFrames = a.compactMap { if case .receivedFrame(let frame?) = $0 { frame.name } else { nil } }
        #expect(aFrames.contains { $0.hasPrefix("DataACK_Q") }, "\(aFrames)")
    }

    @Test("Nothing is emitted while the monitor is off")
    func disabled() {
        var link = TwoStationChannel(a: SimulatedStation(callsign: "K1ABC", seed: 1), b: SimulatedStation(callsign: "W1XYZ", seed: 2))
        link.a.apply(link.a.engine.connect(to: "W1XYZ", repeats: 5, now: link.time))
        _ = link.run(seconds: 20) { $0.a.engine.isConnected }
        #expect(link.a.monitorEvents.isEmpty && link.b.monitorEvents.isEmpty)
    }

    @Test("Spectrum lines every 1024 samples; receive level every fifth block with upstream's decay")
    func analyzerCadence() {
        var analyzer = ARDOPMonitorAnalyzer()
        let tone = (0 ..< 1_024 * 10).map { Int32(10_000 * sin(2 * .pi * 1_500 * Double($0) / 12_000)) }
        var events: [ARDOPMonitorEvent] = []
        // Odd block sizes: the analyzer re-blocks to 1024.
        var index = 0
        while index < tone.count {
            let end = min(index + 700, tone.count)
            events += analyzer.process(Array(tone[index ..< end]), playing: false, bandwidthHz: 500, tuningRange: 100, tuningLines: .clear)
            index = end
        }
        let lines = events.compactMap { if case .spectrum(let line) = $0 { line } else { nil } }
        let levels = events.compactMap { if case .receiveLevel(let level) = $0 { level } else { nil } }
        #expect(lines.count == 10)
        // Upstream posts on the 5th and 10th block: √10000 = 100, then the peak has decayed to 9000 and been refreshed to 10000.
        #expect(levels == [100, 100])
        let line = lines[0]
        #expect(line.power.count == 207)
        #expect(line.power.indices.max { line.power[$0] < line.power[$1] } == ARDOPSpectrumLine.centreIndex)
        // ±(250 + 100) Hz / 11.719 = 30 bins either side of 1500 Hz.
        #expect(line.tuningLow == 73 && line.tuningHigh == 133)
    }

    @Test("While playing, only the peak is tracked")
    func analyzerPlaying() {
        var analyzer = ARDOPMonitorAnalyzer()
        let loud = [Int32](repeating: 30_000, count: 1_024 * 5)
        #expect(analyzer.process(loud, playing: true, bandwidthHz: 500, tuningRange: 100, tuningLines: .clear).isEmpty)
        // The transmit peak is still in the register, as upstream's is.
        let quiet = [Int32](repeating: 0, count: 1_024 * 5)
        let levels = analyzer.process(quiet, playing: false, bandwidthHz: 500, tuningRange: 100, tuningLines: .clear)
            .compactMap { if case .receiveLevel(let level) = $0 { level } else { nil } }
        #expect(levels == [173])
    }

    @Test("Transmit labels follow strLastWavStream")
    func transmitLabels() throws {
        func label(_ encoded: [UInt8]) -> String { ARDOPTransmitLabel.label(for: ARDOPOutgoingFrame(encoded: encoded, leaderMs: 160)) }
        #expect(label(try ARDOPControlFrameEncoder.identification(callsign: "K1ABC", gridSquare: "FN42ab")) == "IDFrame_K1ABC [FN42AB]")
        #expect(label(try ARDOPControlFrameEncoder.connectAcknowledgement(0x3A, receivedLeaderMs: 240, sessionIdentifier: 0x5A)) == "ConAck500_240 ms")
        #expect(label(ARDOPControlFrameEncoder.dataAcknowledgement(quality: 90, sessionIdentifier: 0x5A)) == "DataACK_Q90")
        #expect(label(ARDOPControlFrameEncoder.pingAcknowledgement(signalToNoise: 12, quality: 80)) == "PingAck_S:N= 12dB  Q=80")
        #expect(label(try ARDOPControlFrameEncoder.control(0x29, sessionIdentifier: 0x5A)) == "DISC")
        #expect(ARDOPTransmitLabel.label(for: ARDOPOutgoingFrame(encoded: [], leaderMs: 0, isTwoToneTest: true)) == "5 Sec 50Baud Two Tone")
    }

    @Test("Offset text matches upstream's format")
    func offsetText() {
        #expect(ARDOPMonitorEvent.offsetText(offsetHz: -12.34, signalToNoise: 7) == "Offset:  -12.3 Hz @ 7dB")
        #expect(ARDOPMonitorEvent.offsetText(offsetHz: 5, signalToNoise: -3) == "Offset:    5.0 Hz @ -3dB")
    }

    @Test("Tuning lines are coloured by state and busy detection")
    func tuningLines() {
        var engine = ARDOPARQEngine(settings: ARDOPEngineSettings())
        _ = engine.start(now: 0)
        #expect(engine.spectrumTuningLines == .clear)
        engine.busyDetector.threshold = 0
        #expect(engine.spectrumTuningLines == .detectionOff)
    }

    @Test("A modem monitor stream starts with the current state and is counted while open")
    func modemStream() async {
        let modem = ARDOPModem()
        await modem.start()
        let stream = await modem.monitorEvents()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == .state(.disc))
        #expect(await modem.hasMonitors)
    }
}
